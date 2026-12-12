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
    if (!function_exists('imagecreatetruecolor') || !function_exists('imagecreatefromstring') || !function_exists('imagepng')) {
        throw new InvalidArgumentException('头像上传需要在主机启用 PHP GD 扩展。');
    }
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

// A hotlink denial may be an HTML page with HTTP 200. Never serve it as an avatar.
// Header inspection is independent of the codecs compiled into GD.
function portrait_mime(string $bytes): ?string
{
    $info = @getimagesizefromstring($bytes);
    if (!$info || !in_array($info[2], [IMAGETYPE_PNG, IMAGETYPE_JPEG, IMAGETYPE_WEBP, IMAGETYPE_AVIF, IMAGETYPE_GIF], true)) {
        return null;
    }
    // PHP 8.1 may identify AVIF without reporting its dimensions.
    if ($info[2] === IMAGETYPE_AVIF && !$info[0] && !$info[1]) { return 'image/avif'; }
    if (min($info[0], $info[1]) < 1 || max($info[0], $info[1]) > 8192 || $info[0] * $info[1] > 16000000) {
        return null;
    }
    return $info['mime'];
}

// Only a short reason code crosses the redirect. Never display cURL output or a signed URL.
function linked_portrait(string $url): array
{
    if ($url === '' || str_starts_with($url, asset_url('avatar', ''))) { return [null, 'saved']; }
    if (!valid_https_url($url)) { return [null, 'address']; }
    $host = strtolower(parse_url($url, PHP_URL_HOST));
    if ((parse_url($url, PHP_URL_PORT) ?? 443) !== 443 || !filter_var($host, FILTER_VALIDATE_DOMAIN, FILTER_FLAG_HOSTNAME)
        || !preg_match('/\.[a-z][a-z0-9-]*$/iD', $host)) { return [null, 'address']; }
    if (!function_exists('curl_init') || !function_exists('gethostbynamel')) { return [null, 'unavailable']; }
    // Pin a public address for this transfer. Do not follow redirects or consult a proxy.
    $ip = @gethostbynamel($host)[0] ?? null;
    if ($ip === null) { return [null, 'dns']; }
    $flags = defined('FILTER_FLAG_GLOBAL_RANGE') ? FILTER_FLAG_GLOBAL_RANGE : (FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE);
    if (!filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4 | $flags) || (int)$ip >= 224) { return [null, 'address']; }
    if (!defined('FILTER_FLAG_GLOBAL_RANGE')) {
        // PHP 8.1's private/reserved flags omit shared, test and documentation ranges.
        [$a, $b] = array_map('intval', explode('.', $ip));
        if (($a === 100 && $b >= 64 && $b <= 127) || ($a === 198 && ($b === 18 || $b === 19)) ||
            preg_match('/^(?:192\.0\.[02]|192\.88\.99|198\.51\.100|203\.0\.113)\./', $ip)) { return [null, 'address']; }
    }
    $bytes = '';
    $tooLarge = false;
    $request = curl_init($url);
    if (!$request) { return [null, 'failed']; }
    $configured = curl_setopt_array($request, [
        CURLOPT_RESOLVE => ["$host:443:$ip"], CURLOPT_PROXY => '',
        CURLOPT_FOLLOWLOCATION => false, CURLOPT_CONNECTTIMEOUT => 2, CURLOPT_TIMEOUT => 5,
        CURLOPT_HTTPHEADER => ['Accept: image/png, image/jpeg, image/webp;q=0.8, image/avif;q=0.8, image/gif;q=0.5'],
        CURLOPT_WRITEFUNCTION => static function ($request, string $chunk) use (&$bytes, &$tooLarge): int {
            if (strlen($bytes) + strlen($chunk) > 2 * 1024 * 1024) {
                $tooLarge = true;
                return 0;
            }
            $bytes .= $chunk;
            return strlen($chunk);
        },
    ]);
    if (!$configured || !curl_exec($request)) { return [null, $tooLarge ? 'oversized' : 'failed']; }
    $status = curl_getinfo($request, CURLINFO_RESPONSE_CODE);
    if ($status !== 200) { return [null, $status === 403 ? 'denied' : 'failed']; }
    if (portrait_mime($bytes) === null) { return [null, 'content']; }
    try {
        return [portrait_png($bytes), 'saved'];
    } catch (InvalidArgumentException | RuntimeException $e) {
        // A missing GD codec does not prevent the app from decoding the original.
        return [$bytes, 'original'];
    }
}
