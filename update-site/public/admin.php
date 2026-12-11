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
require dirname(__DIR__) . '/uploads.php';
try {
    $db = release_db();
    require_publisher($db, (bool)$secure);
    $method = $_SERVER['REQUEST_METHOD'];
    if ($method === 'GET' && ($_GET['tab'] ?? '') === 'stats') {
        require dirname(__DIR__) . '/activity-report.php';
        exit;
    }
    $profile = about_profile($db);
    $action = $_POST['action'] ?? 'publish';
    if ($method === 'POST') {
        switch ($action) {
            case 'avatar':
                $file = uploaded_path('portrait', 2 * 1024 * 1024, ['png', 'jpeg', 'jpg']);
                save_avatar($db, $_POST, $file ? uploaded_portrait($file) : null);
                $next = 'avatar=1#avatar';
                break;
            case 'password':
                change_password($db, $_POST);
                $next = 'password=1#account';
                break;
            case 'publish':
                $file = uploaded_path('package', 16 * 1024 * 1024, ['tipa', 'ipa']);
                $bytes = null;
                if ($file !== null) {
                    $metadata = package_metadata($file);
                    $_POST = array_replace($_POST, $metadata);
                    $bytes = file_get_contents($file);
                    if ($bytes === false) { throw new RuntimeException('无法读取上传文件'); }
                    $_POST['sha256'] = hash('sha256', $bytes);
                    $_POST['downloadURL'] = asset_url('package', $_POST['sha256']);
                } elseif (isset($_POST['expect_package'])) {
                    throw new InvalidArgumentException('请重新选择刚才的安装包再发布。');
                }
                publish($db, $_POST, $bytes);
                $next = 'published=1';
                break;
            default: throw new InvalidArgumentException('未知的管理操作。');
        }
        header('Location: admin.php?' . $next, true, 303);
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
$keepDraft = $method === 'POST' && $action === 'publish' && http_response_code() !== 409;
$needsFile = $keepDraft && (isset($_POST['expect_package']) || ($_FILES['package']['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_NO_FILE);
$values = $keepDraft ? $_POST : ($current ?? []);
$field = static fn(string $key): string => h(is_scalar($values[$key] ?? null) ? (string)$values[$key] : '');
$required = $keepDraft ? ($values['mode'] ?? null) === 'required' : ($current['required'] ?? false);
page_start('发布管理', true);
?>
<h1>发布版本</h1>
<nav aria-label="后台功能"><a href="?tab=stats">下载与使用</a><a href="#avatar">关于页头像</a><a href="#account">账号</a></nav>
<?php if ($current): ?><p class="meta">线上版本 <?=h($current['version'])?> (<?=$current['build']?>) · <?=$current['required'] ? '必须更新' : '可选更新'?></p><?php endif ?>
<?php if (isset($error) && $action === 'publish'): ?><p role="alert"><?=h($error)?><?=$needsFile ? ' 请重新选择安装包。' : ''?></p>
<?php elseif (isset($_GET['published'])): ?><p role="status">已发布，客户端下次检查时生效。</p><?php endif ?>
<form method="post" enctype="multipart/form-data">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="revision" value="<?=$current['revision'] ?? 0?>">
<?php if ($needsFile): ?><input type="hidden" name="expect_package" value="1"><?php endif ?>
<label>上传安装包<input type="file" name="package" accept=".tipa,.ipa" <?=$needsFile ? 'required' : ''?>></label>
<small>支持 TIPA、IPA，最大 16 MiB。选择文件后自动读取包内版本、构建号并计算 SHA-256。</small>
<details<?=$needsFile ? '' : ($keepDraft ? ' open' : '')?>><summary>使用已有文件或 HTTPS 下载地址</summary>
<div class="pair"><label>版本号<input name="version" value="<?=$field('version')?>" placeholder="0.7.83"></label>
<label>构建号<input type="number" name="build" min="1" max="2147483647" value="<?=$field('build')?>" placeholder="105"></label></div>
<label>安装包下载地址<input type="url" name="downloadURL" placeholder="https://…" value="<?=$field('downloadURL')?>"></label>
<label>安装包 SHA-256（选填）<input name="sha256" value="<?=$field('sha256')?>" pattern="[0-9a-fA-F]{64}" maxlength="64"></label>
</details>
<?php if ($confirmBuild ?? false): ?>
<label>再次输入要发布的构建号<input type="number" name="confirm_build" min="1" max="2147483647" required></label>
<?php endif ?>
<label>更新说明<textarea name="notes" rows="4" maxlength="8000"><?=$field('notes')?></textarea></label>
<label>适用设备<input name="device_support" maxlength="200" value="<?=isset($values['device_support']) ? $field('device_support') : h($current['device_support'] ?? DEFAULT_DEVICE_SUPPORT)?>" required></label>
<label>支持的系统<input name="system_support" maxlength="200" value="<?=isset($values['system_support']) ? $field('system_support') : h($current['system_support'] ?? DEFAULT_SYSTEM_SUPPORT)?>" required></label>
<fieldset><legend>旧版本的使用方式</legend>
<label><input type="radio" name="mode" value="optional" <?=$required ? '' : 'checked'?>> 可选更新，允许跳过</label>
<label><input type="radio" name="mode" value="required" <?=$required ? 'checked' : ''?>> 必须更新，安装新版后才能使用</label></fieldset>
<button class="action">发布到更新站</button>
</form>
<section id="avatar"><h2>关于页头像</h2>
<?php if (isset($error) && $action === 'avatar'): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['avatar'])): ?><p role="status">头像已保存，App 下次检查时生效。</p><?php endif ?>
<form method="post" enctype="multipart/form-data">
<input type="hidden" name="action" value="avatar">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="avatar_revision" value="<?=(int)$profile['avatar_revision']?>">
<label>上传头像<input type="file" name="portrait" accept="image/png,image/jpeg"></label>
<small>支持 PNG、JPEG，最大 2 MiB、边长 2048 像素，居中裁成正方形。</small>
<label>或使用 HTTPS 图片链接<input type="url" name="avatar_url" value="<?=h($profile['avatar_url'])?>" placeholder="留空使用默认头像"></label>
<p class="meta">优先采用新上传的图片。清空链接并保存可恢复默认头像。</p>
<button class="action">保存头像</button>
</form></section>
<section id="account"><h2>账号</h2>
<?php if (isset($error) && $action === 'password'): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['password'])): ?><p role="status">管理员密码已修改。</p><?php endif ?>
<?php if (getenv('IK_UPDATE_ADMIN_PASSWORD') === false || getenv('IK_UPDATE_ADMIN_PASSWORD') === ''): ?>
<details><summary>修改密码</summary><form method="post">
<input type="hidden" name="action" value="password"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<label>当前密码<input type="password" name="current_password" autocomplete="current-password" required></label>
<label>新密码（12–72 字节）<input type="password" name="new_password" autocomplete="new-password" required></label>
<label>再次输入新密码<input type="password" name="confirm_password" autocomplete="new-password" required></label>
<button class="action">保存新密码</button></form></details>
<?php else: ?><p>密码由主机环境设置。</p><?php endif ?>
<form method="post"><input type="hidden" name="action" value="logout"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<button>退出登录</button></form></section></main></body></html>
