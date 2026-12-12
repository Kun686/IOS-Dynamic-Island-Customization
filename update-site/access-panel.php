<?php
declare(strict_types=1);
$cfg = access_config($db);
$fields = $csrf . '<input type="hidden" name="access_revision" value="' . (int)$cfg['revision'] . '">';
$issued = $_SESSION['issued_code'] ?? null;
unset($_SESSION['issued_code']);
?>
<div class="narrow stack">
<h1>使用授权</h1>
<?php if ($issued): ?>
<div class="panel online-link"><div>请立即复制，离开页面后不再显示<code><?=h($issued)?></code></div>
<button type="button" class="copy-url" hidden>复制授权码</button></div>
<?php endif ?>
<form method="post" enctype="multipart/form-data" class="panel stack">
<?=$fields?><input type="hidden" name="action" value="access_settings">
<label class="confirm-policy"><input type="checkbox" name="enabled" value="1" <?=$cfg['enabled'] ? 'checked' : ''?>>要求输入口令或授权码</label>
<small>只限制支持授权的新版 App。打开设置时联网检查，不中断正在运行的灵动岛。</small>
<details><summary>公众号与获取说明</summary><div class="stack">
<label>公众号名称<input name="account" maxlength="64" value="<?=h($cfg['account'])?>"></label>
<label>回复关键词<input name="keyword" maxlength="64" value="<?=h($cfg['keyword'])?>"></label>
<label>获取说明<textarea name="help" rows="3" maxlength="400"><?=h($cfg['help'])?></textarea></label>
<?php if ($cfg['qr']): ?><img src="avatar.php?qr=1&amp;file=<?=h($cfg['qr'])?>" width="128" height="128" alt="当前公众号二维码">
<label class="confirm-policy"><input type="checkbox" name="clear_qr" value="1">清除二维码</label><?php endif ?>
<label class="upload">公众号二维码<input type="file" name="qr_image" accept=".jpg,.jpeg,.png" aria-label="选择二维码">
<small>正方形 PNG 或 JPEG，最大 2 MiB。请在公众号后台自行设置关键词回复，此处不核验关注状态。</small></label>
</div></details>
<button class="action">保存授权设置</button>
</form>
<details class="panel"><summary>新增授权码或共享口令</summary>
<form method="post" class="stack">
<?=$fields?><input type="hidden" name="action" value="access_create">
<label>备注<input name="label" maxlength="48" placeholder="例如 12 月体验码" required></label>
<div class="pair"><label>最多绑定台数<input type="number" name="slots" min="1" max="10000" value="1" required></label>
<label>有效天数<input type="number" name="days" min="0" max="3650" value="30" required></label></div>
<label>自定义共享口令（选填）<input type="password" name="passphrase" autocomplete="new-password" placeholder="留空生成随机授权码"></label>
<small>按每台首次绑定计时，0 天表示永久。每次可生成一个随机码。共享口令同时只能有一个。</small>
<button class="action">创建</button></form></details>
<section class="panel stack"><h2>授权与绑定</h2>
<small>解绑可释放名额，过期绑定也占用名额。撤销会使该码和全部绑定在下次联网检查时失效。</small>
<?php
$bindings = $db->prepare('SELECT installation,model,issued,expires FROM grants WHERE code_id=? ORDER BY issued DESC');
foreach ($db->query('SELECT c.id,c.label,c.days,c.slots,c.secret IS NOT NULL AS shared,
                     (SELECT COUNT(*) FROM grants g WHERE g.code_id=c.id) AS used FROM access_codes c
                     WHERE revoked=0 ORDER BY id DESC', PDO::FETCH_ASSOC) as $item):
    $codeFields = $fields . '<input type="hidden" name="code_id" value="' . (int)$item['id'] . '">';
?>
<details><summary><?=h($item['label'])?> · <?=$item['used']?> / <?=$item['slots']?> 台</summary>
<small><?=$item['shared'] ? '共享口令' : '独立授权码'?> · <?=$item['days'] ? $item['days'] . ' 天' : '永久'?> · 北京时间</small>
<?php $bindings->execute([$item['id']]); foreach ($bindings as $row): ?>
<form method="post" class="online-link">
<?=$codeFields?><input type="hidden" name="action" value="access_unbind">
<input type="hidden" name="installation" value="<?=h($row['installation'])?>">
<input type="hidden" name="issued" value="<?=(int)$row['issued']?>">
<div><?=h($row['model'])?> · <?=strtoupper(substr($row['installation'],0,8))?>
<small><?=gmdate('Y-m-d H:i',$row['issued']+28800)?> 绑定
<?=$row['expires'] ? ' · ' . gmdate('Y-m-d H:i',$row['expires']+28800) . ' 到期' : ''?></small></div>
<button class="copy-url-static">解除绑定</button></form>
<?php endforeach ?>
<form method="post" class="online-link">
<?=$codeFields?><input type="hidden" name="action" value="access_revoke">
<label class="confirm-policy"><input type="checkbox" name="confirm" value="1" required>确认撤销及取消所有绑定</label>
<button class="action danger">撤销</button></form></details>
<?php endforeach ?></section></div>
