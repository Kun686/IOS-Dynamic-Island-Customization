<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/plugins.php';
site_headers();
$method = $_SERVER['REQUEST_METHOD'];
if (!in_array($method, ['GET', 'HEAD'], true)) { header('Allow: GET, HEAD'); http_response_code(405); exit; }
$id = $_GET['id'] ?? null;
$item = is_string($id) ? player_plugin($id) : null;
if (!$item || !empty($_SERVER['PATH_INFO'])) { http_response_code(404); exit('此插件暂未提供。'); }
if ($item['sha256'] !== hash_file('sha256', $item['path'])) { http_response_code(503); exit('插件校验失败，请联系站主。'); }
header('Content-Type: application/vnd.debian.binary-package');
header('Content-Disposition: attachment; filename="' . $item['file'] . '"');
header('Content-Length: ' . $item['size']);
if ($method === 'GET') { readfile($item['path']); }
