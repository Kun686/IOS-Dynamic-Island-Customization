<?php
declare(strict_types=1);
$items = player_plugins($db);
$items[] = [];
?>
<div class="narrow stack"><h1>播放器插件</h1>
<p>插件与 App 分开更新。更换 DEB 后，用户可在歌词设置和下载页获取最新版本。</p>
<?php foreach ($items as $item): ?>
<details class="panel"><summary><?=$item ? h($item['name'] . ' · ' . $item['version']) . '　更新包与说明' : '添加播放器'?></summary>
<form class="stack" method="post" enctype="multipart/form-data">
<?=$csrf?><input type="hidden" name="action" value="plugin">
<input type="hidden" name="revision" value="<?=$item['revision'] ?? -1?>">
<?php if ($item): ?>
<input type="hidden" name="plugin_id" value="<?=h($item['id'])?>">
<a href="plugin.php?id=<?=h($item['id'])?>">下载 <?=h($item['file'])?></a>
<?php else: ?>
<label>插件标识<input name="plugin_id" maxlength="32" placeholder="例如 qqmusic" pattern="[a-z][a-z0-9_\-]{1,31}" required>
<small>以小写字母开头，限小写字母、数字、下划线和短横线。发布后固定。</small></label>
<?php endif ?>
<label class="upload">插件更新包<input type="file" name="deb" accept=".deb" aria-label="选择 DEB" <?=$item ? '' : 'required'?>>
<small>最大 16 MiB。上传新包请填写更高版本号。只编辑文字时保留版本号，文件留空。</small></label>
<div class="pair"><label>播放器名称<input name="name" maxlength="40" value="<?=h($item['name'] ?? '')?>" required></label>
<label>版本号<input name="version" value="<?=h($item['version'] ?? '')?>" placeholder="例如 1.0.0" required></label></div>
<label>更新说明<textarea name="notes" maxlength="200" rows="3" required><?=h($item['notes'] ?? '')?></textarea></label>
<label>安装与使用方法<textarea name="help" maxlength="500" rows="4" required><?=h($item['help'] ?? '')?></textarea></label>
<button class="action">保存并发布</button></form></details>
<?php endforeach ?></div>
