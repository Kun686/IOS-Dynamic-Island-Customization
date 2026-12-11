<?php
declare(strict_types=1);
require __DIR__ . '/activity.php';
$filter = is_string($_GET['q'] ?? null) ? substr(trim($_GET['q']), 0, 64) : '';
$before = filter_var($_GET['before'] ?? 0, FILTER_VALIDATE_INT) ?: 0;
[$summary, $versions, $rows, $daily, $ambiguous] = activity_report($db, $filter, $before);
$filterLink = static fn(string $q): string => h('?' . http_build_query(['tab'=>'stats','q'=>$q]) . '#recent');
$more = count($rows) > 50;
if ($more) { array_pop($rows); }
page_start('下载与使用', true);
?>
<h1>下载与使用</h1><nav><a href="admin.php">管理版本与头像</a></nav>
<dl class="metrics">
<?php foreach (['downloads'=>'累计下载开始','installs'=>'累计使用安装数','weekly'=>'近 7 天活跃安装','download_ips'=>'近 90 天下载来源 IP'] as $k=>$label): ?>
<div><dt><?=$label?></dt><dd><?=(int)$summary[$k]?></dd></div><?php endforeach ?></dl>
<p class="meta">重复下载会分别计数。使用安装按随机标识去重，卸载重装或清除数据后可能另计一次。活跃指启用使用诊断的安装打开 App。</p>
<section><h2>近 14 天每日打开数</h2>
<p class="meta">北京时间 <?=h(array_key_first($daily))?> 至 <?=h(array_key_last($daily))?>，共 <?=array_sum($daily)?> 次。</p>
<ol class="daily-opens" aria-label="每日打开次数">
<?php $peak = max(1, max($daily)); foreach ($daily as $day => $count):
    $height = $count ? max(1, (int)round(60 * $count / $peak)) : 0; ?>
<li aria-label="<?=h($day)?>，<?=$count?> 次"><span><?=$count?></span>
<svg width="14" height="60" viewBox="0 0 14 60" aria-hidden="true"><rect y="<?=60-$height?>" width="14" height="<?=$height?>" rx="2"/></svg>
<time datetime="<?=h($day)?>"><?=h(substr($day, 5))?></time></li><?php endforeach ?></ol></section>
<section><h2>使用版本分布</h2>
<?php $total = array_sum(array_column($versions, 'n')); if (!$total): ?><p>近 90 天暂无 App 打开记录。</p>
<?php else: ?><p class="meta">按每个安装最近一次打开时的版本统计，近 90 天共 <?=intval($total)?> 个。</p><ul>
<?php foreach ($versions as $v): ?><li><?=h($v['version'])?>（<?=intval($v['build'])?>） · <?=intval($v['n'])?> 个 · <?=round($v['n'] * 100 / $total, 1)?>%</li><?php endforeach ?></ul><?php endif ?></section>
<section id="recent"><h2>最近记录</h2>
<form method="get" action="admin.php#recent"><input type="hidden" name="tab" value="stats">
<label>诊断编号、IP 或机型<input type="search" name="q" maxlength="64" value="<?=h($filter)?>" placeholder="输入 8 位诊断编号或设备信息"></label>
<div><button class="action">筛选记录</button> <?php if ($filter !== ''): ?><a href="?tab=stats#recent">清除筛选</a><?php endif ?></div></form>
<?php if ($ambiguous): ?><p role="status">该短编号对应多个安装，请结合机型、版本和反馈时间核对。</p><?php endif ?>
<p class="meta">最多保留 90 天。时间为北京时间。浏览器仅能提供部分设备信息。</p>
<?php if (!$rows): ?><p>暂无符合条件的记录。</p><?php else: ?>
<div class="record-scroll" tabindex="0" role="region" aria-label="最近记录，可横向滚动"><table>
<thead><tr><?php foreach (['时间','事件','App 版本','机型','iOS','IP'] as $heading): ?><th scope="col"><?=$heading?></th><?php endforeach ?></tr></thead>
<tbody><?php foreach ($rows as $row): ?><tr>
<td><time datetime="<?=gmdate('c',$row['stamp'])?>"><?=gmdate('Y-m-d H:i:s',$row['stamp']+28800)?></time></td>
<td><?=$row['kind']==='open' ? '打开 App' : '开始下载'?><?php if ($row['code']): ?><small><a href="<?=$filterLink($row['code'])?>"><?=h($row['code'])?></a></small><?php endif ?></td>
<td><?=h($row['version'])?>（<?=(int)$row['build']?>）</td>
<td><?php if ($row['model']): ?><a href="<?=$filterLink($row['model'])?>"><?=h(DEVICE_NAMES[$row['model']] ?? $row['model'])?></a><?php if (isset(DEVICE_NAMES[$row['model']])): ?><small><?=h($row['model'])?></small><?php endif ?>
<?php else: ?>未知<?php endif ?></td><td><?=h($row['os'] ?? '未知')?></td>
<td><?php if ($row['address']): ?><a href="<?=$filterLink($row['address'])?>"><?=h($row['address'])?></a><?php else: ?>未知<?php endif ?></td></tr><?php endforeach ?>
</tbody></table></div><?php if ($more): ?><a href="?<?=h(http_build_query(['tab'=>'stats','q'=>$filter,'before'=>end($rows)['id']]))?>#recent">更早的记录</a><?php endif ?>
<?php endif ?></section></main></body></html>
