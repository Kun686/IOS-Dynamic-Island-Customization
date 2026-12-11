<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
if (!empty($_SERVER['PATH_INFO'])) { http_response_code(404); exit; }
try {
    $row = current_release(release_db());
} catch (Throwable $e) {
    http_response_code(503);
    $error = true;
}
page_start('版本下载');
?>
<div class="identity"><img src="icon.png" width="76" height="76" alt="">
<div><h1>灵动岛美化</h1><p>在灵动岛上看歌词、通知和验证码。</p></div></div>
<?php if (isset($error)): ?><section><h2>暂时无法读取版本</h2><p><a href="./">重新加载</a></p></section>
<?php elseif (!$row): ?><section><h2>尚未发布版本</h2><p>有新版时可以在这里下载。</p></section>
<?php else: ?>
<div class="release-download">
<h2>版本 <?=h($row['version'])?></h2>
<p class="meta">构建 <?=$row['build']?> · <?=$row['required'] ? '旧版需更新后继续使用' : '可选更新'?></p>
<p>适用于已安装 TrollStore 的灵动岛 iPhone<br>iOS 16.0–16.6.1 或 17.0</p>
<a class="action" href="<?=h(download_href($row))?>">下载安装包 <span aria-hidden="true">↓</span></a>
<?php if (strtolower(parse_url($row['downloadURL'], PHP_URL_HOST)) !== 'sq.momowa.cn'): ?>
<small>文件来源 <?=h(parse_url($row['downloadURL'], PHP_URL_HOST))?></small><?php endif ?></div>
<?php if ($row['notes'] !== ''): ?><section><h2>本版更新</h2><p class="notes"><?=h($row['notes'])?></p></section><?php endif ?>
<section><h2>如何安装</h2><ol><li>在 iPhone 上下载安装包，然后打开「文件」中的下载目录。</li>
<li>选择安装包，点「分享」，用 TrollStore 打开并确认安装。</li></ol></section>
<?php if ($row['sha256'] !== ''): ?><details><summary>核对安装包 SHA-256</summary><code class="digest"><?=h($row['sha256'])?></code></details><?php endif ?>
<details><summary>下载与使用诊断</summary><p>本站统计下载开始次数。打开 App 时，使用诊断会发送随机安装标识、机型、iOS 和 App 版本，可在「关于」关闭。站主可查看最近 90 天的 IP、时间和设备记录。累计安装数按安装标识摘要去重。</p></details>
<?php endif ?>
</main></body></html>
