<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers(true);
$secure = in_array(strtolower((string)($_SERVER['HTTPS'] ?? '')), ['on', '1'], true);
if (!secure_request()) {
    http_response_code(403);
    exit('请通过 HTTPS 访问发布管理。');
}
require dirname(__DIR__) . '/admin-auth.php';
require dirname(__DIR__) . '/uploads.php';
require dirname(__DIR__) . '/access.php';
require dirname(__DIR__) . '/plugins.php';
$manage = ($_GET['view'] ?? '') === 'manage';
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
            case 'access_settings':
            case 'access_create':
            case 'access_revoke':
            case 'access_unbind':
                $tab = 'access';
                $_SESSION['issued_code'] = access_admin($db, $action, $_POST);
                $next = 'tab=access&saved=1';
                break;
            case 'plugin':
                $tab = 'plugins';
                save_plugin($db, $_POST, uploaded_path('deb', 16 * 1024 * 1024, ['deb']));
                $next = 'tab=plugins&saved=1';
                break;
            case 'withdraw':
                $manage = true;
                withdraw_release($db, $_POST);
                $next = 'view=manage&withdrawn=1';
                break;
            case 'history':
                $manage = true;
                $profile = about_profile($db);
                save_about($db, array_replace(about_content($profile), [
                    'about_revision'=>$_POST['about_revision'] ?? null, 'history'=>$_POST['history'] ?? []
                ]));
                $next = 'view=manage&saved=1';
                break;
            case 'about':
                $tab = 'avatar';
                save_about($db, $_POST);
                $next = 'tab=avatar&saved=1#content';
                break;
            case 'avatar':
                $file = uploaded_path('portrait', 2 * 1024 * 1024, ['png', 'jpeg', 'jpg', 'webp', 'avif']);
                if ($file) {
                    $image = file_get_contents($file);
                    if ($image === false) { throw new InvalidArgumentException('读取头像失败，请重新上传。'); }
                    save_avatar($db, $_POST, portrait_png($image));
                } else {
                    $link = is_string($_POST['avatar_url'] ?? null) ? trim($_POST['avatar_url']) : '';
                    $currentDigest = about_profile($db)['avatar_digest'];
                    $isLocal = $currentDigest && $link === asset_url('avatar', $currentDigest);
                    $image = ($isLocal || $link === '') ? null : fetch_portrait($link);
                    save_avatar($db, $_POST, $image, fromLink: true);
                }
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
                    $metadata = $file ? package_metadata($file) : null;
                    $build = $metadata ? release_build($metadata['build']) : false;
                    if (!$build) { throw new InvalidArgumentException('安装包缺少有效的构建号。'); }
                    $sha = hash_file('sha256', $file);
                    header('Content-Type: application/json; charset=utf-8');
                    echo json_encode(['version'=>$metadata['version'], 'build'=>$build, 'bytes'=>filesize($file),
                        'sha256'=>$sha, 'downloadURL'=>asset_url('package', $sha)], JSON_THROW_ON_ERROR);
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
                $next = ($manage ? 'view=manage&' : '') . 'published=1';
                break;
            default: throw new InvalidArgumentException('未知的管理操作。');
        }
        header('Location: admin.php?' . $next, true, 303);
        exit;
    }
    if ($tab === 'avatar') { $profile = about_profile($db); }
    $current = current_release($db);
} catch (InvalidArgumentException | DomainException $e) {
    http_response_code($e instanceof DomainException ? 409 : 422);
    $error = $e->getMessage();
    if (($action ?? '') === 'inspect_package') {
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode(['error'=>$error], JSON_UNESCAPED_UNICODE);
        exit;
    }
    $profile = about_profile($db);
    $confirmBuild = $e instanceof ConfirmBuild;
    if ($e instanceof FreshNotesRequired) { $_POST['notes'] = ''; }
    $current = current_release($db);
} catch (Throwable $e) {
    http_response_code(503);
    exit('版本数据暂时不可用。请检查数据库目录的写入权限。');
}
$tab = in_array($tab, ['avatar', 'account', 'access', 'plugins'], true) ? $tab : 'publish';
console_start($tab);
$csrf = '<input type="hidden" name="csrf" value="' . h($_SESSION['csrf']) . '">';
if ($tab === 'publish'):
$keepDraft = $method === 'POST' && $action === 'publish' && http_response_code() !== 409;
$needsFile = $keepDraft && (isset($_POST['expect_package']) || ($_FILES['package']['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_NO_FILE);
$suggestion = [];
if ($current) {
    $parts = explode('.', $current['version']);
    $last = array_key_last($parts);
    if ((int)$parts[$last] < 99999) { $parts[$last] = (int)$parts[$last] + 1; $suggestion['version'] = implode('.', $parts); }
    if ($current['build'] < 2147483647) { $suggestion['build'] = $current['build'] + 1; }
}
$values = $keepDraft ? $_POST : ($manage ? ($current ?? []) : $suggestion);
$field = static fn(string $key): string => h(is_scalar($values[$key] ?? null) ? (string)$values[$key] : '');
$required = $keepDraft ? ($values['mode'] ?? null) === 'required' : ($manage && ($current['required'] ?? false));
?>
<div class="page-heading"><h1>发布版本</h1>
<?php if ($current): ?><p class="online">线上版本 <strong><?=h($current['version'])?> (<?=$current['build']?>)</strong> · <?=$current['required'] ? '必须更新' : '可选更新'?></p><?php endif ?></div>
<div class="subnav">
<a href="admin.php" <?=$manage ? '' : 'aria-current="page"'?>>发布新版</a>
<a href="?view=manage" <?=$manage ? 'aria-current="page"' : ''?>>编辑与撤回</a>
</div>
<?php if (isset($error)): ?><p role="alert"><?=h($error)?><?=$needsFile ? ' 请重新选择安装包。' : ''?></p>
<?php elseif (isset($_GET['published'])): ?><p role="status">已发布，客户端下次检查时生效。</p>
<?php elseif (isset($_GET['withdrawn'])): ?><p role="status">已撤回。已安装新版的用户不会自动降级。</p>
<?php elseif (isset($_GET['saved'])): ?><p role="status">历史说明已保存。</p><?php endif ?>
<?php if ($current): ?>
<details class="links"<?=isset($_GET['published']) ? ' open' : ''?>><summary>分享与下载地址</summary>
<div class="online-link"><div><strong>固定下载页 · 推荐对外分享</strong><code><?=SITE_ORIGIN?>/</code></div>
<button class="copy-url" type="button" hidden>复制固定链接</button></div>
<div class="online-link"><div><strong>当前安装包地址</strong><code><?=h(SITE_ORIGIN . '/' . download_href($current))?></code></div>
<button class="copy-url" type="button" hidden>复制下载链接</button></div></details>
<?php endif ?>
<?php if ($manage && !$current): ?><p>暂无在线版本。</p><?php else: ?>
<form method="post" enctype="multipart/form-data" class="publish-grid" data-online-build="<?=$current['build'] ?? ''?>">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="revision" value="<?=publication_revision($db, $current)?>">
<?php if ($needsFile): ?><input type="hidden" name="expect_package" value="1"><?php endif ?>
<div class="panel stack">
<?php if ($manage): ?><h2>编辑线上版本</h2><details><summary>替换安装包</summary><?php endif ?>
<label class="upload">安装包<input type="file" name="package" accept=".tipa,.ipa" aria-label="选择安装包" <?=$needsFile ? 'required' : ''?>>
<small>TIPA 或 IPA，最大 16 MiB。选取后先上传预览，自动读取版本并生成下载地址。<?=$manage ? '留空沿用当前安装包。' : ''?></small></label>
<?php if ($manage): ?></details><?php endif ?>
<p class="inspection" role="status" hidden></p>
<details<?=$keepDraft && !$needsFile ? ' open' : ''?>><summary>版本信息与外部下载地址</summary>
<div class="stack"><small>上传后自动填写包内信息。外链发布预填下一版本和构建号，请与实际安装包核对。</small><div class="pair"><label>版本号<input name="version" value="<?=$field('version')?>" placeholder="0.7.90"></label>
<label>构建号<input type="number" name="build" min="1" max="2147483647" value="<?=$field('build')?>" placeholder="112"></label></div>
<label>安装包下载地址<input type="url" name="downloadURL" placeholder="https://…" value="<?=$field('downloadURL')?>"></label>
<label>安装包 SHA-256（选填）<input name="sha256" value="<?=$field('sha256')?>" pattern="[0-9a-fA-F]{64}" maxlength="64"></label>
</div></details>
<?php if (($confirmBuild ?? false) || ($keepDraft && isset($values['confirm_build']))): ?>
<label>再次输入要发布的构建号<input type="number" name="confirm_build" min="1" max="2147483647" value="<?=$field('confirm_build')?>" required></label>
<?php endif ?>
<label>更新说明<textarea name="notes" rows="5" maxlength="8000" placeholder="请填写本次更新内容，发布新构建时不能沿用上版说明。"><?=$field('notes')?></textarea></label>
<small>构建号用来判断版本新旧。「跳过此版本」按构建号记录，只改说明不会再次提醒已跳过的用户。</small>
<details<?=$keepDraft ? ' open' : ''?>><summary>适用设备与系统</summary><div class="stack">
<label>适用设备<input name="device_support" maxlength="200" value="<?=isset($values['device_support']) ? $field('device_support') : h($current['device_support'] ?? DEFAULT_DEVICE_SUPPORT)?>" required></label>
<label>支持的系统<input name="system_support" maxlength="200" value="<?=isset($values['system_support']) ? $field('system_support') : h($current['system_support'] ?? DEFAULT_SYSTEM_SUPPORT)?>" required></label>
</div></details>
</div>
<div class="panel stack policy" data-required-build="<?=($current['required'] ?? false) ? $current['build'] : ''?>">
<input type="hidden" name="reviewed_build" disabled>
<input type="hidden" name="reviewed_sha" disabled>
<fieldset><legend>更新方式</legend>
<label><input type="radio" name="mode" value="optional" <?=$required ? '' : 'checked'?>><span>可选更新<small>用户可稍后更新或跳过此版。</small></span></label>
<label class="mandatory"><input type="radio" name="mode" value="required" <?=$required ? 'checked' : ''?>>
<span>必须更新<small>旧版用户更新后才能继续使用。</small>
<span id="impact" aria-live="polite">发布后，<strong>低于本次发布构建</strong>的<span class="keep">用户</span>打开 App 只能看到<span class="keep">更新页，</span>也无法重新启动<span class="keep">灵动岛。</span></span></span></label>
</fieldset>
<label class="confirm-policy"><input type="checkbox" name="confirm_required" value="1" autocomplete="off" aria-describedby="impact">我已确认旧版用户需要更新</label>
<button class="action"><span><?=$manage ? '保存修改' : '发布到更新站'?></span><span>发布并要求更新</span></button>
</div>
</form>
<?php endif ?>
<?php if ($manage):
    $profile = about_profile($db);
    $next = previous_release($db);
?>
<div class="stack archive">
<?php if ($current): ?>
<details class="panel"><summary>撤回 <?=h($current['version'])?></summary>
<form method="post" class="stack">
<?=$csrf?><input type="hidden" name="action" value="withdraw">
<input type="hidden" name="revision" value="<?=$current['revision']?>">
<p role="alert"><?=$next ? '将恢复 ' . h($next['version']) . '（构建 ' . $next['build'] . '）及其' . ($next['required'] ? '必须更新' : '可选更新') . '策略。' : '没有可恢复的安装包，撤回将关闭当前下载。'?>不会自动降级已安装的 App。</p>
<label class="confirm-policy"><input type="checkbox" name="confirm_withdraw" value="1" required>确认撤回当前版本</label>
<button class="action danger">撤回当前版本</button></form></details>
<?php endif ?>
<section class="panel stack"><h2>历史版本说明</h2>
<small>最近五版可单独编辑。升级网站之前仅保存说明的版本无法恢复安装包。</small>
<?php foreach (about_content($profile)['history'] as $entry): ?>
<details><summary><?=h($entry['version'])?>（<?=$entry['build']?>）</summary>
<form method="post" class="stack"><?=$csrf?><input type="hidden" name="action" value="history">
<input type="hidden" name="about_revision" value="<?=(int)$profile['about_revision']?>">
<label>历史说明<textarea rows="4" name="history[<?=$entry['build']?>]" required><?=h($entry['notes'])?></textarea></label>
<button class="action">保存历史说明</button></form></details>
<?php endforeach ?></section></div>
<?php endif ?>
<?php elseif ($tab === 'plugins' || $tab === 'access'):
    if (isset($error)) { echo '<p role="alert">' . h($error) . '</p>'; }
    elseif (isset($_GET['saved'])) { echo '<p role="status">已保存。</p>'; }
    require dirname(__DIR__) . ($tab === 'plugins' ? '/plugin-panel.php' : '/access-panel.php');
elseif ($tab === 'avatar'):
    $url = $profile['avatar_url'];
    $digest = $profile['avatar_digest'];
    $source = !$digest ? '随包默认头像' : ($url === asset_url('avatar', $digest) ? '本站上传' : '链接图片已转存到本站');
    $about = about_content($profile);
?>
<div class="narrow"><h1>关于页</h1>
<?php if (isset($error) && $action === 'avatar'): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['avatar'])): ?><p role="status">头像已保存，重新进入 App 关于页即可刷新。</p><?php endif ?>
<?php if (!$digest && $url): ?>
<p role="alert">旧链接尚未转存，App 暂用默认头像。请重新保存链接或上传图片。</p>
<?php endif ?>
<form method="post" enctype="multipart/form-data" class="panel stack">
<div class="portrait">
<img src="<?=$digest ? 'avatar.php?file=' . h($digest) : 'about-default.png'?>" alt="当前头像" width="56" height="56">
<div>当前头像 <strong><?=h($source)?></strong><small>保存后，重新进入 App 关于页即可刷新。</small></div></div>
<input type="hidden" name="action" value="avatar">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="avatar_revision" value="<?=(int)$profile['avatar_revision']?>">
<label class="upload">上传头像<input type="file" name="portrait" accept="image/png,image/jpeg,image/webp,image/avif" aria-label="选择头像">
<small>推荐 PNG 或 JPEG，最大 2 MiB、边长 2048 像素。上传后居中裁切，优先使用上传的图片。</small></label>
<label>或使用 HTTPS 图片链接<input type="url" name="avatar_url" value="<?=h(isset($error, $link) ? $link : $url)?>" placeholder="https://…">
<small>仅限可直达的公网 HTTPS 图片。相同链接换图后再次保存即可刷新。转存失败保留当前头像。清空链接并保存可恢复默认头像。</small></label>
<button class="action">保存头像</button>
</form>
<form method="post" class="panel stack" id="content">
<h2>关于页内容</h2>
<?php if (isset($error) && $action === 'about'): ?><p role="alert"><?=h($error)?></p>
<?php elseif (isset($_GET['saved'])): ?><p role="status">已保存，App 下次检查更新时生效。</p><?php endif ?>
<input type="hidden" name="action" value="about">
<input type="hidden" name="csrf" value="<?=h($_SESSION['csrf'])?>">
<input type="hidden" name="about_revision" value="<?=(int)$profile['about_revision']?>">
<div class="pair"><label>作者<input name="author" maxlength="40" value="<?=h($about['author'])?>"></label>
<label>微信<input name="wechat" maxlength="80" value="<?=h($about['wechat'])?>"></label></div>
<label>简介<textarea name="intro" maxlength="200" rows="2"><?=h($about['intro'])?></textarea></label>
<label>公告<textarea name="announcement" maxlength="500" rows="4"><?=h($about['announcement'])?></textarea></label>
<small>仅显示纯文字，留空隐藏。当前版本的更新说明请在发布页编辑，换版后会自动保留最近五版。</small>
<button class="action">保存关于页内容</button>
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
