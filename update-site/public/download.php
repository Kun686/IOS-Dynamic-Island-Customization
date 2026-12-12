<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/activity.php';
site_headers();
$method = $_SERVER['REQUEST_METHOD'];
if (!in_array($method, ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
try {
    $db = release_db();
    $row = current_release($db);
    $managed = $row && $row['downloadURL'] === asset_url('package', $row['sha256']);
    $legacy = $row && !$managed && !isset($_GET['file']) && ($_GET['r'] ?? null) === (string)$row['file_revision'];
    if (!$row || (!$legacy && ($_GET['file'] ?? null) !== file_key($row))) {
        http_response_code(410);
        page_start('版本已变更');
        exit('<h1>版本已更新，请重新检查</h1><p><a href="./">查看最新版本并下载</a></p></main></body></html>');
    }
    $range = $_SERVER['HTTP_RANGE'] ?? '';
    if (!$managed) {
        // Third-party hosts report neither transfer completion nor actual device model.
        if ($method === 'GET' && ($range === '' || preg_match('/^bytes=0-\d*$/D', $range))) { record_download($db, $row); }
        header('Location: ' . $row['downloadURL'], true, 302);
        exit;
    }
    $stmt = $db->prepare("SELECT length(content) AS size FROM assets WHERE kind='package' AND digest=?");
    $stmt->execute([$row['sha256']]);
    $size = (int)$stmt->fetchColumn();
    $stmt->closeCursor();
    if (!$size) { http_response_code(404); exit('安装包暂不可用，请稍后重试。'); }
    $start = 0;
    $end = $size - 1;
    if ($range !== '') {
        $valid = preg_match('/^bytes=(\d{0,18})-(\d{0,18})$/D', $range, $match) && ($match[1] !== '' || $match[2] !== '');
        if ($valid) {
            if ($match[1] === '') { $start = max(0, $size - (int)$match[2]); }
            else {
                $start = (int)$match[1];
                if ($match[2] !== '') { $end = min($end, (int)$match[2]); }
            }
        }
        if (!$valid || $start > $end) {
            http_response_code(416);
            header("Content-Range: bytes */$size");
            exit;
        }
    }
    $length = $end - $start + 1;
    if ($method === 'GET') {
        $stmt = $db->prepare("SELECT substr(content,?,?) FROM assets WHERE kind='package' AND digest=?");
        $stmt->execute([$start + 1, $length, $row['sha256']]);
        $bytes = $stmt->fetchColumn();
        $stmt->closeCursor();
        if ($bytes === false || strlen($bytes) !== $length) { http_response_code(410); exit('版本已变更，请返回下载页。'); }
        if ($start === 0) { record_download($db, $row); }
    }
    if ($range !== '') { http_response_code(206); header("Content-Range: bytes $start-$end/$size"); }
    header('Accept-Ranges: bytes');
    header('Content-Type: application/octet-stream');
    $filename = rawurlencode('灵动岛_' . $row['version'] . '.tipa');
    header('Content-Disposition: attachment; filename="IslandKit-' . $row['version'] . '-' . $row['build'] .
        ".tipa\"; filename*=UTF-8''" . $filename);
    header("Content-Length: $length");
    if ($method === 'GET') { echo $bytes; }
} catch (Throwable $e) { http_response_code(503); echo '下载暂不可用，请稍后重试。'; }
