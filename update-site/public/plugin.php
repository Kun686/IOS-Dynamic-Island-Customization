<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/plugins.php';
site_headers();
$method = $_SERVER['REQUEST_METHOD'];
if (!in_array($method, ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
$id = $_GET['id'] ?? null;
try {
    $db = release_db();
    $item = is_string($id) ? (player_plugins($db)[$id] ?? null) : null;
    if ($item && !isset($item['path'])) {
        $stmt = $db->prepare('SELECT content FROM plugins WHERE id=? AND digest=?');
        $stmt->execute([$id,$item['sha256']]);
        $content = $stmt->fetchColumn();
    }
} catch (Throwable $e) { http_response_code(503); exit('插件暂不可用。'); }
if (!$item || !empty($_SERVER['PATH_INFO'])) { http_response_code(404); exit('此插件暂未提供。'); }
$digest = isset($item['path']) ? hash_file('sha256', $item['path']) : hash('sha256', $content ?: '');
if ($item['sha256'] !== $digest) { http_response_code(503); exit('插件校验失败，请联系站主。'); }
header('Content-Type: application/vnd.debian.binary-package');
header('Content-Disposition: attachment; filename="' . $item['file'] . '"');
header('Content-Length: ' . $item['size']);
if ($method === 'GET') {
    if (isset($item['path'])) { readfile($item['path']); }
    else { echo $content; }
}
