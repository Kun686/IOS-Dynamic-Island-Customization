<?php
declare(strict_types=1);

function uploaded_path(string $field, int $limit, array $extensions): ?string
{
    $file = $_FILES[$field] ?? null;
    if (!$file || $file['error'] === UPLOAD_ERR_NO_FILE) { return null; }
    if ($file['error'] !== UPLOAD_ERR_OK || !is_string($file['tmp_name']) || !is_uploaded_file($file['tmp_name'])) {
        throw new InvalidArgumentException('上传未完成。请检查文件大小和主机上传限制，然后重新选择文件。');
    }
    $size = filesize($file['tmp_name']);
    if ($size === false || $size < 1 || $size > $limit ||
        !in_array(strtolower(pathinfo($file['name'], PATHINFO_EXTENSION)), $extensions, true)) {
        throw new InvalidArgumentException('文件格式或大小超出表单标注的范围。');
    }
    return $file['tmp_name'];
}

// Read only scalar entries in the top-level bundle dictionary. No archive entry
// is extracted. All offsets refer to the size-limited Info.plist in memory.
function binary_bundle_fields(string $plist, array $keys): array
{
    $size = strlen($plist);
    $invalid = static fn() => new InvalidArgumentException('安装包中的二进制 Info.plist 无效。');
    $uint = static function (int $at, int $width) use ($plist, $size, $invalid): int {
        if ($width < 1 || $width > 8 || $at < 0 || $at + $width > $size) { throw $invalid(); }
        $value = 0;
        for ($i = 0; $i < $width; $i++) {
            // Object counts, offsets, references and lengths cannot exceed this plist.
            $value = $value * 256 + ord($plist[$at + $i]);
            if ($value > $size) { throw $invalid(); }
        }
        return $value;
    };
    $trailer = $size - 32;
    $offsetWidth = $uint($trailer + 6, 1);
    $refWidth = $uint($trailer + 7, 1);
    $count = $uint($trailer + 8, 8);
    $root = $uint($trailer + 16, 8);
    $table = $uint($trailer + 24, 8);
    if ($offsetWidth < 1 || $offsetWidth > 8 || $refWidth < 1 || $refWidth > 8 ||
        $count < 1 || $count * $offsetWidth + $table > $trailer) { throw $invalid(); }
    $object = static function (int $ref) use ($count, $uint, $table, $offsetWidth, $invalid): int {
        if ($ref >= $count) { throw $invalid(); }
        $offset = $uint($table + $ref * $offsetWidth, $offsetWidth);
        if ($offset < 8 || $offset >= $table) { throw $invalid(); }
        return $offset;
    };
    $extent = static function (int $at) use ($plist, $table, $uint, $invalid): array {
        $len = ord($plist[$at++]) & 15;
        if ($len === 15) {
            if ($at >= $table || ord($plist[$at]) >> 4 !== 1) { throw $invalid(); }
            $w = 1 << (ord($plist[$at++]) & 15);
            $len = $uint($at, $w);
            $at += $w;
        }
        return [$at, $len];
    };
    $string = static function (int $ref) use ($object, $extent, $plist, $table, $invalid): string {
        $at = $object($ref);
        $type = ord($plist[$at]) >> 4;
        if ($type !== 5 && $type !== 6) { return ''; }
        [$start, $n] = $extent($at);
        $length = $n * ($type === 6 ? 2 : 1);
        if ($start + $length > $table) { throw $invalid(); }
        $bytes = substr($plist, $start, $length);
        return $type === 5 ? $bytes : (iconv('UTF-16BE', 'UTF-8', $bytes) ?: '');
    };
    $at = $object($root);
    if (ord($plist[$at]) >> 4 !== 13) { throw $invalid(); }
    [$start, $pairs] = $extent($at);
    if ($start + $pairs * 2 * $refWidth > $table) { throw $invalid(); }
    $fields = [];
    for ($i = 0; $i < $pairs; $i++) {
        $key = $string($uint($start + $i * $refWidth, $refWidth));
        if (in_array($key, $keys, true)) {
            $fields[$key] = $string($uint($start + ($pairs + $i) * $refWidth, $refWidth));
        }
    }
    return $fields;
}

