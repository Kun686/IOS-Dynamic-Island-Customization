<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/access.php';
site_headers();
header('Content-Type: application/json; charset=utf-8');
if (!secure_request()) { http_response_code(403); exit('{}'); }
if ($_SERVER['REQUEST_METHOD'] !== 'POST') { header('Allow: POST'); http_response_code(405); exit('{}'); }
if ((int)($_SERVER['CONTENT_LENGTH'] ?? 0) > 2048) { http_response_code(413); exit('{}'); }
try {
    $input = json_decode(file_get_contents('php://input', false, null, 0, 2049), true, 4, JSON_THROW_ON_ERROR);
    $status = activate_installation(release_db(), is_array($input) ? $input : [], $_SERVER['HTTP_X_IK_GRANT'] ?? '');
    echo json_encode($status, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
} catch (OverflowException $e) {
    header('Retry-After: 300'); http_response_code(429); echo '{}';
} catch (InvalidArgumentException | JsonException $e) {
    http_response_code(422); echo '{}';
} catch (DomainException $e) {
    http_response_code(409); echo '{}';
} catch (Throwable $e) {
    http_response_code(503); echo '{}';
}
