<?php
declare(strict_types=1);

// Public IDs are stable, filenames are versioned. Never accept a filename from a request.
const PLAYER_PLUGINS = [
    'qqmusic' => [
        'name' => 'QQ 音乐', 'version' => '0.6.7', 'file' => 'QMLyricProbe-0.6.7.deb',
        'sha256' => '6585ea7121e9595477f587e302bf0dbca29eb58710af664d2c52c43e5a1ee5c0',
        'help' => '在「文件」的「下载」中找到 DEB，注入 QQ 音乐后，在插件菜单开启采集和外部联动。播放歌曲并打开一次完整歌词页。',
    ],
];

function player_plugin(string $id): ?array
{
    $item = PLAYER_PLUGINS[$id] ?? null;
    if (!$item) { return null; }
    $path = __DIR__ . '/plugins/' . $item['file'];
    if (!is_file($path) || !is_readable($path)) { return null; }
    return $item + ['id' => $id, 'path' => $path, 'size' => filesize($path)];
}
