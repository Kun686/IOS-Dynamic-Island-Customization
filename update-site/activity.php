<?php
declare(strict_types=1);

const DETAIL_LIFETIME = 90 * 86400;
const DEVICE_NAMES = [
    'iPhone15,2' => 'iPhone 14 Pro', 'iPhone15,3' => 'iPhone 14 Pro Max',
    'iPhone15,4' => 'iPhone 15', 'iPhone15,5' => 'iPhone 15 Plus',
    'iPhone16,1' => 'iPhone 15 Pro', 'iPhone16,2' => 'iPhone 15 Pro Max'
];

function prune_activity(PDO $db): void
{
    $db->prepare('DELETE FROM activity WHERE stamp < ?')->execute([time() - DETAIL_LIFETIME]);
}

function record_activity(PDO $db, string $kind, string $version, int $build, ?string $installation,
                         ?string $model, ?string $os): void
{
    $ip = filter_var($_SERVER['REMOTE_ADDR'] ?? '', FILTER_VALIDATE_IP);
    try {
        $db->beginTransaction();
        prune_activity($db);
        if ($kind === 'download') { $db->exec('UPDATE totals SET downloads=downloads+1 WHERE id=1'); }
        else { $db->prepare('INSERT OR IGNORE INTO installations VALUES (?)')->execute([$installation]); }
        $db->prepare('INSERT INTO activity (stamp,kind,installation,address,model,os,version,build) VALUES (?,?,?,?,?,?,?,?)')
            ->execute([time(), $kind, $installation, $ip ? inet_ntop(inet_pton($ip)) : null, $model, $os, $version, $build]);
        $db->commit();
    } catch (PDOException $e) {
        if ($db->inTransaction()) { $db->rollBack(); }
        error_log('IslandKit: statistics write unavailable');
    }
}

function record_app_open(PDO $db): void
{
    $id = $_SERVER['HTTP_X_IK_INSTALLATION'] ?? '';
    $model = $_SERVER['HTTP_X_IK_MODEL'] ?? '';
    $os = $_SERVER['HTTP_X_IK_IOS'] ?? '';
    $version = $_SERVER['HTTP_X_IK_VERSION'] ?? '';
    $build = filter_var($_SERVER['HTTP_X_IK_BUILD'] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1, 'max_range' => 2147483647]]);
    if ($_SERVER['REQUEST_METHOD'] !== 'GET' || !preg_match('/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/iD', $id) ||
        !preg_match('/^[a-zA-Z0-9_,.-]{1,40}$/D', $model) || !preg_match('/^\d{1,3}(\.\d{1,3}){0,2}$/D', $os) ||
        !preg_match('/^\d{1,5}(\.\d{1,5}){0,2}$/D', $version) || !$build) { return; }
    record_activity($db, 'open', $version, $build, hash('sha256', strtolower($id)), $model, $os);
}

function record_download(PDO $db, array $release): void
{
    $agent = substr($_SERVER['HTTP_USER_AGENT'] ?? '', 0, 512);
    $model = preg_match('/\b(iPhone|iPad|iPod)\b/', $agent, $match) ? $match[1] : null;
    $os = $model && preg_match('/\bOS (\d{1,3}(?:_\d{1,3}){1,2})\b/', $agent, $match)
        ? str_replace('_', '.', $match[1]) : null;
    record_activity($db, 'download', $release['version'], $release['build'], null, $model, $os);
}

function activity_report(PDO $db, string $filter, int $before): array
{
    prune_activity($db);
    $summary = $db->query("SELECT downloads,
        (SELECT COUNT(*) FROM installations) AS installs,
        (SELECT COUNT(DISTINCT installation) FROM activity WHERE stamp >= CAST(strftime('%s','now') AS INTEGER)-604800) AS weekly,
        (SELECT COUNT(DISTINCT address) FROM activity WHERE kind='download') AS download_ips FROM totals")->fetch(PDO::FETCH_ASSOC);
    $versions = $db->query('SELECT a.version,a.build,COUNT(*) AS n FROM activity a JOIN
        (SELECT MAX(id) AS id FROM activity WHERE installation IS NOT NULL GROUP BY installation) latest ON latest.id=a.id
        GROUP BY a.version,a.build ORDER BY n DESC,a.build DESC')->fetchAll(PDO::FETCH_ASSOC);
    $where = [];
    $args = [];
    $ambiguous = false;
    if (preg_match('/^[0-9a-f]{8}$/iD', $filter)) {
        $prefix = strtolower($filter) . '*';
        $where[] = 'installation GLOB ?';
        $args[] = $prefix;
        $matches = $db->prepare('SELECT DISTINCT installation FROM activity WHERE installation GLOB ? LIMIT 2');
        $matches->execute([$prefix]);
        $ambiguous = count($matches->fetchAll(PDO::FETCH_COLUMN)) > 1;
    } elseif ($filter !== '') {
        $where[] = '(address=? OR model=? COLLATE NOCASE)';
        $args[] = filter_var($filter, FILTER_VALIDATE_IP) ? inet_ntop(inet_pton($filter)) : $filter;
        $args[] = array_search($filter, DEVICE_NAMES, true) ?: $filter;
    }
    if ($before > 0) { $where[] = 'id < ?'; $args[] = $before; }
    $sql = 'SELECT id,stamp,kind,model,os,address,version,build,upper(substr(installation,1,8)) AS code FROM activity';
    $q = $db->prepare($sql . ($where ? ' WHERE ' . implode(' AND ', $where) : '') . ' ORDER BY id DESC LIMIT 51');
    $q->execute($args);
    $firstDay = intdiv(time() + 28800, 86400) * 86400 - 28800 - 13 * 86400;
    $daily = [];
    for ($i = 0; $i < 14; $i++) { $daily[gmdate('Y-m-d', $firstDay + $i * 86400 + 28800)] = 0; }
    $days = $db->prepare("SELECT date(stamp,'unixepoch','+8 hours') AS day,COUNT(*) AS n FROM activity
                          WHERE kind='open' AND stamp>=? AND stamp<? GROUP BY day");
    $days->execute([$firstDay, $firstDay + 14 * 86400]);
    foreach ($days as $day) { $daily[$day['day']] = (int)$day['n']; }
    return [$summary, $versions, $q->fetchAll(PDO::FETCH_ASSOC), $daily, $ambiguous];
}
