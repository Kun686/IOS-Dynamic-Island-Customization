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
    if ((int)$db->query('PRAGMA user_version')->fetchColumn() < 5) {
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
                // Keep the one valid pre-upgrade ?r= link until its package changes.
                $db->exec('ALTER TABLE release ADD COLUMN legacy_revision INTEGER');
                $db->prepare('UPDATE release SET legacy_revision=revision WHERE downloadURL <> (? || sha256)')
                   ->execute([asset_url('package', '')]);
                $db->exec('PRAGMA user_version = 5');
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

function download_id(array $row): string
{
    // External packages may have no checksum. Do not expose a URL hash as a file checksum.
    return $row['sha256'] !== '' ? $row['sha256'] : hash('sha256', $row['build'] . "\n" . $row['downloadURL']);
}

function download_href(array $row): string
{
    return 'download.php?file=' . download_id($row);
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
    return $db->query("SELECT avatar_url, avatar_revision, (SELECT digest FROM assets WHERE kind='avatar') AS avatar_digest
                       FROM site WHERE id=1")->fetch(PDO::FETCH_ASSOC);
}

const AVATAR_CONFLICT = '头像已在别处修改，请核对当前地址后重试。';

function save_avatar(PDO $db, array $input, ?string $image = null, bool $fromLink = false): void
{
    $digest = $image === null ? null : hash('sha256', $image);
    // Keep an editable source link alongside the stored image.
    $url = $digest !== null && !$fromLink ? asset_url('avatar', $digest)
        : (is_string($input['avatar_url'] ?? null) ? trim($input['avatar_url']) : null);
    if ($url === null || ($url !== '' && !valid_https_url($url))) {
        throw new InvalidArgumentException('头像地址未通过校验。请填写 HTTPS 图片链接，或留空恢复默认头像。');
    }
    $revision = filter_var($input['avatar_revision'] ?? null, FILTER_VALIDATE_INT);
    $db->exec('BEGIN IMMEDIATE');
    try {
        $stmt = $db->prepare('UPDATE site SET avatar_url=?,avatar_revision=avatar_revision+1 WHERE id=1 AND avatar_revision=?');
        $stmt->execute([$url, $revision === false ? -1 : $revision]);
        if ($stmt->rowCount() !== 1) {
            throw new DomainException(AVATAR_CONFLICT);
        }
        if ($image !== null) { store_asset($db, 'avatar', $digest, $image); }
        elseif ($url === '') { $db->exec("DELETE FROM assets WHERE kind='avatar'"); }
        elseif (str_starts_with($url, asset_url('avatar', ''))) {
            $active = about_profile($db)['avatar_digest'];
            if (!$active || $url !== asset_url('avatar', $active)) {
                throw new InvalidArgumentException('本站头像地址已失效，请重新上传图片。');
            }
        }
        $db->exec('COMMIT');
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

function current_release(PDO $db): ?array
{
    $row = $db->query('SELECT revision, legacy_revision, version, build, required, downloadURL, notes, sha256, published_at,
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
    if (strlen($notes) > 8000 || !preg_match('//u', $notes) || !in_array($mode, ['optional', 'required'], true)) {
        throw new InvalidArgumentException('请检查更新说明长度和更新方式。');
    }
    $digest = strtolower($text('sha256'));
    if ($digest !== '' && !preg_match('/^[a-f0-9]{64}$/D', $digest)) {
        throw new InvalidArgumentException('SHA-256 应为 64 个十六进制字符。');
    }
    return [$version, $build, $mode === 'required' ? 1 : 0, $url, $notes, $digest];
}

final class ConfirmBuild extends InvalidArgumentException {}
final class InvalidReleaseNotes extends InvalidArgumentException {}

function publish(PDO $db, array $input, ?string $package = null): void
{
    $values = published_values($input);
    $revision = filter_var($input['revision'] ?? null, FILTER_VALIDATE_INT);
    $db->exec('BEGIN IMMEDIATE');
    try {
        $old = current_release($db);
        if (($old['revision'] ?? 0) !== $revision) {
            throw new DomainException('版本已在别处修改。请刷新页面后重新提交。');
        }
        if ($values[1] !== ($old['build'] ?? null)) {
            // A browser posts textarea line breaks as CRLF, even for LF-only seed notes.
            // New input has passed UTF-8 validation. A corrupt legacy row must still be replaceable.
            $compare = static fn(string $notes): string => trim(preg_replace('/\s+/u', ' ', $notes) ?? '');
            $notes = $compare($values[4]);
            if ($notes === '' || $notes === $compare($old['notes'] ?? '')) {
                throw new InvalidReleaseNotes($old
                    ? '构建号已变化，即使只更正构建号，也要为新构建填写与上一版不同的更新说明。'
                    : '首次发布请填写更新说明。');
            }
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
        if ($values[2] && isset($input['reviewed_build']) && $input['reviewed_build'] !== (string)$values[1]) {
            throw new InvalidArgumentException("安装包中的构建号是 {$values[1]}，与预览时不同。请重新核对。");
        }
        $alreadyRequired = $old && $old['required'] && $old['build'] === $values[1];
        if ($values[2] && !$alreadyRequired && ($input['confirm_required'] ?? null) !== '1') {
            throw new InvalidArgumentException("请勾选确认。发布后，低于构建 {$values[1]} 的用户需要更新才能继续使用。");
        }
        $support = [];
        foreach (['device_support' => DEFAULT_DEVICE_SUPPORT, 'system_support' => DEFAULT_SYSTEM_SUPPORT] as $key => $default) {
            $text = $input[$key] ?? $old[$key] ?? $default;
            if (!is_string($text) || strlen($text) > 800 || !preg_match('/\A.{1,200}\z/us', trim($text))) {
                throw new InvalidArgumentException('请填写适用设备和支持的系统，每项最多 200 字。');
            }
            $support[] = trim($text);
        }
        $publishedAt = $old && $old['build'] === $values[1] ? $old['published_at'] : time();
        $legacy = $old['legacy_revision'] ?? null;
        if ($legacy !== null && download_id($old) !== download_id([
            'build' => $values[1], 'downloadURL' => $values[3], 'sha256' => $values[5],
        ])) { $legacy = null; }
        $stmt = $db->prepare('INSERT OR REPLACE INTO release
            (id,version,build,required,downloadURL,notes,sha256,revision,published_at,device_support,system_support,legacy_revision)
            VALUES (1,?,?,?,?,?,?,?,?,?,?,?)');
        $stmt->execute([...$values, $revision + 1, $publishedAt, ...$support, $legacy]);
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
<title><?=h($title)?> · 灵动岛美化</title><link rel="icon" href="icon.png"><link rel="stylesheet" href="style.css?v=107">
<?php if ($view === 'console'): ?><script src="admin.js?v=109" defer></script><?php endif ?>
</head><body>
<main class="<?=h($view)?>">
<?php
}

function console_start(string $tab): void
{
    $tabs = ['publish'=>'发布版本', 'stats'=>'下载与使用', 'avatar'=>'关于页头像', 'account'=>'账号'];
    $short = ['publish'=>'发布', 'stats'=>'统计', 'avatar'=>'头像', 'account'=>'账号'];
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
