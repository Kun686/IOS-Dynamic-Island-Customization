<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers(true);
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
    $tab = $_GET['tab'] ?? 'publish';
    if ($method === 'GET' && $tab === 'stats') {
        require dirname(__DIR__) . '/activity-report.php';
        exit;
    }
    $action = $_POST['action'] ?? 'publish';
    if ($method === 'POST') {
        $tab = $action === 'password' ? 'account' : $action;
        switch ($action) {
            case 'avatar':
                // Avoid doing network or decoding work for an already stale form.
                // save_avatar also checks the revision under its write lock.
                if (filter_var($_POST['avatar_revision'] ?? null, FILTER_VALIDATE_INT) !== (int)about_profile($db)['avatar_revision']) {
                    throw new DomainException(AVATAR_CONFLICT);
                }
                $file = uploaded_path('portrait', 2 * 1024 * 1024, ['png', 'jpeg', 'jpg', 'webp', 'avif']);
                $result = 'saved';
                if ($file) {
                    $image = file_get_contents($file);
                    if ($image === false) { throw new InvalidArgumentException('读取头像失败，请重新上传。'); }
                    save_avatar($db, $_POST, portrait_png($image));
                } else {
                    $link = is_string($_POST['avatar_url'] ?? null) ? trim($_POST['avatar_url']) : '';
                    [$image, $result] = linked_portrait($link);
                    save_avatar($db, $_POST, $image, fromLink: true);
                }
                $_SESSION['avatar_result'] = [(int)$_POST['avatar_revision'] + 1, $result];
                $next = 'tab=avatar&avatar=1';
                break;
            case 'password':
                change_password($db, $_POST);
                $next = 'tab=account&password=1';
                break;
            case 'inspect_package':
            case 'publish':
                $file = uploaded_path('package', 16 * 1024 * 1024, ['tipa', 'ipa']);
                if ($action === 'inspect_package') {
                    $build = $file ? release_build(package_metadata($file)['build']) : false;
                    if (!$build) { throw new InvalidArgumentException('安装包缺少有效的构建号。'); }
                    header('Content-Type: application/json; charset=utf-8');
                    echo json_encode(['build' => $build]);
                    exit;
                }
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
    $profile = about_profile($db);
    $current = current_release($db);
} catch (InvalidArgumentException | DomainException $e) {
    http_response_code($e instanceof DomainException ? 409 : 422);
    $error = $e->getMessage();
    if ($e instanceof InvalidReleaseNotes) { unset($_POST['notes']); }
    $profile = about_profile($db);
    $confirmBuild = $e instanceof ConfirmBuild;
    $current = current_release($db);
} catch (Throwable $e) {
    http_response_code(503);
    exit('版本数据暂时不可用。请检查数据库目录的写入权限。');
}
$tab = in_array($tab, ['avatar', 'account'], true) ? $tab : 'publish';
console_start($tab);
if ($tab === 'publish'):
$keepDraft = $method === 'POST' && $action === 'publish' && http_response_code() !== 409;
$needsFile = $keepDraft && (isset($_POST['expect_package']) || ($_FILES['package']['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_NO_FILE);
$values = $keepDraft ? $_POST : ($current ?? []);
// Browsers submit CRLF even when the prefilled notes contain only LF.
$lineEndings = static fn(string $s): string => str_replace(["\r\n", "\r"], "\n", $s);
$onlineNotes = $current && is_string($values['notes'] ?? null)
    && $lineEndings($values['notes']) === $lineEndings($current['notes']);
$field = static fn(string $key): string => h(is_scalar($values[$key] ?? null) ? (string)$values[$key] : '');
$required = $keepDraft ? ($values['mode'] ?? null) === 'required' : ($current['required'] ?? false);
?>
<div class="page-heading"><h1>发布版本</h1>
<?php if ($current): ?><p class="online">线上版本 <strong><?=h($current['version'])?> (<?=$current['build']?>)</strong> · <?=$current['required'] ? '必须更新' : '可选更新'?></p><?php endif ?></div>
<?php if ($profile['avatar_url'] !== '' && !$profile['avatar_digest']): ?>
<p role="alert">头像链接还没有转存到本站，App 当前显示随包默认头像。请到<a href="?tab=avatar">关于页头像</a>重新保存头像链接或上传图片。</p>
<?php endif ?>
<?php if (isset($error)): ?><p role="alert"><?=h($error)?><?=$needsFile ? ' 请重新选择安装包。' : ''?></p>
<?php elseif (isset($_GET['published'])): ?><p role="status">已发布，客户端下次检查时生效。</p><?php endif ?>
<form method="post" enctype="multipart/form-data" class="publish-grid">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="revision" value="<?=$current['revision'] ?? 0?>">
<?php if ($needsFile): ?><input type="hidden" name="expect_package" value="1"><?php endif ?>
<div class="panel stack">
<label class="upload">安装包<input type="file" name="package" accept=".tipa,.ipa" aria-label="选择安装包" <?=$needsFile ? 'required' : ''?>>
<small>TIPA 或 IPA，最大 16 MiB。<?=$current ? '留空沿用当前安装包。' : ''?>选择必须更新时会先上传一次，读取包内构建号。</small></label>
<details<?=$keepDraft && !$needsFile ? ' open' : ''?>><summary>版本信息与外部下载地址</summary>
<div class="stack"><div class="pair"><label>版本号<input name="version" value="<?=$field('version')?>" placeholder="0.7.85"></label>
<label>构建号<input type="number" name="build" min="1" max="2147483647" value="<?=$field('build')?>" placeholder="107"></label></div>
<label>安装包下载地址<input type="url" name="downloadURL" placeholder="https://…" value="<?=$field('downloadURL')?>"></label>
<label>安装包 SHA-256（选填）<input name="sha256" value="<?=$field('sha256')?>" pattern="[0-9a-fA-F]{64}" maxlength="64">
<small>外链补填或更改校验值后，原下载链接会失效。只改说明时请保留原值。</small></label>
</div></details>
<?php if (($confirmBuild ?? false) || ($keepDraft && isset($values['confirm_build']))): ?>
<label>再次输入要发布的构建号<input type="number" name="confirm_build" min="1" max="2147483647" value="<?=$field('confirm_build')?>" required></label>
<?php endif ?>
<label>更新说明<textarea name="notes" rows="5" maxlength="8000" <?=$onlineNotes ? 'data-online' : ''?> placeholder="发布新构建时，请填写与上一版不同的更新说明"><?=$field('notes')?></textarea></label>
<details<?=$keepDraft ? ' open' : ''?>><summary>适用设备与系统</summary><div class="stack">
<label>适用设备<input name="device_support" maxlength="200" value="<?=isset($values['device_support']) ? $field('device_support') : h($current['device_support'] ?? DEFAULT_DEVICE_SUPPORT)?>" required></label>
<label>支持的系统<input name="system_support" maxlength="200" value="<?=isset($values['system_support']) ? $field('system_support') : h($current['system_support'] ?? DEFAULT_SYSTEM_SUPPORT)?>" required></label>
</div></details>
</div>
<div class="panel stack policy" data-required-build="<?=($current['required'] ?? false) ? $current['build'] : ''?>">
<input type="hidden" name="reviewed_build" disabled>
<fieldset><legend>更新方式</legend>
<label><input type="radio" name="mode" value="optional" <?=$required ? '' : 'checked'?>><span>可选更新<small>「跳过此版本」按构建号记录，只改说明不升构建号，已跳过的用户不会再收到提示。</small></span></label>
<label class="mandatory"><input type="radio" name="mode" value="required" <?=$required ? 'checked' : ''?>>
<span>必须更新<small>旧版用户更新后才能继续使用。</small>
<span id="impact" aria-live="polite">发布后，<strong>低于本次发布构建</strong>的用户打开 App 只能看到<span class="keep">更新页，</span>也无法重新启动<span class="keep">灵动岛。</span></span></span></label>
</fieldset>
<p class="inspection" role="status" hidden></p>
<label class="confirm-policy"><input type="checkbox" name="confirm_required" value="1" autocomplete="off" aria-describedby="impact">我已确认旧版用户需要更新</label>
<button class="action"><span>发布到更新站</span><span>发布并要求更新</span></button>
</div>
</form>
<?php elseif ($tab === 'avatar'):
    $url = $profile['avatar_url'];
    $digest = $profile['avatar_digest'];
    $source = $digest ? '本站存图' : '随包默认头像';
    [$savedRevision, $result] = $_SESSION['avatar_result'] ?? [null, null];
    unset($_SESSION['avatar_result']);
    if ($savedRevision !== (int)$profile['avatar_revision']) { $result = null; }
    $failure = match ($result) {
        'address' => '头像地址未通过校验。请使用解析到公网 IPv4 的 HTTPS 域名，端口为 443。',
        'dns' => '头像域名解析失败。请核对域名及主机的 IPv4 解析。',
        'unavailable' => '主机缺少 cURL 或域名解析功能，无法下载头像。',
        'denied' => '头像下载失败，图床拒绝访问（HTTP 403）。请检查防盗链设置。',
        'failed' => '头像下载失败。请检查网络并确认链接可直接访问，无需跳转。',
        'oversized' => '图片超过 2 MiB。请压缩后重试。',
        'content' => '返回的内容不是可用图片。请检查图片格式、尺寸或防盗链设置。',
        default => null,
    };
?>
<div class="narrow"><h1>关于页头像</h1>
<?php if (isset($error) && $action === 'avatar'): ?><p role="alert"><?=h($error)?></p>
<?php elseif ($failure !== null): ?>
<p role="alert">链接已保存，但<?=h($failure)?><?=$digest ? '已沿用上次保存的头像。' : '使用随包默认头像。'?>也可直接上传 PNG 或 JPEG。</p>
<?php elseif ($result === 'original'): ?><p role="status">未能转为 PNG，本站已保存原图。App 下次检查时加载，若无法显示请上传 PNG 或 JPEG。</p>
<?php elseif ($result === 'saved'): ?><p role="status">头像已保存，App 下次检查时生效。</p>
<?php elseif (!$digest && $url): ?><p role="alert">该链接尚无本站存图，当前使用随包默认头像。请重新保存链接或直接上传图片。</p><?php endif ?>
<form method="post" enctype="multipart/form-data" class="panel stack">
<div class="portrait">
<?php if ($digest): ?><img src="avatar.php?file=<?=h($digest)?>" alt="当前头像" width="56" height="56"><?php endif ?>
<div>当前头像 <strong><?=h($source)?></strong><small>保存后，App 下次检查更新时生效。</small></div></div>
<input type="hidden" name="action" value="avatar">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="avatar_revision" value="<?=(int)$profile['avatar_revision']?>">
<label class="upload">上传头像<input type="file" name="portrait" accept="image/png,image/jpeg,image/webp,image/avif" aria-label="选择头像">
<small>推荐 PNG 或 JPEG，最大 2 MiB、边长 2048 像素。上传后居中裁切，优先使用上传的图片。</small></label>
<label>或使用 HTTPS 图片链接<input type="url" name="avatar_url" value="<?=h($url)?>" placeholder="https://…">
<small>请填写可直接打开的公网 HTTPS 图片地址，最大 2 MiB。原图变化后请重新保存，清空链接并保存可恢复默认头像。</small></label>
<button class="action">保存头像</button>
</form></div>
<?php else: ?>
<div class="narrow"><h1>账号</h1>
<?php if (isset($error) && $action === 'password'): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['password'])): ?><p role="status">管理员密码已修改。</p><?php endif ?>
<?php if (getenv('IK_UPDATE_ADMIN_PASSWORD') === false || getenv('IK_UPDATE_ADMIN_PASSWORD') === ''): ?>
<form method="post" class="panel stack"><h2>修改密码</h2>
<input type="hidden" name="action" value="password"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<label>当前密码<input type="password" name="current_password" autocomplete="current-password" required></label>
<label>新密码（12–72 字节）<input type="password" name="new_password" autocomplete="new-password" required></label>
<label>再次输入新密码<input type="password" name="confirm_password" autocomplete="new-password" required></label>
<button class="action">保存新密码</button></form>
<?php else: ?><p>密码由主机环境设置。</p><?php endif ?>
<form method="post"><input type="hidden" name="action" value="logout"><input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<button class="signout">退出登录</button></form></div>
<?php endif ?>
</main></body></html>
