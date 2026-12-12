<?php
declare(strict_types=1);

const APP_ID = 'com.YiChen.LDDMH';
const SITE_ORIGIN = 'https://sq.momowa.cn';
const DEFAULT_DEVICE_SUPPORT = '适用于 iPhone 14 Pro 等带灵动岛的机型，需安装 TrollStore。';
const DEFAULT_SYSTEM_SUPPORT = '支持 iOS 16.0 至 16.6.1，以及 iOS 17.0。';

function database_path(): string
{
    return getenv('IK_UPDATE_DB') ?: __DIR__ . '/data/releases.sqlite3';
}

function secure_request(): bool
{
    return in_array(strtolower((string)($_SERVER['HTTPS'] ?? '')), ['on', '1'], true) ||
        (PHP_SAPI === 'cli-server' && in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1','::1'], true)
        && in_array($_SERVER['SERVER_NAME'] ?? '', ['localhost','127.0.0.1','::1','[::1]'], true)
        && preg_match('/^(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?$/iD', $_SERVER['HTTP_HOST'] ?? ''));
}

function deployment_defaults(): array
{
    $file = __DIR__ . '/deployment.php';
    return is_file($file) ? require $file : [];
}

function release_db(): PDO
{
    $root = empty($_SERVER['DOCUMENT_ROOT']) ? false : realpath($_SERVER['DOCUMENT_ROOT']);
    if ($root && str_starts_with(__DIR__ . '/', rtrim($root, '/') . '/')) {
        throw new RuntimeException('网站运行目录应指向 public');
    }
    $path = database_path();
    $dir = dirname($path);
    if (!is_dir($dir) && !mkdir($dir, 0700, true) && !is_dir($dir)) {
        throw new RuntimeException('无法建立数据目录');
    }
    $resolved = realpath($path) ?: realpath($dir) . '/' . basename($path);
    if ($root && str_starts_with($resolved, rtrim($root, '/') . '/')) {
        throw new RuntimeException('数据库必须放在网站运行目录以外');
    }
    $newFile = !file_exists($path);
    $db = new PDO('sqlite:' . $path, null, null, [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
    if ($newFile && !chmod($path, 0600)) { throw new RuntimeException('无法设置数据库权限'); }
    $db->exec('PRAGMA busy_timeout = 3000');
    $db->exec('CREATE TABLE IF NOT EXISTS release (
        id INTEGER PRIMARY KEY CHECK (id = 1), revision INTEGER NOT NULL, version TEXT NOT NULL,
        build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL
    )');
    if ((int)$db->query('PRAGMA user_version')->fetchColumn() < 6) {
        $db->exec('BEGIN IMMEDIATE');
        try {
            // Two first requests can reach the version check before either acquires the lock.
            $version = (int)$db->query('PRAGMA user_version')->fetchColumn();
            $seedDigest = null;
            $seedDate = null;
            if ($version === 0) {
                $db->exec("ALTER TABLE release ADD COLUMN sha256 TEXT NOT NULL DEFAULT ''");
                $db->exec('CREATE TABLE admin_failures (address TEXT PRIMARY KEY, failures INTEGER NOT NULL, expires INTEGER NOT NULL)');
            }
            if ($version < 2) {
                $db->exec("CREATE TABLE site (id INTEGER PRIMARY KEY CHECK (id = 1), admin_hash TEXT,
                           avatar_url TEXT NOT NULL DEFAULT '', avatar_revision INTEGER NOT NULL DEFAULT 0)");
                $db->exec('INSERT INTO site (id) VALUES (1)');
                $initial = deployment_defaults();
                if (isset($initial['release']) && !$db->query('SELECT 1 FROM release WHERE id=1')->fetchColumn()) {
                    $stmt = $db->prepare('INSERT INTO release (id,version,build,required,downloadURL,notes,sha256,revision)
                                          VALUES (1,?,?,?,?,?,?,1)');
                    $stmt->execute(published_values($initial['release']));
                    if (!empty($initial['seedPackage'])) { $seedDigest = $initial['release']['sha256']; }
                    $seedDate = $initial['release']['published_at'] ?? null;
                }
            }
            if ($version < 3) {
                $db->exec("CREATE TABLE assets (kind TEXT PRIMARY KEY, digest TEXT NOT NULL, content BLOB NOT NULL);
                    CREATE TABLE activity (id INTEGER PRIMARY KEY, stamp INTEGER NOT NULL, kind TEXT NOT NULL,
                        installation TEXT, address TEXT, model TEXT, os TEXT, version TEXT NOT NULL, build INTEGER NOT NULL);
                    CREATE INDEX activity_stamp ON activity(stamp);
                    CREATE INDEX activity_install ON activity(installation, id);
                    CREATE TABLE installations (digest TEXT PRIMARY KEY) WITHOUT ROWID;
                    CREATE TABLE totals (id INTEGER PRIMARY KEY CHECK (id=1), downloads INTEGER NOT NULL);
                    INSERT INTO totals VALUES (1,0)");
                if ($seedDigest !== null) {
                    $bytes = file_get_contents(__DIR__ . '/data/seed.tipa');
                    if ($bytes === false || hash('sha256', $bytes) !== $seedDigest) {
                        throw new RuntimeException('初始安装包校验失败');
                    }
                    store_asset($db, 'package', $seedDigest, $bytes);
                }
            }
            if ($version < 4) {
                $db->exec('ALTER TABLE release ADD COLUMN published_at INTEGER');
                $db->exec('ALTER TABLE release ADD COLUMN device_support TEXT NOT NULL DEFAULT ' . $db->quote(DEFAULT_DEVICE_SUPPORT));
                $db->exec('ALTER TABLE release ADD COLUMN system_support TEXT NOT NULL DEFAULT ' . $db->quote(DEFAULT_SYSTEM_SUPPORT));
                if (is_int($seedDate) && $seedDate > 0) {
                    $db->prepare('UPDATE release SET published_at=? WHERE id=1')->execute([$seedDate]);
                }
            }
            if ($version < 5) {
                $db->exec("ALTER TABLE site ADD COLUMN about_json TEXT NOT NULL DEFAULT '{}';
                    ALTER TABLE site ADD COLUMN about_revision INTEGER NOT NULL DEFAULT 0;
                    ALTER TABLE release ADD COLUMN file_revision INTEGER;
                    UPDATE release SET file_revision=revision;
                    PRAGMA user_version = 5");
            }
            if ($version < 6) {
                $db->exec("ALTER TABLE site ADD COLUMN portrait_attempt INTEGER NOT NULL DEFAULT 0;
                    ALTER TABLE site ADD COLUMN release_epoch INTEGER NOT NULL DEFAULT 0;
                    CREATE TABLE saved_releases(build INTEGER PRIMARY KEY, snapshot TEXT NOT NULL, package BLOB);
                    CREATE TABLE plugins(id TEXT PRIMARY KEY, name TEXT NOT NULL, version TEXT NOT NULL,
                        help TEXT NOT NULL, notes TEXT NOT NULL, digest TEXT NOT NULL, content BLOB NOT NULL,
                        published INTEGER NOT NULL, revision INTEGER NOT NULL);
                    CREATE TABLE access_config(id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0,
                        account TEXT NOT NULL DEFAULT '', keyword TEXT NOT NULL DEFAULT '', help TEXT NOT NULL DEFAULT '',
                        revision INTEGER NOT NULL DEFAULT 0);
                    INSERT INTO access_config(id) VALUES(1);
                    CREATE TABLE access_codes(id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL, lookup TEXT UNIQUE,
                        secret TEXT, slots INTEGER NOT NULL, days INTEGER NOT NULL, created INTEGER NOT NULL, revoked INTEGER NOT NULL DEFAULT 0);
                    CREATE TABLE grants(installation TEXT PRIMARY KEY, token TEXT NOT NULL UNIQUE, code_id INTEGER NOT NULL,
                        model TEXT NOT NULL, issued INTEGER NOT NULL, expires INTEGER NOT NULL);
                    CREATE INDEX grant_code ON grants(code_id);
                    CREATE TABLE access_failures(address TEXT PRIMARY KEY, failures INTEGER NOT NULL, expires INTEGER NOT NULL);
                    PRAGMA user_version = 6");
                $hash = deployment_defaults()['accessHash'] ?? null;
                if ($hash) {
                    $db->prepare("INSERT INTO access_codes(id,label,secret,slots,days,created) VALUES(1,'初始口令',?,50,0,?)")
                       ->execute([$hash, time()]);
                    $db->exec('UPDATE access_config SET enabled=1');
                }
            }
            $db->exec('COMMIT');
        } catch (Throwable $e) {
            $db->exec('ROLLBACK');
            throw $e;
        }
    }
    return $db;
}

function asset_url(string $kind, string $digest): string
{
    return SITE_ORIGIN . ($kind === 'package' ? '/download.php?file=' : '/avatar.php?file=') . $digest;
}

function store_asset(PDO $db, string $kind, string $digest, string $bytes): void
{
    $stmt = $db->prepare('INSERT OR REPLACE INTO assets (kind,digest,content) VALUES (?,?,?)');
    $stmt->bindValue(1, $kind);
    $stmt->bindValue(2, $digest);
    $stmt->bindValue(3, $bytes, PDO::PARAM_LOB);
    $stmt->execute();
}

function file_key(array $row): string
{
    // A note/policy edit never changes the identity of an external download.
    return $row['sha256'] ?: hash('sha256', $row['build'] . "\n" . $row['downloadURL']);
}

function download_href(array $row): string
{
    return 'download.php?file=' . file_key($row);
}

function package_size(PDO $db, array $row): ?int
{
    if ($row['downloadURL'] === asset_url('package', $row['sha256'])) {
        $size = $db->prepare("SELECT length(content) FROM assets WHERE kind='package' AND digest=?");
        $size->execute([$row['sha256']]);
        return (int)$size->fetchColumn() ?: null;
    }
    // Packages shipped with older deployments lived under public/downloads.
    $parts = parse_url($row['downloadURL']);
    if (strtolower($parts['host'] ?? '') !== 'sq.momowa.cn' || ($parts['port'] ?? 443) !== 443 ||
        !preg_match('~^/downloads/([\w.-]+\.(?:tipa|ipa))$~iD', $parts['path'] ?? '', $match)) { return null; }
    $path = __DIR__ . '/public/downloads/' . $match[1];
    return is_file($path) ? (filesize($path) ?: null) : null;
}

function valid_https_url(string $url): bool
{
    if (strlen($url) > 2048 || !filter_var($url, FILTER_VALIDATE_URL) || preg_match('/[\x00-\x20\x7f\\\\]/', $url)) {
        return false;
    }
    $parts = parse_url($url);
    return strtolower($parts['scheme'] ?? '') === 'https' && !empty($parts['host'])
        && !isset($parts['user']) && !isset($parts['pass']) && !isset($parts['fragment']);
}

function about_profile(PDO $db): array
{
    return $db->query("SELECT avatar_url, avatar_revision, about_json, about_revision,
                       (SELECT digest FROM assets WHERE kind='avatar') AS avatar_digest
                       FROM site WHERE id=1")->fetch(PDO::FETCH_ASSOC);
}

function about_content(array $profile): array
{
    return json_decode($profile['about_json'], true, 16, JSON_THROW_ON_ERROR) +
        ['author'=>'亦辰', 'wechat'=>'-6-6-6666', 'intro'=>'', 'announcement'=>'', 'history'=>[]];
}

function write_about(PDO $db, array $content, int $revision): void
{
    $stmt = $db->prepare('UPDATE site SET about_json=?, about_revision=about_revision+1 WHERE id=1 AND about_revision=?');
    $stmt->execute([json_encode($content, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE), $revision]);
    if ($stmt->rowCount() !== 1) { throw new DomainException('关于页已在别处更新，请核对后重新提交。'); }
}

function save_about(PDO $db, array $form): void
{
    $profile = about_profile($db);
    $revision = filter_var($form['about_revision'] ?? null, FILTER_VALIDATE_INT);
    if ($revision !== (int)$profile['about_revision']) { throw new DomainException('请刷新后重新编辑关于页。'); }
    $about = about_content($profile);
    foreach (['author'=>40, 'wechat'=>80, 'intro'=>200, 'announcement'=>500] as $key => $limit) {
        $value = $form[$key] ?? null;
        if (!is_string($value) || !preg_match('/\A[^\x00-\x08\x0b\x0c\x0e-\x1f]{0,' . $limit . '}\z/u', $value)) {
            throw new InvalidArgumentException('请检查关于页各项内容及长度。');
        }
        $about[$key] = trim($value);
    }
    foreach ($about['history'] as $i => $record) {
        $notes = $form['history'][$record['build']] ?? $record['notes'];
        if (!is_string($notes) || strlen($notes) > 8000 || !preg_match('//u', $notes)) {
            throw new InvalidArgumentException('每条历史更新说明最多 8000 字节。');
        }
        $about['history'][$i]['notes'] = trim($notes);
    }
    write_about($db, $about, $revision);
}

function archive_release(PDO $db, array $old, int $targetBuild): void
{
    $profile = about_profile($db);
    $about = about_content($profile);
    $history = array_values(array_filter($about['history'], static fn($item) => $item['build'] < $targetBuild && $item['build'] !== $old['build']));
    if ($old['build'] < $targetBuild) {
        array_unshift($history, array_intersect_key($old, array_flip(['build', 'version', 'notes'])));
        $db->prepare("INSERT OR REPLACE INTO saved_releases(build,snapshot,package) VALUES(?,?,
            (SELECT content FROM assets WHERE kind='package' AND digest=?))")->execute([
                $old['build'], json_encode($old, JSON_THROW_ON_ERROR), $old['sha256']]);
    }
    $about['history'] = array_slice($history, 0, 5);
    $db->prepare('DELETE FROM saved_releases WHERE build>=?')->execute([$targetBuild]);
    $db->exec('DELETE FROM saved_releases WHERE build NOT IN (SELECT build FROM saved_releases ORDER BY build DESC LIMIT 5)');
    write_about($db, $about, (int)$profile['about_revision']);
}

function publication_revision(PDO $db, ?array $release): int
{
    return $release['revision'] ?? (int)$db->query('SELECT release_epoch FROM site WHERE id=1')->fetchColumn();
}

function previous_release(PDO $db): ?array
{
    $snapshot = $db->query('SELECT snapshot FROM saved_releases ORDER BY build DESC LIMIT 1')->fetchColumn();
    return $snapshot ? json_decode($snapshot, true, 16, JSON_THROW_ON_ERROR) : null;
}

function withdraw_release(PDO $db, array $form): void
{
    if (($form['confirm_withdraw'] ?? '') !== '1') { throw new InvalidArgumentException('请确认要撤回当前版本。'); }
    $db->exec('BEGIN IMMEDIATE');
    try {
        $row = current_release($db);
        if (!$row || ($form['revision'] ?? '') !== (string)$row['revision']) {
            throw new DomainException('线上版本已变更，请刷新后重新核对。');
        }
        $next = previous_release($db);
        $revision = $row['revision'] + 1;
        $db->prepare('UPDATE site SET release_epoch=? WHERE id=1')->execute([$revision]);
        $db->exec("DELETE FROM assets WHERE kind='package'");
        $db->exec('DELETE FROM release WHERE id=1');
        if ($next) {
            $profile = about_profile($db);
            $about = about_content($profile);
            foreach ($about['history'] as $item) {
                if ($item['build'] === $next['build']) { $next['notes'] = $item['notes']; }
            }
            $about['history'] = array_values(array_filter($about['history'], static fn($item) => $item['build'] < $next['build']));
            write_about($db, $about, (int)$profile['about_revision']);
            if ($next['downloadURL'] === asset_url('package', $next['sha256'])) {
                $get = $db->prepare('SELECT package FROM saved_releases WHERE build=?');
                $get->execute([$next['build']]);
                $bytes = $get->fetchColumn();
                if (!$bytes || hash('sha256', $bytes) !== $next['sha256']) {
                    throw new InvalidArgumentException('上版安装包校验失败，已取消撤回。');
                }
                store_asset($db, 'package', $next['sha256'], $bytes);
            }
            $db->prepare('INSERT INTO release(id,revision,version,build,required,downloadURL,notes,sha256,published_at,device_support,system_support,file_revision)
                VALUES(1,?,?,?,?,?,?,?,?,?,?,?)')->execute([$revision,$next['version'],$next['build'],(int)$next['required'],
                    $next['downloadURL'],$next['notes'],$next['sha256'],$next['published_at'],$next['device_support'],$next['system_support'],$next['file_revision']]);
            $db->prepare('DELETE FROM saved_releases WHERE build=?')->execute([$next['build']]);
        }
        $db->exec('COMMIT');
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

function save_avatar(PDO $db, array $input, ?string $image = null, bool $fromLink = false): void
{
    $digest = $image === null ? null : hash('sha256', $image);
    // Only the administrator sees the original address. Clients see a content hash.
    $url = $digest !== null && !$fromLink ? asset_url('avatar', $digest)
        : (is_string($input['avatar_url'] ?? null) ? trim($input['avatar_url']) : null);
    if ($url === null || ($url !== '' && !valid_https_url($url))) {
        throw new InvalidArgumentException('请填写 HTTPS 图片链接，或留空恢复默认头像。');
    }
    $revision = filter_var($input['avatar_revision'] ?? null, FILTER_VALIDATE_INT);
    $db->exec('BEGIN IMMEDIATE');
    try {
        $previous = about_profile($db);
        if ($image === null && $url !== '' &&
            (!$previous['avatar_digest'] || $url !== asset_url('avatar', $previous['avatar_digest']))) {
            throw new InvalidArgumentException('未能获取可用图片，当前头像未更改。请检查链接或直接上传 PNG 或 JPEG。');
        }
        $stmt = $db->prepare('UPDATE site SET avatar_url=?,avatar_revision=avatar_revision+1 WHERE id=1 AND avatar_revision=?');
        $stmt->execute([$url, $revision === false ? -1 : $revision]);
        if ($stmt->rowCount() !== 1) {
            throw new DomainException('头像已在别处修改，请核对当前地址后重试。');
        }
        if ($image !== null) { store_asset($db, 'avatar', $digest, $image); }
        elseif ($url === '') { $db->exec("DELETE FROM assets WHERE kind='avatar'"); }
        $db->exec('COMMIT');
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

function current_release(PDO $db): ?array
{
    $row = $db->query('SELECT revision, file_revision, version, build, required, downloadURL, notes, sha256, published_at,
                              device_support, system_support FROM release WHERE id = 1')
              ->fetch(PDO::FETCH_ASSOC);
    if ($row === false) {
        return null;
    }
    $row['revision'] = (int)$row['revision'];
    $row['build'] = (int)$row['build'];
    $row['required'] = (bool)$row['required'];
    return $row;
}

function release_build(string $value): int|false
{
    return filter_var($value, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1, 'max_range' => 2147483647]]);
}

function published_values(array $input): array
{
    $text = static fn(string $key): string => is_string($input[$key] ?? null) ? trim($input[$key]) : '';
    $version = $text('version');
    $build = release_build($text('build'));
    $url = $text('downloadURL');
    $notes = $text('notes');
    $mode = $text('mode');
    if (!preg_match('/^\d{1,5}(?:\.\d{1,5}){0,2}$/D', $version) || $build === false) {
        throw new InvalidArgumentException('请填写数字版本号和正整数构建号。');
    }
    if (!valid_https_url($url)) {
        throw new InvalidArgumentException('请填写可公开下载的 HTTPS 地址。');
    }
    if (strlen($notes) > 8000 || !preg_match('/\A[^\x00-\x08\x0b\x0c\x0e-\x1f]*\z/u', $notes) || !in_array($mode, ['optional', 'required'], true)) {
        throw new InvalidArgumentException('请检查更新说明长度和更新方式。');
    }
    $digest = strtolower($text('sha256'));
    if ($digest !== '' && !preg_match('/^[a-f0-9]{64}$/D', $digest)) {
        throw new InvalidArgumentException('SHA-256 应为 64 个十六进制字符。');
    }
    return [$version, $build, $mode === 'required' ? 1 : 0, $url, $notes, $digest];
}

final class ConfirmBuild extends InvalidArgumentException {}
final class FreshNotesRequired extends InvalidArgumentException {}

function publish(PDO $db, array $input, ?string $package = null): void
{
    $values = published_values($input);
    $revision = filter_var($input['revision'] ?? null, FILTER_VALIDATE_INT);
    $db->exec('BEGIN IMMEDIATE');
    try {
        $old = current_release($db);
        if (publication_revision($db, $old) !== $revision) {
            throw new DomainException('版本已在别处修改。请刷新页面后重新提交。');
        }
        $gateway = parse_url($values[3]);
        if (strtolower($gateway['host']) === 'sq.momowa.cn' && rawurldecode($gateway['path'] ?? '') === '/download.php'
            && ($values[3] !== asset_url('package', $values[5]) ||
                ($package === null && ($old['downloadURL'] ?? '') !== $values[3]))) {
            throw new InvalidArgumentException('请选择安装包文件，或填写实际文件的 HTTPS 地址。');
        }
        if ($package === null && $old && $values[3] === asset_url('package', $values[5]) &&
            ($values[0] !== $old['version'] || $values[1] !== $old['build'])) {
            throw new InvalidArgumentException('更改版本号或构建号时，请上传对应安装包。');
        }
        if ($old && $values[1] === $old['build'] && $values[0] !== $old['version']) {
            throw new InvalidArgumentException('同一构建号须对应同一版本名。');
        }
        if ($old && ($values[1] < $old['build'] || $values[1] - $old['build'] >= 100)
            && ($input['confirm_build'] ?? '') !== (string)$values[1]) {
            throw new ConfirmBuild("线上构建是 {$old['build']}，本次将发布 {$values[1]}。请核对安装包并再次输入目标构建号。");
        }
        // Compare the validated package build with the policy under the same write lock.
        if (isset($input['reviewed_build']) && $input['reviewed_build'] !== (string)$values[1]) {
            throw new InvalidArgumentException("安装包中的构建号是 {$values[1]}，与预览时不同。请重新核对。");
        }
        $alreadyRequired = $old && $old['required'] && $old['build'] === $values[1];
        if ($values[2] && !$alreadyRequired && ($input['confirm_required'] ?? null) !== '1') {
            throw new InvalidArgumentException("请勾选确认。发布后，低于构建 {$values[1]} 的用户需要更新才能继续使用。");
        }
        if (isset($input['reviewed_sha']) && $input['reviewed_sha'] !== $values[5]) {
            throw new InvalidArgumentException('安装包与预览时不同，请重新选择。');
        }
        $newBuild = !$old || $old['build'] !== $values[1];
        if ($newBuild) {
            $normalize = static fn(string $s) => preg_replace('/[\s\p{Z}\x{200B}\x{FEFF}]+/u', '', $s);
            $notes = $normalize($values[4]);
            if ($notes === '' || ($old && $notes === $normalize($old['notes']))) {
                throw new FreshNotesRequired('请填写本次更新说明，不能留空或沿用上一版说明。');
            }
        }
        $support = [];
        foreach (['device_support' => DEFAULT_DEVICE_SUPPORT, 'system_support' => DEFAULT_SYSTEM_SUPPORT] as $key => $default) {
            $text = $input[$key] ?? $old[$key] ?? $default;
            if (!is_string($text) || strlen($text) > 800 || !preg_match('/\A.{1,200}\z/us', trim($text))) {
                throw new InvalidArgumentException('请填写适用设备和支持的系统，每项最多 200 字。');
            }
            $support[] = trim($text);
        }
        if ($old && $newBuild) { archive_release($db, $old, $values[1]); }
        $publishedAt = $newBuild ? time() : $old['published_at'];
        $fileRevision = !$newBuild && $old['downloadURL'] === $values[3] && $old['sha256'] === $values[5]
            ? $old['file_revision'] : $revision + 1;
        $stmt = $db->prepare('INSERT OR REPLACE INTO release
            (id,version,build,required,downloadURL,notes,sha256,revision,published_at,device_support,system_support,file_revision)
            VALUES (1,?,?,?,?,?,?,?,?,?,?,?)');
        $stmt->execute([...$values, $revision + 1, $publishedAt, ...$support, $fileRevision]);
        if ($package !== null) { store_asset($db, 'package', $values[5], $package); }
        elseif ($values[3] !== asset_url('package', $values[5])) { $db->exec("DELETE FROM assets WHERE kind='package'"); }
        $db->exec('COMMIT');
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

function h(string $s): string
{
    return htmlspecialchars($s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

function site_headers(bool $publisher = false): void
{
    header('Cache-Control: no-store');
    header('X-Content-Type-Options: nosniff');
    header('Referrer-Policy: no-referrer');
    $scripts = $publisher ? "; script-src 'self'; connect-src 'self'" : '';
    header("Content-Security-Policy: default-src 'none'; style-src 'self'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'" . $scripts);
}

function page_start(string $title, string $view = 'download-page'): void
{
    ?><!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?=h($title)?> · 灵动岛美化</title><link rel="icon" href="icon.png"><link rel="stylesheet" href="style.css?v=109">
<?php if ($view === 'console'): ?><script src="admin.js?v=109" defer></script><?php endif ?>
</head><body>
<main class="<?=h($view)?>">
<?php
}

function console_start(string $tab): void
{
    $tabs = ['publish'=>'发布版本', 'plugins'=>'播放器插件', 'access'=>'使用授权', 'stats'=>'下载与使用', 'avatar'=>'关于页', 'account'=>'账号'];
    $short = ['publish'=>'发布', 'plugins'=>'插件', 'access'=>'授权', 'stats'=>'统计', 'avatar'=>'关于', 'account'=>'账号'];
    page_start($tabs[$tab], 'console');
?>
<header class="masthead"><a class="brand" href="admin.php"><img src="icon.png" width="38" height="38" alt="">灵动岛美化</a>
<a class="visit" href="./" target="_blank" rel="noopener">查看下载页 <span aria-hidden="true">↗</span></a></header>
<nav aria-label="后台功能">
<?php foreach ($tabs as $key => $label): ?>
<a href="?tab=<?=$key?>"<?=$key === $tab ? ' aria-current="page"' : ''?> aria-label="<?=$label?>"><span><?=$label?></span><span class="compact"><?=$short[$key]?></span></a>
<?php endforeach ?>
</nav>
<?php
}
