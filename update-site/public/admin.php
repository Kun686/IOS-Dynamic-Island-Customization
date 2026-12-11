<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
$password = getenv('IK_UPDATE_ADMIN_PASSWORD');
if ($password === false || $password === '') {
    http_response_code(503);
    exit('请先在服务器配置发布密码。');
}
if (($_SERVER['PHP_AUTH_USER'] ?? '') !== 'admin' || !hash_equals($password, $_SERVER['PHP_AUTH_PW'] ?? '')) {
    header('WWW-Authenticate: Basic realm="IslandKit releases"');
    http_response_code(401);
    exit('需要管理员登录。');
}
session_set_cookie_params(['httponly' => true, 'samesite' => 'Strict',
    'secure' => isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off']);
session_start();
$_SESSION['csrf'] ??= bin2hex(random_bytes(32));
$method = $_SERVER['REQUEST_METHOD'];
if ($method !== 'POST' && $method !== 'GET') {
    header('Allow: GET, POST');
    http_response_code(405);
    exit;
}
if ($method === 'POST' && (!is_string($_POST['csrf'] ?? null) || !hash_equals($_SESSION['csrf'], $_POST['csrf']))) {
    http_response_code(403);
    exit('页面验证已失效，请刷新后重试。');
}
try {
    $db = release_db();
    if ($method === 'POST') {
        publish($db, $_POST);
        header('Location: admin.php?published=1', true, 303);
        exit;
    }
    $current = current_release($db);
} catch (InvalidArgumentException | DomainException $e) {
    http_response_code($e instanceof DomainException ? 409 : 422);
    $error = $e->getMessage();
    $current = current_release($db);
} catch (Throwable $e) {
    http_response_code(503);
    exit('版本数据暂时不可用。请检查数据库目录的写入权限。');
}
$keepDraft = $method === 'POST' && http_response_code() !== 409;
$values = $keepDraft ? $_POST : ($current ?? []);
$field = static fn(string $key): string => h(is_scalar($values[$key] ?? null) ? (string)$values[$key] : '');
$required = $keepDraft ? ($values['mode'] ?? null) === 'required' : ($current['required'] ?? false);
page_start('发布管理', true);
?>
<h1>发布版本</h1>
<?php if ($current): ?><p class="meta">线上版本 <?=h($current['version'])?> (<?=$current['build']?>) · <?=$current['required'] ? '必须更新' : '可选更新'?></p><?php endif ?>
<?php if (isset($error)): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['published'])): ?><p role="status">已发布，客户端下次检查时生效。</p><?php endif ?>
<form method="post">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="revision" value="<?=$current['revision'] ?? 0?>">
<div class="pair"><label>版本号<input name="version" value="<?=$field('version')?>" placeholder="0.7.80" required></label>
<label>构建号<input type="number" name="build" min="1" max="2147483647" value="<?=$field('build')?>" placeholder="102" required></label></div>
<label>安装包下载地址<input type="url" name="downloadURL" placeholder="https://…" value="<?=$field('downloadURL')?>" required></label>
<label>更新说明<textarea name="notes" rows="4" maxlength="8000"><?=$field('notes')?></textarea></label>
<fieldset><legend>旧版本的使用方式</legend>
<label><input type="radio" name="mode" value="optional" <?=$required ? '' : 'checked'?>> 可选更新，允许跳过</label>
<label><input type="radio" name="mode" value="required" <?=$required ? 'checked' : ''?>> 必须更新，安装新版后才能使用</label></fieldset>
<button class="action">发布到更新站</button>
</form><p class="meta">App 接口 <a href="api.php">api.php</a></p></main></body></html>
