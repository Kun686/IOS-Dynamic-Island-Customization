<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
header('Content-Type: application/json; charset=utf-8');
try {
    $db = release_db();
    $row = current_release($db);
    if ($row !== null) {
        unset($row['revision']);
    }
    echo json_encode(['schema' => 1, 'appId' => APP_ID, 'release' => $row,
        'avatarURL' => about_profile($db)['avatar_url'] ?: DEFAULT_AVATAR_URL],
        JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
} catch (Throwable $e) {
    http_response_code(503);
    echo '{"error":"release_unavailable"}';
}
