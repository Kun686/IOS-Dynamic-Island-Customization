<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
$secure = in_array(strtolower((string)($_SERVER['HTTPS'] ?? '')), ['on', '1'], true);
$loopbackTest = PHP_SAPI === 'cli-server' && in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1', '::1'], true)
    && in_array($_SERVER['SERVER_NAME'] ?? '', ['localhost', '127.0.0.1', '::1', '[::1]'], true)
    && preg_match('/^(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?$/iD', $_SERVER['HTTP_HOST'] ?? '');
if (!$secure && !$loopbackTest) {
    http_response_code(403);
    exit('请通过 HTTPS 访问发布管理。');
}
require dirname(__DIR__) . '/admin-auth.php';
try {
    $db = release_db();
    require_publisher($db, (bool)$secure);
    $method = $_SERVER['REQUEST_METHOD'];
    $profile = about_profile($db);
    $editingAvatar = $method === 'POST' && ($_POST['action'] ?? '') === 'avatar';
    if ($method === 'POST') {
        if ($editingAvatar) { save_avatar($db, $_POST); }
        else { publish($db, $_POST); }
        header('Location: admin.php?' . ($editingAvatar ? 'avatar=1' : 'published=1'), true, 303);
        exit;
    }
    $current = current_release($db);
} catch (InvalidArgumentException | DomainException $e) {
    http_response_code($e instanceof DomainException ? 409 : 422);
    $error = $e->getMessage();
    $profile = about_profile($db);
    $confirmBuild = $e instanceof ConfirmBuild;
    $current = current_release($db);
} catch (Throwable $e) {
    http_response_code(503);
    exit('版本数据暂时不可用。请检查数据库目录的写入权限。');
}
$keepDraft = $method === 'POST' && !$editingAvatar && http_response_code() !== 409;
$values = $keepDraft ? $_POST : ($current ?? []);
$field = static fn(string $key): string => h(is_scalar($values[$key] ?? null) ? (string)$values[$key] : '');
$required = $keepDraft ? ($values['mode'] ?? null) === 'required' : ($current['required'] ?? false);
page_start('发布管理', true);
?>
<h1>发布版本</h1>
<?php if ($current): ?><p class="meta">线上版本 <?=h($current['version'])?> (<?=$current['build']?>) · <?=$current['required'] ? '必须更新' : '可选更新'?></p><?php endif ?>
<?php if (isset($error) && !$editingAvatar): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['published'])): ?><p role="status">已发布，客户端下次检查时生效。</p><?php endif ?>
<form method="post">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="revision" value="<?=$current['revision'] ?? 0?>">
<div class="pair"><label>版本号<input name="version" value="<?=$field('version')?>" placeholder="0.7.81" required></label>
<label>构建号<input type="number" name="build" min="1" max="2147483647" value="<?=$field('build')?>" placeholder="103" required></label></div>
<?php if ($confirmBuild ?? false): ?>
<label>再次输入要发布的构建号<input type="number" name="confirm_build" min="1" max="2147483647" required></label>
<?php endif ?>
<label>安装包下载地址<input type="url" name="downloadURL" placeholder="https://…" value="<?=$field('downloadURL')?>" required></label>
<label>安装包 SHA-256（选填）<input name="sha256" value="<?=$field('sha256')?>" pattern="[0-9a-fA-F]{64}" maxlength="64"></label>
<label>更新说明<textarea name="notes" rows="4" maxlength="8000"><?=$field('notes')?></textarea></label>
<fieldset><legend>旧版本的使用方式</legend>
<label><input type="radio" name="mode" value="optional" <?=$required ? '' : 'checked'?>> 可选更新，允许跳过</label>
<label><input type="radio" name="mode" value="required" <?=$required ? 'checked' : ''?>> 必须更新，安装新版后才能使用</label></fieldset>
<button class="action">发布到更新站</button>
</form>
<section><h2>关于页头像</h2>
<?php if (isset($error) && $editingAvatar): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['avatar'])): ?><p role="status">头像已保存，App 下次检查时生效。</p><?php endif ?>
<form method="post">
<input type="hidden" name="action" value="avatar">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="avatar_revision" value="<?=(int)$profile['avatar_revision']?>">
<label>HTTPS 图片链接<input type="url" name="avatar_url" value="<?=h($profile['avatar_url'] ?: DEFAULT_AVATAR_URL)?>"></label>
<p class="meta">留空并保存可恢复默认头像。</p>
<button class="action">保存头像</button>
</form></section>
<form method="post"><input type="hidden" name="action" value="logout"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<button>退出登录</button></form><p class="meta">App 接口 <a href="api.php">api.php</a></p></main></body></html>
