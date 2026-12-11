<?php
declare(strict_types=1);
require dirname(__DIR__) . '/releases.php';
site_headers();
try {
    $row = current_release(release_db());
} catch (Throwable $e) {
    http_response_code(503);
    $error = true;
}
page_start('版本下载');
?>
<?php if (isset($error)): ?><h1>暂时无法读取版本</h1><p>请稍后重试。</p>
<?php elseif (!$row): ?><h1>尚未发布版本</h1><p>发布后，这里会提供安装包和更新说明。</p>
<?php else: ?>
<p class="eyebrow">当前发布版本</p><h1><?=h($row['version'])?></h1>
<p class="meta">构建 <?=$row['build']?> <span>·</span> <?=$row['required'] ? '必须更新' : '可选更新'?></p>
<a class="action" href="<?=h($row['downloadURL'])?>">下载安装包 <span aria-hidden="true">↓</span></a>
<?php if ($row['sha256'] !== ''): ?><section><h2>安装包 SHA-256</h2><code class="digest"><?=h($row['sha256'])?></code></section><?php endif ?>
<?php if ($row['notes'] !== ''): ?><section><h2>本版更新</h2><p class="notes"><?=h($row['notes'])?></p></section><?php endif ?>
<?php endif ?>
</main></body></html>
