<?php
declare(strict_types=1);

function access_config(PDO $db): array
{
    return $db->query("SELECT *, (SELECT digest FROM assets WHERE kind='qr') AS qr FROM access_config WHERE id=1")->fetch(PDO::FETCH_ASSOC);
}

function access_status(PDO $db, string $token): array
{
    $cfg = access_config($db);
    $enabled = (bool)$cfg['enabled'];
    $expires = false;
    if ($enabled && preg_match('/^[a-f0-9]{64}$/D', $token)) {
        $stmt = $db->prepare('SELECT g.expires FROM grants g JOIN access_codes c ON c.id=g.code_id
                             WHERE g.token=? AND c.revoked=0 AND (g.expires=0 OR g.expires>?)');
        $stmt->execute([hash('sha256', $token), time()]);
        $expires = $stmt->fetchColumn();
    }
    return ['enabled'=>$enabled, 'allowed'=>!$enabled || $expires !== false, 'expires'=>(int)$expires,
            'account'=>$cfg['account'], 'keyword'=>$cfg['keyword'], 'help'=>$cfg['help'], 'qr'=>$cfg['qr']];
}

function access_admin(PDO $db, string $action, array $input): ?string
{
    $text = static fn($key) => is_string($input[$key] ?? null) ? trim($input[$key]) : '';
    $number = static fn($key) => filter_var($input[$key] ?? null, FILTER_VALIDATE_INT);
    $result = null;
    $qr = null;
    if ($action === 'access_settings') {
        $path = uploaded_path('qr_image', 2097152, ['jpg','png','jpeg']);
        if ($path) {
            $source = file_get_contents($path);
            $info = portrait_info($source);
            if ($info[0] !== $info[1]) { throw new InvalidArgumentException('请上传正方形公众号二维码。'); }
            $qr = portrait_png($source);
        }
    }
    $db->exec('BEGIN IMMEDIATE');
    try {
        $cfg = access_config($db);
        if ((int)$cfg['revision'] !== $number('access_revision')) { throw new DomainException('授权配置已变更，请刷新后重试。'); }
        switch ($action) {
            case 'access_settings':
                $account = $text('account');
                $keyword = $text('keyword');
                $help = $text('help');
                if (!preg_match('/^.{0,64}$/uD',$account) || !preg_match('/^.{0,64}$/uD',$keyword) || !preg_match('/^.{0,400}$/usD',$help)) {
                    throw new InvalidArgumentException('公众号和关键词限 64 字，提示限 400 字。');
                }
                $enabled = $text('enabled') === '1';
                if ($enabled && !$db->query('SELECT 1 FROM access_codes WHERE revoked=0 LIMIT 1')->fetchColumn()) {
                    throw new InvalidArgumentException('请先生成授权码或设置使用口令。');
                }
                $db->prepare('UPDATE access_config SET enabled=?,account=?,keyword=?,help=?')->execute([(int)$enabled,$account,$keyword,$help]);
                if ($qr) { store_asset($db, 'qr', hash('sha256',$qr), $qr); }
                elseif ($text('clear_qr') === '1') { $db->exec("DELETE FROM assets WHERE kind='qr'"); }
                break;
            case 'access_create':
                $label = $text('label');
                $slots = $number('slots');
                $days = $number('days');
                if (!preg_match('/^.{1,48}$/uD',$label) || !$slots || $slots < 1 || $slots > 10000 ||
                    $days === false || $days < 0 || $days > 3650) { throw new InvalidArgumentException('请核对备注、绑定数量和有效天数。'); }
                $password = $text('passphrase');
                if ($password !== '' && (strlen($password) < 6 || strlen($password) > 72 || str_contains($password, "\0"))) {
                    throw new InvalidArgumentException('使用口令应为 6 至 72 字节。');
                }
                if ($password === '') {
                    $result = strtoupper(bin2hex(random_bytes(10)));
                    $lookup = hash('sha256', $result);
                } else {
                    if ($db->query('SELECT 1 FROM access_codes WHERE secret IS NOT NULL AND revoked=0')->fetchColumn()) {
                        throw new InvalidArgumentException('已有共享口令。更换前请先撤销旧口令，其绑定将失效。');
                    }
                    $lookup = null;
                }
                $db->prepare('INSERT INTO access_codes(label,lookup,secret,slots,days,created) VALUES(?,?,?,?,?,?)')
                   ->execute([$label,$lookup,$password !== '' ? password_hash($password,PASSWORD_DEFAULT) : null,$slots,$days,time()]);
                break;
            case 'access_revoke':
                if ($text('confirm') !== '1') { throw new InvalidArgumentException('请确认撤销，该码绑定的所有设备会失效。'); }
                $stmt = $db->prepare('UPDATE access_codes SET revoked=1,secret=NULL,lookup=NULL WHERE id=? AND revoked=0');
                $stmt->execute([$number('code_id')]);
                if (!$stmt->rowCount()) { throw new DomainException('该码已变更，请刷新后重试。'); }
                $db->prepare('DELETE FROM grants WHERE code_id=?')->execute([$number('code_id')]);
                break;
            case 'access_unbind':
                $stmt = $db->prepare('DELETE FROM grants WHERE installation=? AND code_id=? AND issued=?');
                $stmt->execute([$text('installation'),$number('code_id'),$number('issued')]);
                if (!$stmt->rowCount()) { throw new DomainException('绑定已变更，请刷新后重试。'); }
                break;
            default: throw new InvalidArgumentException('授权操作无效。');
        }
        $db->exec('UPDATE access_config SET revision=revision+1');
        $db->exec('COMMIT');
        return $result;
    } catch (Throwable $e) { $db->exec('ROLLBACK'); throw $e; }
}

// Only the settings app holds the random device token. Keep its digest and a
// separate installation digest so one device never consumes two seats.
function activate_installation(PDO $db, array $input, string $token): array
{
    $id = $input['installation'] ?? '';
    $model = $input['model'] ?? '';
    $code = is_string($input['code'] ?? null) ? trim($input['code']) : '';
    if (!is_string($id) || !preg_match('/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/iD',$id) ||
        !is_string($model) || !preg_match('/^[a-zA-Z0-9_,.-]{1,40}$/D',$model) || !preg_match('/^[a-f0-9]{64}$/D',$token) ||
        !$code || strlen($code)>72 || str_contains($code, "\0")) { throw new InvalidArgumentException('请检查输入。'); }
    $ip = $_SERVER['REMOTE_ADDR'] ?? 'unknown';
    $now = time();
    $installation = hash('sha256', strtolower($id));
    $tokenHash = hash('sha256',$token);
    $db->prepare('DELETE FROM access_failures WHERE expires<=?')->execute([$now]);
    $stmt = $db->prepare('SELECT failures FROM access_failures WHERE address=?');
    $stmt->execute([$ip]);
    if ((int)$stmt->fetchColumn() >= 8) { throw new OverflowException('尝试次数过多，稍后重试。'); }
    $stmt->closeCursor();
    $stmt = $db->prepare('SELECT * FROM access_codes WHERE revoked=0 AND lookup=?');
    $stmt->execute([hash('sha256', strtoupper($code))]);
    $row = $stmt->fetch(PDO::FETCH_ASSOC);
    $stmt->closeCursor();
    if (!$row) {
        $row = $db->query('SELECT * FROM access_codes WHERE secret IS NOT NULL AND revoked=0')->fetch(PDO::FETCH_ASSOC);
        if (!$row || !password_verify($code, $row['secret'])) { $row = null; }
    }
    if (!$row) {
        $db->prepare('INSERT INTO access_failures VALUES(?,1,?) ON CONFLICT(address) DO UPDATE SET failures=failures+1')->execute([$ip,$now+300]);
        throw new InvalidArgumentException('口令或授权码无效。');
    }
    $db->exec('BEGIN IMMEDIATE');
    try {
        $stmt = $db->prepare('SELECT * FROM access_codes WHERE id=? AND revoked=0');
        $stmt->execute([$row['id']]);
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        if (!$row || !access_config($db)['enabled']) { throw new InvalidArgumentException('授权设置已变更，请重新检查。'); }
        $stmt = $db->prepare('SELECT * FROM grants WHERE installation=? OR token=?');
        $stmt->execute([$installation,$tokenHash]);
        $bound = $stmt->fetch(PDO::FETCH_ASSOC);
        if ($bound && ($bound['token'] !== $tokenHash || $bound['installation'] !== $installation)) {
            throw new DomainException('请联系管理员解绑后重试。');
        }
        if ($bound && $bound['code_id'] == $row['id']) {
            if ($bound['expires'] && $bound['expires'] <= $now) { throw new DomainException('该授权已到期。'); }
        } else {
            $count = $db->prepare('SELECT COUNT(*) FROM grants WHERE code_id=?');
            $count->execute([$row['id']]);
            if ((int)$count->fetchColumn() >= (int)$row['slots']) { throw new DomainException('绑定数量已达到上限。'); }
            $db->prepare('INSERT OR REPLACE INTO grants(installation,token,code_id,model,issued,expires) VALUES(?,?,?,?,?,?)')
               ->execute([$installation,$tokenHash,$row['id'],$model,$now,$row['days'] ? $now+86400*$row['days'] : 0]);
        }
        $db->prepare('DELETE FROM access_failures WHERE address=?')->execute([$ip]);
        $status = access_status($db, $token);
        $db->exec('COMMIT');
        return $status;
    } catch (Throwable $e) { $db->exec('ROLLBACK'); throw $e; }
}
