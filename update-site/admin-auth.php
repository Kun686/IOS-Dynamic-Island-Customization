<?php
declare(strict_types=1);

// For an unpackaged source installation, only the hosting account can read the
// first password. The official ZIP supplies its own hash and needs no such file.
function source_install_password(): string
{
    $path = database_path() . '.first-login.php';
    if (is_file($path)) {
        $contents = file_get_contents($path);
        if (is_string($contents) && preg_match('/\n([0-9a-f]{48})\n\z/', $contents, $match)) {
            return $match[1];
        }
        throw new RuntimeException('无法读取首次登录凭据');
    }
    $secret = bin2hex(random_bytes(24));
    $temporary = tempnam(dirname($path), '.login-');
    if ($temporary === false) { throw new RuntimeException('无法建立首次登录凭据'); }
    try {
        $text = "<?php exit; ?>\nadmin\n" . $secret . "\n";
        if (!chmod($temporary, 0600) || file_put_contents($temporary, $text) !== strlen($text) || !rename($temporary, $path)) {
            throw new RuntimeException('无法保存首次登录凭据');
        }
    } finally {
        if (is_file($temporary)) { unlink($temporary); }
    }
    return $secret;
}

function installed_admin_hash(PDO $db): string
{
    $read = static fn() => $db->query('SELECT admin_hash FROM site WHERE id=1')->fetchColumn();
    $hash = $read();
    if (is_string($hash) && $hash !== '') { return $hash; }
    $db->exec('BEGIN IMMEDIATE');
    try {
        $hash = $read();
        if (!is_string($hash) || $hash === '') {
            $hash = deployment_defaults()['adminHash'] ?? password_hash(source_install_password(), PASSWORD_DEFAULT);
            $db->prepare('UPDATE site SET admin_hash=? WHERE id=1')->execute([$hash]);
        }
        $db->exec('COMMIT');
        return $hash;
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

function require_publisher(PDO $db, bool $secure): void
{
    $method = $_SERVER['REQUEST_METHOD'];
    if ($method !== 'POST' && $method !== 'GET') {
        header('Allow: GET, POST');
        http_response_code(405);
        exit;
    }
    ini_set('session.use_strict_mode', '1');
    session_name('IKPublisher');
    session_set_cookie_params(['httponly' => true, 'samesite' => 'Strict', 'secure' => $secure]);
    session_start();
    $_SESSION['csrf'] ??= bin2hex(random_bytes(32));
    if ($method === 'POST' && !$_POST && !$_FILES && (int)($_SERVER['CONTENT_LENGTH'] ?? 0) > 0) {
        http_response_code(413);
        exit('上传超过主机的请求大小限制。请检查 post_max_size 和反向代理请求大小设置。');
    }
    if ($method === 'POST' && (!is_string($_POST['csrf'] ?? null) || !hash_equals($_SESSION['csrf'], $_POST['csrf']))) {
        http_response_code(403);
        exit('页面验证已失效，请刷新后重试。');
    }
    $action = $method === 'POST' ? ($_POST['action'] ?? '') : '';
    if ($action === 'logout') {
        $_SESSION = [];
        session_destroy();
        header('Location: admin.php', true, 303);
        exit;
    }
    $external = getenv('IK_UPDATE_ADMIN_PASSWORD');
    $fromEnvironment = is_string($external) && $external !== '';
    $credential = $fromEnvironment ? $external : installed_admin_hash($db);
    $key = hash('sha256', ($fromEnvironment ? 'env:' : 'db:') . $credential);
    if (isset($_SESSION['publisher']) && hash_equals($key, $_SESSION['publisher'])) { return; }

    $form = $action === 'login';
    $user = $form ? ($_POST['user'] ?? '') : ($_SERVER['PHP_AUTH_USER'] ?? null);
    $password = $form ? ($_POST['password'] ?? '') : ($_SERVER['PHP_AUTH_PW'] ?? '');
    if ($user !== null) {
        $address = $_SERVER['REMOTE_ADDR'] ?? '';
        $now = time();
        $query = $db->prepare('SELECT failures,expires FROM admin_failures WHERE address=? AND expires>?');
        $query->execute([$address, $now]);
        $attempt = $query->fetch(PDO::FETCH_ASSOC);
        $query->closeCursor();
        if ($attempt && (int)$attempt['failures'] >= 8) {
            header('Retry-After: ' . max(1, (int)$attempt['expires'] - $now));
            http_response_code(429);
            exit('登录尝试过多，请稍后重试。');
        }
        if ($user === 'admin' && is_string($password) && ($fromEnvironment
                ? hash_equals($credential, $password) : password_verify($password, $credential))) {
            if ($attempt) { $db->prepare('DELETE FROM admin_failures WHERE address=?')->execute([$address]); }
            if (!$form) { return; } // Existing Basic-auth publishing clients.
            session_regenerate_id(true);
            $_SESSION['publisher'] = $key;
            $_SESSION['csrf'] = bin2hex(random_bytes(32));
            header('Location: admin.php', true, 303);
            exit;
        }
        $db->prepare('DELETE FROM admin_failures WHERE expires<=?')->execute([$now]);
        $db->prepare('INSERT INTO admin_failures (address,failures,expires) VALUES (?,1,?)
            ON CONFLICT(address) DO UPDATE SET failures=failures+1')->execute([$address, $now + 300]);
    }
    if ($user !== null || $method === 'POST') { http_response_code(401); }
    page_start('管理员登录', 'login');
    ?>
<section class="panel">
<img src="icon.png" width="64" height="64" alt="灵动岛美化">
<h1>管理员登录</h1>
<?php if ($user !== null): ?><p role="alert">账号或密码有误。</p><?php endif ?>
<form method="post">
<input type="hidden" name="action" value="login"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<label>账号<input name="user" value="admin" autocomplete="username" required></label>
<label>密码<input name="password" type="password" autocomplete="current-password" required></label>
<button class="action">登录</button>
</form></section></main></body></html>
<?php
    exit;
}

function change_password(PDO $db, array $input): void
{
    $external = getenv('IK_UPDATE_ADMIN_PASSWORD');
    if (is_string($external) && $external !== '') {
        throw new InvalidArgumentException('当前站点使用主机环境密码，请在主机上修改。');
    }
    $old = installed_admin_hash($db);
    $new = $input['new_password'] ?? null;
    if (!is_string($input['current_password'] ?? null) || !password_verify($input['current_password'], $old)) {
        throw new InvalidArgumentException('当前密码有误。');
    }
    if (!is_string($new) || strlen($new) < 12 || strlen($new) > 72 || str_contains($new, "\0") ||
        $new !== ($input['confirm_password'] ?? null)) {
        throw new InvalidArgumentException('新密码需为 12–72 字节，且两次输入一致。');
    }
    $hash = password_hash($new, PASSWORD_DEFAULT);
    $stmt = $db->prepare('UPDATE site SET admin_hash=? WHERE id=1 AND admin_hash=?');
    $stmt->execute([$hash, $old]);
    if ($stmt->rowCount() !== 1) { throw new DomainException('密码已在另一会话修改，请重新登录。'); }
    session_regenerate_id(true);
    $_SESSION['publisher'] = hash('sha256', 'db:' . $hash);
    $_SESSION['csrf'] = bin2hex(random_bytes(32));
}
