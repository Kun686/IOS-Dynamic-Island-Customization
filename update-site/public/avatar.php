<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
if (!in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
$latest = isset($_GET['current']);
$digest = $_GET['file'] ?? null;
if (!$latest && (!is_string($digest) || !preg_match('/^[a-f0-9]{64}$/D', $digest))) { http_response_code(404); exit; }
try {
    $db = release_db();
    if ($latest) {
        $profile = about_profile($db);
        // Migrated direct links are fetched at most once an hour. Never expose the original URL to clients.
        if (!$profile['avatar_digest'] && $profile['avatar_url'] !== '' && $_SERVER['REQUEST_METHOD'] === 'GET') {
            $claim = $db->prepare('UPDATE site SET portrait_attempt=? WHERE id=1 AND avatar_revision=? AND portrait_attempt<?');
            $claim->execute([time(), $profile['avatar_revision'], time() - 3600]);
            if ($claim->rowCount()) {
                require dirname(__DIR__) . '/uploads.php';
                $image = fetch_portrait($profile['avatar_url']);
                if ($image !== null) {
                    try { save_avatar($db, $profile, $image, true); }
                    catch (DomainException $e) { /* A concurrent administrator save takes precedence. */ }
                }
            }
            $profile = about_profile($db);
        }
        $digest = $profile['avatar_digest'];
        if (!$digest) {
            http_response_code($profile['avatar_url'] === '' ? 204 : 409);
            exit;
        }
    }
    $stmt = $db->prepare('SELECT content FROM assets WHERE kind=? AND digest=?');
    $stmt->execute([!$latest && isset($_GET['qr']) ? 'qr' : 'avatar', $digest]);
    $image = $stmt->fetchColumn();
    if ($image === false) { http_response_code(404); exit; }
    $mime = @getimagesizefromstring($image)['mime'] ?? '';
    if (!in_array($mime, ['image/png','image/jpeg','image/webp','image/avif'], true)) { http_response_code(404); exit; }
    header('Content-Type: ' . $mime);
    if (!$latest) { header('Cache-Control: public, max-age=86400, immutable'); }
    header('X-IK-Avatar: ' . $digest);
    header('Content-Length: ' . strlen($image));
    if ($_SERVER['REQUEST_METHOD'] === 'GET') { echo $image; }
} catch (Throwable $e) { http_response_code(503); }
