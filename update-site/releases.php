<?php
declare(strict_types=1);

const APP_ID = 'com.YiChen.LDDMH';

function release_db(): PDO
{
    $path = getenv('IK_UPDATE_DB') ?: __DIR__ . '/data/releases.sqlite3';
    $dir = dirname($path);
    if (!is_dir($dir) && !mkdir($dir, 0700, true) && !is_dir($dir)) {
        throw new RuntimeException('无法建立数据目录');
    }
    $db = new PDO('sqlite:' . $path, null, null, [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
    $db->exec('PRAGMA busy_timeout = 3000');
    $db->exec('CREATE TABLE IF NOT EXISTS release (
        id INTEGER PRIMARY KEY CHECK (id = 1), revision INTEGER NOT NULL, version TEXT NOT NULL,
        build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL
    )');
    if ((int)$db->query('PRAGMA user_version')->fetchColumn() === 0) {
        $db->exec('BEGIN IMMEDIATE');
        try {
            // Two first requests can reach the version check before either acquires the lock.
            if ((int)$db->query('PRAGMA user_version')->fetchColumn() === 0) {
                $db->exec("ALTER TABLE release ADD COLUMN sha256 TEXT NOT NULL DEFAULT ''");
                $db->exec('CREATE TABLE admin_failures (address TEXT PRIMARY KEY, failures INTEGER NOT NULL, expires INTEGER NOT NULL)');
                $db->exec('PRAGMA user_version = 1');
            }
            $db->exec('COMMIT');
        } catch (Throwable $e) {
            $db->exec('ROLLBACK');
            throw $e;
        }
    }
    return $db;
}

function current_release(PDO $db): ?array
{
    $row = $db->query('SELECT revision, version, build, required, downloadURL, notes, sha256 FROM release WHERE id = 1')
              ->fetch(PDO::FETCH_ASSOC);
    if ($row === false) {
        return null;
    }
    $row['revision'] = (int)$row['revision'];
    $row['build'] = (int)$row['build'];
    $row['required'] = (bool)$row['required'];
    return $row;
}

function published_values(array $input): array
{
    $text = static fn(string $key): string => is_string($input[$key] ?? null) ? trim($input[$key]) : '';
    $version = $text('version');
    $build = filter_var($text('build'), FILTER_VALIDATE_INT, ['options' => ['min_range' => 1, 'max_range' => 2147483647]]);
    $url = $text('downloadURL');
    $parts = parse_url($url);
    $notes = $text('notes');
    $mode = $text('mode');
    if (!preg_match('/^\d{1,5}(?:\.\d{1,5}){0,2}$/D', $version) || $build === false) {
        throw new InvalidArgumentException('请填写数字版本号和正整数构建号。');
    }
    if (strlen($url) > 2048 || !filter_var($url, FILTER_VALIDATE_URL) || strtolower($parts['scheme'] ?? '') !== 'https'
        || empty($parts['host']) || isset($parts['user']) || isset($parts['pass']) || isset($parts['fragment'])
        || preg_match('/[\x00-\x20\x7f\\\\]/', $url)) {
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

function publish(PDO $db, array $input): void
{
    $values = published_values($input);
    $revision = filter_var($input['revision'] ?? null, FILTER_VALIDATE_INT);
    $db->exec('BEGIN IMMEDIATE');
    try {
        $old = current_release($db);
        if (($old['revision'] ?? 0) !== $revision) {
            throw new DomainException('版本已在别处修改。请刷新页面后重新提交。');
        }
        if ($old && $values[1] === $old['build'] && $values[0] !== $old['version']) {
            throw new InvalidArgumentException('同一构建号须对应同一版本名。');
        }
        if ($old && ($values[1] < $old['build'] || $values[1] - $old['build'] >= 100)
            && ($input['confirm_build'] ?? '') !== (string)$values[1]) {
            throw new ConfirmBuild("线上构建是 {$old['build']}，本次将发布 {$values[1]}。请核对安装包并再次输入目标构建号。");
        }
        $stmt = $db->prepare('INSERT OR REPLACE INTO release (id,version,build,required,downloadURL,notes,sha256,revision)
                              VALUES (1,?,?,?,?,?,?,?)');
        $stmt->execute([...$values, $revision + 1]);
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

function site_headers(): void
{
    header('Cache-Control: no-store');
    header('X-Content-Type-Options: nosniff');
    header('Referrer-Policy: no-referrer');
    header("Content-Security-Policy: default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
}

function page_start(string $title, bool $admin = false): void
{
    ?><!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?=h($title)?> · 灵动岛美化</title><link rel="stylesheet" href="style.css"></head><body>
<header><a class="brand" href="./"><i aria-hidden="true"></i>灵动岛美化</a>
<a href="<?=$admin ? './' : 'admin.php'?>"><?=$admin ? '查看发布页' : '发布管理'?></a></header><main>
<?php
}
