<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
require dirname(__DIR__) . '/plugins.php';
site_headers();
if (!empty($_SERVER['PATH_INFO'])) { http_response_code(404); exit; }
try {
    $db = release_db();
    $row = current_release($db);
    $plugins = player_plugins($db);
    $protected = $row && $row['build'] >= 109 && $db->query('SELECT enabled FROM access_config WHERE id=1')->fetchColumn();
    $bytes = $row ? package_size($db, $row) : null;
} catch (Throwable $e) {
    http_response_code(503);
    $error = true;
}
page_start('版本下载');
?>
<div class="identity"><img src="icon.png" width="68" height="68" alt="">
<div><h1>灵动岛美化</h1><p>在灵动岛上看歌词、通知和验证码。</p></div></div>
<?php if (isset($error)): ?><section><h2>暂时无法读取版本</h2><p><a href="./">重新加载</a></p></section>
<?php elseif (!$row): ?><section><h2>尚未发布版本</h2><p>有新版时可以在这里下载。</p></section>
<?php else: ?>
<div class="release-download"><div class="release-info">
<h2 aria-label="版本 <?=h($row['version'])?>"><?=h($row['version'])?></h2>
<?php if ($row['published_at'] || $bytes): ?><p class="release-meta">
<?php if ($row['published_at']): ?><time datetime="<?=gmdate('c', (int)$row['published_at'])?>"><?=gmdate('Y 年 n 月 j 日', (int)$row['published_at'] + 28800)?></time><?php endif ?>
<?php if ($row['published_at'] && $bytes): ?><span aria-hidden="true"> · </span><?php endif ?>
<?php if ($bytes): ?><span data-bytes="<?=$bytes?>"><?=$bytes >= 1000000 ? number_format($bytes / 1000000, 1) . ' MB' : max(1, (int)ceil($bytes / 1000)) . ' KB'?></span><?php endif ?></p><?php endif ?>
<?php if ($row['required']): ?><p class="important"><strong>重要更新</strong> · 旧版需更新后才能继续使用</p><?php endif ?>
<p class="device-support"><?=preg_replace('/iPhone [0-9]{1,2}(?: Pro Max| Pro| Plus| mini| Max)?|灵动岛|需安装 TrollStore/i',
    '<span class="keep">$0</span>', h($row['device_support']))?></p>
<details class="system-support"><summary>支持的系统</summary><p><?=h($row['system_support'])?></p></details>
<a class="action" href="<?=h(download_href($row))?>"><span aria-hidden="true">↓</span> 下载安装包</a>
<small class="install-hint">下载后用 TrollStore 安装。<span>已装旧版可直接覆盖，设置会保留。</span></small>
<?php if ($protected): ?><small>首次使用需输入发布者提供的口令或授权码。</small><?php endif ?>
<?php if (strtolower(parse_url($row['downloadURL'], PHP_URL_HOST)) !== 'sq.momowa.cn'): ?>
<small>文件来源 <?=h(parse_url($row['downloadURL'], PHP_URL_HOST))?></small><?php endif ?>
</div><figure class="scan"><img src="download-qr.png" alt="灵动岛美化官方下载页二维码" width="132" height="132">
<figcaption>用 iPhone 扫码打开本页</figcaption></figure></div>
<?php endif ?>
<?php if (!empty($plugins)): ?>
<section class="plugins" id="plugins"><h2>播放器联动插件</h2>
<?php foreach ($plugins as $item): ?>
<div class="plugin-row"><div><strong><?=h($item['name'])?></strong>
<small><?=h($item['version'])?> · <?=(int)ceil($item['size']/1024)?> KiB</small></div>
<a class="plugin-download" href="plugin.php?id=<?=h($item['id'])?>" aria-label="下载<?=h($item['name'])?>联动插件 DEB">↓ 下载 DEB</a></div>
<p class="plugin-notes"><?=h($item['notes'])?></p>
<details><summary>插件安装与更新</summary><p><?=h($item['help'])?></p></details>
<?php endforeach ?>
</section>
<?php endif ?>
<?php if (!empty($row)): ?>
<div class="guide">
<?php if ($row['notes'] !== ''): ?><section><h2>本版更新</h2><p class="notes"><?=h($row['notes'])?></p></section><?php endif ?>
<section><h2>如何安装</h2><ol class="install-steps" role="list">
<li><span>在 iPhone 上点<span class="keep">「下载安装包」。</span></span></li>
<li><span>打开<span class="keep">「文件」，</span>进入<span class="keep">「下载」。</span></span></li>
<li><span>点开安装包，选择<span class="keep">「分享」，</span>再选 <span class="keep">TrollStore →「安装」。</span></span></li></ol></section></div>
<section class="more-info"><h2>更多信息</h2>
<?php if ($row['sha256'] !== ''): ?><details><summary>检查文件完整性</summary><p>可以使用以下 SHA-256 核对下载的安装包。</p><code class="digest"><?=h($row['sha256'])?></code></details><?php endif ?>
<details><summary>隐私说明</summary><p>本站统计下载开始次数。从 0.7.84 起，首次打开和重新进入 App 时会自动发送随机安装标识、机型、iOS 和 App 版本。曾关闭使用诊断的用户升级后也会自动发送。站主可查看最近 90 天的 IP、时间和设备记录，用于排查问题。累计安装数按安装标识摘要去重。授权时记录安装标识与凭证的摘要、机型、绑定和到期时间，用于管理名额。管理员可解除绑定。</p></details></section>
<?php endif ?>
</main></body></html>
