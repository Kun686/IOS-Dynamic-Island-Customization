<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/activity.php';
require dirname(__DIR__) . '/access.php';
require dirname(__DIR__) . '/plugins.php';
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
        unset($row['revision'], $row['file_revision'], $row['published_at'], $row['device_support'], $row['system_support']);
    }
    record_app_open($db);
    $profile = about_profile($db);
    $portrait = $profile['avatar_digest'] ? asset_url('avatar', $profile['avatar_digest'])
        : SITE_ORIGIN . '/about-default.png';
    $payload = ['schema'=>1, 'appId'=>APP_ID, 'release'=>$row, 'avatarURL'=>$portrait, 'about'=>about_content($profile)];
    $payload['access'] = access_status($db, $_SERVER['HTTP_X_IK_GRANT'] ?? '');
    header('Vary: X-IK-Grant');
    $payload['plugins'] = [];
    foreach (player_plugins($db) as $plugin) {
        $payload['plugins'][] = array_intersect_key($plugin, array_flip(['id','name','version','sha256','notes','file']));
    }
    // Preserve the update policy even if the archived notes exceed older clients' 32 KiB limit.
    while (true) {
        $json = json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (strlen($json) <= 32768) { break; }
        if (!empty($payload['about']['history'])) { array_pop($payload['about']['history']); }
        elseif (!empty($payload['plugins'])) { array_pop($payload['plugins']); }
        elseif (isset($payload['about'])) { unset($payload['about']); }
        else { throw new RuntimeException('版本数据超长'); }
    }
    echo $json;
} catch (Throwable $e) {
    http_response_code(503);
    echo '{"error":"release_unavailable"}';
}
