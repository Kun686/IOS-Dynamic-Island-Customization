<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/uploads.php';
site_headers();
if (!in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
$digest = $_GET['file'] ?? null;
if (!is_string($digest) || !preg_match('/^[a-f0-9]{64}$/D', $digest)) { http_response_code(404); exit; }
try {
    $stmt = release_db()->prepare("SELECT content FROM assets WHERE kind='avatar' AND digest=?");
    $stmt->execute([$digest]);
    $bytes = $stmt->fetchColumn();
    if ($bytes === false || !($mime = portrait_mime($bytes))) { http_response_code(404); exit; }
    header('Content-Type: ' . $mime);
    header('Cache-Control: public, max-age=86400, immutable');
    header('Content-Length: ' . strlen($bytes));
    if ($_SERVER['REQUEST_METHOD'] === 'GET') { echo $bytes; }
} catch (Throwable $e) { http_response_code(503); }
