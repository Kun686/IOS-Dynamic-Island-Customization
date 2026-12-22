<?php
declare(strict_types=1);

// Public IDs are stable, filenames are versioned. Never accept a filename from a request.
const PLAYER_PLUGINS = [
    'qqmusic' => [
        'name' => 'QQ 音乐', 'version' => '0.6.7',
        'sha256' => '6585ea7121e9595477f587e302bf0dbca29eb58710af664d2c52c43e5a1ee5c0',
        'notes' => '支持歌词、逐字时间与播放进度联动。',
        'help' => '在「文件 → 下载」找到 DEB。在 TrollFools 选择 QQ 音乐，移除旧版联动插件后选择新包。重新打开 QQ 音乐，开启采集和外部联动，再打开完整歌词页。',
    ],
    'netease' => [
        'name' => '网易云音乐', 'version' => '0.1.1',
        'sha256' => 'b8c3dc75e363130163668785cc3d4700ba9935efb54f4885dcc853298fad936b',
        'notes' => '在灵动岛上同步网易云歌词，支持逐字填色。',
        'help' => '在「文件 → 下载」找到 DEB。在 TrollFools 中选网易云音乐，移除旧版联动插件后选择新包。重新打开网易云音乐，看到「歌词导出」浮钮后，确认采集和外部联动已开启。播放时打开歌词页，等待匹配。',
    ],
];

function plugin_filename(string $id, string $version): string
{
    $prefix = ['qqmusic'=>'QM-YcLDD', 'netease'=>'NE-YcLDD'];
    return ($prefix[$id] ?? $id) . '-' . $version . '.deb';
}

function player_plugins(PDO $db): array
{
    $result = [];
    foreach (PLAYER_PLUGINS as $id => $item) {
        $item['file'] = plugin_filename($id, $item['version']);
        $path = __DIR__ . '/plugins/' . $item['file'];
        if (is_file($path) && is_readable($path)) {
            $result[$id] = $item + ['id'=>$id,'path'=>$path,'size'=>filesize($path),'revision'=>0];
        }
    }
    foreach ($db->query('SELECT id,name,version,help,notes,digest AS sha256,length(content) AS size,revision FROM plugins ORDER BY id',
                        PDO::FETCH_ASSOC) as $row) {
        $row['file'] = plugin_filename($row['id'], $row['version']);
        $result[$row['id']] = $row;
    }
    return $result;
}

// Validate the bounded ar container. No member is unpacked or executed.
function deb_container(string $data): bool
{
    if (!str_starts_with($data, "!<arch>\n")) { return false; }
    $offset = 8;
    foreach (['debian-binary','control.tar','data.tar'] as $index => $base) {
        $header = substr($data, $offset, 60);
        if (strlen($header) !== 60 || substr($header, 58) !== "\x60\n") { return false; }
        $name = rtrim(substr($header, 0, 16), " /");
        $size = trim(substr($header, 48, 10));
        if (!ctype_digit($size) || (int)$size < 1) { return false; }
        $offset += 60;
        $size = (int)$size;
        if ($offset + $size > strlen($data)) { return false; }
        if (!$index) {
            if ($name !== $base || $size !== 4 || substr($data, $offset, 4) !== "2.0\n") { return false; }
        } elseif (!preg_match('/^' . preg_quote($base, '/') . '(?:\.(?:gz|xz|bz2|zst|lzma))?$/D', $name)) { return false; }
        $offset += $size + ($size % 2);
    }
    return $offset === strlen($data);
}

function save_plugin(PDO $db, array $form, ?string $file): void
{
    $read = static fn($key) => is_string($form[$key] ?? null) ? trim($form[$key]) : '';
    $id = $read('plugin_id');
    $name = $read('name');
    $version = $read('version');
    $notes = $read('notes');
    $help = $read('help');
    if (!preg_match('/^[a-z][a-z0-9_-]{1,31}$/D', $id) || !preg_match('/^\d{1,5}(?:\.\d{1,5}){0,3}$/D', $version)
        || !preg_match('/^.{1,40}$/uD', $name) || !preg_match('/^.{1,200}$/usD', $notes) || !preg_match('/^.{1,500}$/usD', $help)) {
        throw new InvalidArgumentException('请核对插件标识、名称、数字版本号、更新说明和使用方法。');
    }
    $bytes = $file ? file_get_contents($file) : null;
    if ($file && (!$bytes || !deb_container($bytes))) { throw new InvalidArgumentException('请上传结构完整的 DEB 安装包。'); }
    $db->exec('BEGIN IMMEDIATE');
    try {
        $list = player_plugins($db);
        $old = $list[$id] ?? null;
        if ((string)($old['revision'] ?? -1) !== $read('revision')) { throw new DomainException('标识已存在或插件已更新，请刷新页面。'); }
        if (!$old && count($list) >= 12) { throw new InvalidArgumentException('插件已达到 12 个。'); }
        if (!$file && (!$old || $old['version'] !== $version)) { throw new InvalidArgumentException('发布新版本需要选择对应 DEB。'); }
        if ($file && $old && version_compare($version, $old['version'], '<=')) {
            throw new InvalidArgumentException('更新包的版本号应高于现有版本。');
        }
        if (!$file && isset($old['path'])) { $bytes = file_get_contents($old['path']); }
        if ($bytes !== null) {
            $digest = hash('sha256', $bytes);
            if ($file && $old && $digest === $old['sha256']) { throw new InvalidArgumentException('这个文件和当前包相同。'); }
            if (!$file && $digest !== $old['sha256']) { throw new InvalidArgumentException('预置包校验失败。'); }
            $stmt = $db->prepare('INSERT OR REPLACE INTO plugins(id,name,version,notes,help,digest,published,revision,content) VALUES(?,?,?,?,?,?,?,?,?)');
            foreach ([$id,$name,$version,$notes,$help,$digest,time(),($old['revision'] ?? 0)+1] as $i=>$value) { $stmt->bindValue($i+1,$value); }
            $stmt->bindValue(9, $bytes, PDO::PARAM_LOB);
            $stmt->execute();
        } else {
            $db->prepare('UPDATE plugins SET name=?,notes=?,help=?,revision=revision+1 WHERE id=?')->execute([$name,$notes,$help,$id]);
        }
        $db->exec('COMMIT');
    } catch (Throwable $e) { $db->exec('ROLLBACK'); throw $e; }
}