function package_metadata(string $path): array
{
    if (!class_exists('ZipArchive')) { throw new InvalidArgumentException('上传安装包需要在主机启用 PHP ZIP 扩展。'); }
    $archive = new ZipArchive();
    if ($archive->open($path, ZipArchive::RDONLY) !== true) { throw new InvalidArgumentException('无法读取安装包 ZIP。'); }
    try {
        $folder = 'Payload/TrollSpeed.app/';
        $entry = $archive->statName($folder . 'Info.plist');
        if (!$entry || $entry['size'] < 8 || $entry['size'] > 262144) {
            throw new InvalidArgumentException('请选择灵动岛美化的完整安装包。');
        }
        $plist = $archive->getFromIndex($entry['index'], 262144);
        if ($plist === false || strlen($plist) !== $entry['size']) { throw new InvalidArgumentException('无法读取安装包信息。'); }
        $keys = ['CFBundleIdentifier', 'CFBundleExecutable', 'CFBundleVersion', 'CFBundleShortVersionString'];
        if (str_starts_with($plist, 'bplist00')) {
            $fields = binary_bundle_fields($plist, $keys);
        } else {
            $fields = [];
            $doc = new DOMDocument();
            if (@$doc->loadXML($plist, LIBXML_NONET) && !$doc->doctype?->internalSubset) {
                $xpath = new DOMXPath($doc);
                foreach ($xpath->query('/plist/dict/key') as $key) {
                    $value = $key->nextElementSibling;
                    if (in_array($key->textContent, $keys, true) && $value?->tagName === 'string') {
                        $fields[$key->textContent] = $value->textContent;
                    }
                }
            }
        }
        $binary = $fields['CFBundleExecutable'] ?? '';
        if (($fields['CFBundleIdentifier'] ?? '') !== APP_ID || !preg_match('/^[a-zA-Z0-9_-]+$/D', $binary) ||
            ($archive->statName($folder . $binary)['size'] ?? 0) < 1) {
            throw new InvalidArgumentException('应用标识或主程序不匹配，请选择灵动岛美化安装包。');
        }
        return ['version' => $fields['CFBundleShortVersionString'] ?? '', 'build' => $fields['CFBundleVersion'] ?? ''];
    } finally {
        $archive->close();
    }
}

function portrait_png(string $bytes): string
{
    if (!function_exists('imagecreatetruecolor')) { throw new InvalidArgumentException('头像上传需要在主机启用 PHP GD 扩展。'); }
    $info = @getimagesizefromstring($bytes);
    if (!$info || !in_array($info[2], [IMAGETYPE_PNG, IMAGETYPE_JPEG, IMAGETYPE_WEBP, IMAGETYPE_AVIF], true)
        || min($info[0], $info[1]) < 1 || max($info[0], $info[1]) > 2048) {
        throw new InvalidArgumentException('请选择边长不超过 2048 像素的图片，推荐使用 PNG 或 JPEG。');
    }
    $source = @imagecreatefromstring($bytes);
    if (!$source || imagesx($source) !== $info[0] || imagesy($source) !== $info[1]) {
        throw new InvalidArgumentException('图片无法解码，请换用 PNG 或 JPEG。');
    }
    $side = min(256, $info[0], $info[1]);
    $crop = min($info[0], $info[1]);
    $canvas = imagecreatetruecolor($side, $side);
    imagealphablending($canvas, false);
    imagesavealpha($canvas, true);
    imagecopyresampled($canvas, $source, 0, 0, intdiv($info[0] - $crop, 2), intdiv($info[1] - $crop, 2),
                       $side, $side, $crop, $crop);
    ob_start();
    try {
        if (!imagepng($canvas)) { throw new RuntimeException('头像编码失败'); }
        return ob_get_contents();
    } finally {
        ob_end_clean();
    }
}

// The QQ channel endpoint can return AVIF even for a URL without an extension.
// Only contact that fixed origin on an authenticated save. Other URLs stay direct.
function is_channel_portrait(string $url): bool
{
    return $url !== DEFAULT_AVATAR_URL && str_starts_with($url, 'https://channel.qpic.cn/psc?') && valid_https_url($url);
}

function channel_portrait(string $url): ?string
{
    if (!is_channel_portrait($url) || !function_exists('curl_init') || !function_exists('imagecreatetruecolor')) {
        return null;
    }
    $bytes = '';
    $request = curl_init($url);
    if (!$request) { return null; }
    $configured = curl_setopt_array($request, [
        CURLOPT_FOLLOWLOCATION => false, CURLOPT_CONNECTTIMEOUT => 2, CURLOPT_TIMEOUT => 5,
        CURLOPT_HTTPHEADER => ['Accept: image/png, image/jpeg, image/webp;q=0.8'],
        CURLOPT_WRITEFUNCTION => static function ($request, string $chunk) use (&$bytes): int {
            if (strlen($bytes) + strlen($chunk) > 2 * 1024 * 1024) { return 0; }
            $bytes .= $chunk;
            return strlen($chunk);
        },
    ]);
    if (!$configured || !curl_exec($request) || curl_getinfo($request, CURLINFO_RESPONSE_CODE) !== 200) { return null; }
    try {
        return portrait_png($bytes);
    } catch (InvalidArgumentException | RuntimeException $e) {
        return null;
    }
}
