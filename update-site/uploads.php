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
        // The old and new releases have the same application ID. Only accept
        // one top-level application and the executable belonging to that app.
        $name = null;
        $plists = $binaries = 0;
        for ($i = 0; $i < $archive->numFiles; $i++) {
            $path = $archive->getNameIndex($i);
            if (!is_string($path) || !preg_match('~\APayload/([^/]+)\.app/(.*)\z~s', $path, $part)) { continue; }
            if (!in_array($part[1], ['灵动岛', 'TrollSpeed'], true) || ($name !== null && $name !== $part[1])) {
                throw new InvalidArgumentException('请上传只含一个灵动岛应用的安装包。');
            }
            $name = $part[1];
            if ($part[2] === 'Info.plist') { $plists++; }
            if ($part[2] === $name) { $binaries++; }
        }
        if ($plists !== 1 || $binaries !== 1) {
            throw new InvalidArgumentException('安装包中的应用信息或主程序缺失或重复。');
        }
        $folder = 'Payload/' . $name . '.app/';
        $entry = $archive->statName($folder . 'Info.plist');
        if (!$entry || $entry['size'] < 8 || $entry['size'] > 262144) {
            throw new InvalidArgumentException('请选择灵动岛的完整安装包。');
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
        if (($fields['CFBundleIdentifier'] ?? '') !== APP_ID || $binary !== $name ||
            ($archive->statName($folder . $binary)['size'] ?? 0) < 1) {
            throw new InvalidArgumentException('应用标识或主程序不匹配，请选择灵动岛安装包。');
        }
        return ['version' => $fields['CFBundleShortVersionString'] ?? '', 'build' => $fields['CFBundleVersion'] ?? ''];
    } finally {
        $archive->close();
    }
}

function portrait_info(string $bytes): array
{
    $info = strlen($bytes) <= 2 * 1024 * 1024 ? @getimagesizefromstring($bytes) : false;
    if (!$info || !in_array($info[2], [IMAGETYPE_PNG, IMAGETYPE_JPEG, IMAGETYPE_WEBP, IMAGETYPE_AVIF], true)
        || min($info[0], $info[1]) < 1 || max($info[0], $info[1]) > 2048) {
        throw new InvalidArgumentException('请选择边长不超过 2048 像素的图片，推荐使用 PNG 或 JPEG。');
    }
    return $info;
}

function portrait_png(string $bytes): string
{
    if (!function_exists('imagecreatetruecolor')) { throw new InvalidArgumentException('头像上传需要在主机启用 PHP GD 扩展。'); }
    $info = portrait_info($bytes);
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

function imported_portrait(string $bytes): string
{
    // A picture host may send AVIF/WebP even when this GD build lacks its decoder.
    // Never pass an error document or an unchecked MIME type through to the app.
    portrait_info($bytes);
    try { return portrait_png($bytes); }
    catch (InvalidArgumentException | RuntimeException $e) { return $bytes; }
}

function public_portrait_ip(string $ip): bool
{
    $flags = FILTER_FLAG_IPV4 | FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE;
    if (defined('FILTER_FLAG_GLOBAL_RANGE')) { $flags |= FILTER_FLAG_GLOBAL_RANGE; }
    return filter_var($ip, FILTER_VALIDATE_IP, $flags) !== false &&
        !preg_match('/^(?:0\.|100\.(?:6[4-9]|[78]\d|9\d|1[01]\d|12[0-7])\.|192\.0\.|192\.88\.99\.|198\.(?:1[89]|51)\.|203\.0\.113\.|2(?:2[4-9]|[34]\d|5[0-5])\.)/', $ip);
}

function fetch_portrait(string $url): ?string
{
    if (!valid_https_url($url) || !function_exists('curl_init') || (parse_url($url, PHP_URL_PORT) ?? 443) !== 443) { return null; }
    // Resolve once and pin the validated public IPv4 address for this single TLS request.
    $host = parse_url($url, PHP_URL_HOST);
    if (!filter_var($host, FILTER_VALIDATE_DOMAIN, FILTER_FLAG_HOSTNAME) ||
        !preg_match('/\.[a-z]{2,63}$/iD', $host) || !function_exists('gethostbynamel')) { return null; }
    $addresses = @gethostbynamel($host);
    if (!$addresses) { return null; }
    foreach ($addresses as $ip) { if (!public_portrait_ip($ip)) { return null; } }
    $bytes = '';
    $request = curl_init($url);
    if (!$request) { return null; }
    $configured = curl_setopt_array($request, [
        CURLOPT_PROXY => '', CURLOPT_RESOLVE => [$host . ':443:' . $addresses[0]],
        CURLOPT_IPRESOLVE => CURL_IPRESOLVE_V4, CURLOPT_MAXFILESIZE => 2 * 1024 * 1024,
        CURLOPT_FOLLOWLOCATION => false, CURLOPT_CONNECTTIMEOUT => 2, CURLOPT_TIMEOUT => 5,
        CURLOPT_HTTPHEADER => ['Accept: image/png, image/jpeg, image/webp;q=0.8'],
        CURLOPT_WRITEFUNCTION => static function ($request, string $chunk) use (&$bytes): int {
            if (strlen($bytes) + strlen($chunk) > 2 * 1024 * 1024) { return 0; }
            $bytes .= $chunk;
            return strlen($chunk);
        },
    ]);
    if (!$configured || !curl_exec($request) || curl_getinfo($request, CURLINFO_RESPONSE_CODE) !== 200) { return null; }
    try { return imported_portrait($bytes); }
    catch (InvalidArgumentException $e) { return null; }
}
