<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/activity.php';
site_headers();
header('Content-Type: application/json; charset=utf-8');
try {
    $db = release_db();
    $row = current_release($db);
    if ($row !== null) {
        // External origins still go through the app's existing trusted-site fallback.
        if (strtolower(parse_url($row['downloadURL'], PHP_URL_HOST)) === 'sq.momowa.cn' &&
            (parse_url($row['downloadURL'], PHP_URL_PORT) ?? 443) === 443) {
            $row['downloadURL'] = SITE_ORIGIN . '/' . download_href($row);
        }
        unset($row['revision'], $row['published_at'], $row['device_support'], $row['system_support']);
    }
    record_app_open($db);
    $profile = about_profile($db);
    $portrait = $profile['avatar_digest'] ? asset_url('avatar', $profile['avatar_digest'])
        : ($profile['avatar_url'] ?: DEFAULT_AVATAR_URL);
    echo json_encode(['schema' => 1, 'appId' => APP_ID, 'release' => $row,
        'avatarURL' => $portrait],
        JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
} catch (Throwable $e) {
    http_response_code(503);
    echo '{"error":"release_unavailable"}';
}
