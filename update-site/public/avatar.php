<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
if (!in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
$digest = $_GET['file'] ?? null;
if (!is_string($digest) || !preg_match('/^[a-f0-9]{64}$/D', $digest)) { http_response_code(404); exit; }
try {
    $stmt = release_db()->prepare("SELECT content FROM assets WHERE kind='avatar' AND digest=?");
    $stmt->execute([$digest]);
    $image = $stmt->fetchColumn();
    if ($image === false) { http_response_code(404); exit; }
    $mime = @getimagesizefromstring($image)['mime'] ?? '';
    if (!in_array($mime, ['image/png','image/jpeg','image/webp','image/avif'], true)) { http_response_code(404); exit; }
    header('Content-Type: ' . $mime);
    header('Cache-Control: public, max-age=86400, immutable');
    header('Content-Length: ' . strlen($image));
    if ($_SERVER['REQUEST_METHOD'] === 'GET') { echo $image; }
} catch (Throwable $e) { http_response_code(503); }
