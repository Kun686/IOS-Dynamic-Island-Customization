<?php
declare(strict_types=1);
require __DIR__ . '/activity.php';
$filter = is_string($_GET['q'] ?? null) ? substr(trim($_GET['q']), 0, 64) : '';
$before = filter_var($_GET['before'] ?? 0, FILTER_VALIDATE_INT) ?: 0;
[$summary, $versions, $rows] = activity_report($db, $filter, $before);
$more = count($rows) > 50;
if ($more) { array_pop($rows); }
page_start('下载与使用', true);
?>
<h1>下载与使用</h1><nav><a href="admin.php">管理版本与头像</a></nav>
<dl class="metrics">
<?php foreach (['downloads'=>'累计下载开始','installs'=>'累计使用安装数','weekly'=>'近 7 天活跃安装','download_ips'=>'近 90 天下载来源 IP'] as $k=>$label): ?>
<div><dt><?=$label?></dt><dd><?=(int)$summary[$k]?></dd></div><?php endforeach ?></dl>
<p class="meta">下载按本站开始传输或交给外部下载站的次数累计。安装按 App 随机标识去重，同一 IP 可对应多人。活跃指启用使用诊断的安装打开 App。</p>
<section><h2>使用版本分布</h2>
<?php $total = array_sum(array_column($versions, 'n')); if (!$total): ?><p>近 90 天暂无 App 打开记录。</p>
<?php else: ?><p class="meta">按每个安装最近一次打开时的版本统计，近 90 天共 <?=intval($total)?> 个。</p><ul>
<?php foreach ($versions as $v): ?><li><?=h($v['version'])?>（<?=intval($v['build'])?>） · <?=intval($v['n'])?> 个 · <?=round($v['n'] * 100 / $total, 1)?>%</li><?php endforeach ?></ul><?php endif ?></section>
<section><h2>最近记录</h2>
<form method="get"><input type="hidden" name="tab" value="stats">
<label>按 IP 或机型精确筛选<input type="search" name="q" maxlength="64" value="<?=h($filter)?>" placeholder="例如 iPhone15,3"></label>
<button class="action">筛选记录</button></form>
<p class="meta">最多保留 90 天。时间为北京时间。浏览器仅能提供部分设备信息。</p>
<?php if (!$rows): ?><p>暂无符合条件的记录。</p><?php else: ?><ul class="records">
<?php foreach ($rows as $row): ?><li><strong><?=$row['kind']==='open' ? '打开 App' : '开始下载'?></strong>
 · <?=h($row['version'])?>（<?=intval($row['build'])?>）
<small><?=gmdate('Y-m-d H:i:s', $row['stamp']+28800)?> · IP <?=h($row['address'] ?? '未知')?></small>
<small><?=h($row['model'] ?? '机型未知')?> · <?=isset($row['os']) ? 'iOS ' . h($row['os']) : '系统未知'?></small></li><?php endforeach ?>
</ul><?php if ($more): ?><a href="?<?=h(http_build_query(['tab'=>'stats','q'=>$filter,'before'=>end($rows)['id']]))?>">更早的记录</a><?php endif ?>
<?php endif ?></section></main></body></html>
