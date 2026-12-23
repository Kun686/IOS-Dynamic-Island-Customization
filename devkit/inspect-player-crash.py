"""Attribute a player's Invalid Page fault using only a user-exported Apple .ips."""

import argparse
import json
import re
from pathlib import Path, PurePosixPath


PLAYERS = {"com.tencent.qqmusic": "QQ 音乐", "com.netease.cloudmusic": "网易云音乐"}
MAX_BYTES = 16 * 1024 * 1024
REGION = re.compile(r"^[ \t]*--->[^\n]*?\b((?:0x)?[\da-f]+)-((?:0x)?[\da-f]+)[ \t]+(.*)$", re.I | re.M)


def image_name(value):
    if isinstance(value, str):
        name = PurePosixPath(value).name
        if re.fullmatch(r"[A-Za-z0-9_+-][A-Za-z0-9_. +-]{0,99}", name):
            return name
    return None


def fault_address(report):
    exception = report.get("exception") or {}
    codes = exception.get("rawCodes")
    if isinstance(codes, list) and len(codes) == 2 and type(codes[1]) is int and codes[1] > 0:
        return codes[1]
    codes = exception.get("codes")
    if isinstance(codes, str):
        match = re.fullmatch(r"\s*0x[\da-f]+\s*,\s*(0x[\da-f]+)\s*", codes, re.I)
        if match:
            return int(match[1], 16)
    return None


def inspect_report(path):
    if not path.is_file():
        raise ValueError("regular file required")
    with path.open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("report too large")
    text = data.decode("utf-8-sig").strip()
    header, end = json.JSONDecoder().raw_decode(text)
    remainder = text[end:].strip()
    report = json.loads(remainder) if remainder else header
    if not isinstance(header, dict) or not isinstance(report, dict):
        raise ValueError("invalid report")
    bundle = (report.get("bundleInfo") or {}).get("CFBundleIdentifier") or header.get("bundleID")
    player = PLAYERS.get(bundle.lower()) if isinstance(bundle, str) else None
    if not player:
        raise ValueError("unrecognized player")
    term = report.get("termination") or {}
    if term.get("namespace") != "CODESIGNING" or term.get("code") != 2:
        return f"{player}：报告没有记录 CODESIGNING / 2。"

    address = fault_address(report)
    prefix = f"{player}：CODESIGNING / 2（Invalid Page）。"
    if not address:
        return prefix + "缺少故障地址，无法定位文件。"
    matches = set()
    # The report header identifies the executable's slice. dyld on the same
    # stack can have a different architecture on arm64e-capable devices.
    host_uuid = header.get("slice_uuid")
    if isinstance(host_uuid, str) and re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", host_uuid, re.I):
        host_uuid = host_uuid.lower()
    else:
        host_uuid = None
    host_arches = set()
    for image in report.get("usedImages") or []:
        if not isinstance(image, dict):
            continue
        if (host_uuid and isinstance(image.get("uuid"), str) and image["uuid"].lower() == host_uuid
                and image.get("arch") in ("arm64", "arm64e")):
            host_arches.add(image["arch"])
        base, size = image.get("base"), image.get("size")
        if type(base) is int and type(size) is int and base <= address < base + size:
            name = image_name(image.get("path")) or image_name(image.get("name"))
            if name:
                matches.add(name)
    if len(host_arches) == 1:
        prefix += f"主程序架构为 {host_arches.pop()}。"
    # Apple's arrow marks the faulting VM region. Only accept an explicit file
    # on that same row and independently verify its half-open address range.
    region_info = report.get("vmRegionInfo") or report.get("vmregioninfo") or ""
    mapping_offset = None
    mapping_size = None
    for region in REGION.finditer(region_info):
        start = int(region[1], 16)
        if start <= address < int(region[2], 16):
            mapping_offset = address - start
            mapping_size = int(region[2], 16) - start
            path_match = re.search(r"\s(/[^\n]*?)\s*$", region[3])
            if path_match:
                name = image_name(path_match[1])
                if name:
                    matches.add(name)
    if len(matches) == 1:
        return prefix + "故障地址位于 " + matches.pop() + "。"
    if matches:
        return prefix + "多个具名映射冲突，无法唯一定位文件。"
    evidence = ""
    threads = report.get("threads") or []
    thread = report.get("faultingThread")
    if type(thread) is int and 0 <= thread < len(threads):
        frames = threads[thread].get("frames") or []
        images = report.get("usedImages") or []
        if frames:
            first = frames[0]
            index = first.get("imageIndex")
            if type(index) is int and 0 <= index < len(images) and images[index].get("name") == "dyld":
                if str(first.get("symbol", "")).startswith("dyld3::MachOFile::isMachO("):
                    evidence = "dyld 在检查 Mach-O 文件头时终止。"
                    calls = {frame["symbol"].partition("(")[0] for frame in frames
                             if isinstance(frame, dict) and frame.get("imageIndex") == index
                             and isinstance(frame.get("symbol"), str)}
                    if {"dyld3::MachOFile::forEachRPath", "dyld4::JustInTimeLoader::loadDependents",
                        "dyld4::prepare"} <= calls:
                        evidence += "故障线程正在启动时解析 @rpath 依赖。"
    if mapping_offset == 0:
        evidence += "故障地址位于报告标记的映射起点。"
        if mapping_size % 1024 == 0:
            evidence += f"该区间为 {mapping_size // 1024} KiB。"
    return prefix + evidence + "故障地址未匹配到具名映射，无法定位文件。"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", nargs="+", type=Path, metavar="FILE.ips")
    errors = False
    for index, path in enumerate(parser.parse_args().reports, 1):
        try:
            result = inspect_report(path)
        except (OSError, ValueError, TypeError, AttributeError, RecursionError):
            result = "无法读取为受支持的播放器崩溃报告。"
            errors = True
        print(f"报告 {index}　{result}")
    return 2 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
