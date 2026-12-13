"""Package the signed application using UTF-8 member names and Unix file modes."""
import os
from pathlib import Path
import plistlib
import re
import sys
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile


NAME = "灵动岛"
BUNDLE = f"Payload/{NAME}.app/"
OLD_NAMES = ("trollspeed", "islandkit")
OLD_MARKERS = tuple(name.encode(enc) for name in OLD_NAMES for enc in ("utf-8", "utf-16le", "utf-16be"))


def verify(archive):
    entries = archive.infolist()
    paths = {e.filename for e in entries}
    if len(paths) != len(entries) or not {BUNDLE + "Info.plist", BUNDLE + NAME} <= paths:
        raise ValueError("安装包目录或主程序不符合灵动岛发布格式")
    for entry in entries:
        path = entry.filename
        if path != "Payload/" and not path.startswith(BUNDLE):
            raise ValueError(f"安装包有多余的顶层文件 {path}")
        if not path.isascii() and not entry.flag_bits & 0x800:
            raise ValueError(f"ZIP 中的中文路径缺少 UTF-8 标记 {path}")
        contents = archive.read(entry).lower()
        if any(name in path.lower() for name in OLD_NAMES) or any(old in contents for old in OLD_MARKERS):
            raise ValueError(f"文件名或内容仍包含旧应用名称 {path}")
    info = plistlib.loads(archive.read(BUNDLE + "Info.plist"))
    if any(info.get(key) != NAME for key in ("CFBundleDisplayName", "CFBundleName", "CFBundleExecutable")):
        raise ValueError("应用显示名、包名和主程序名须统一为灵动岛")
    if not any("ycldd" in item.get("CFBundleURLSchemes", []) for item in info.get("CFBundleURLTypes", [])):
        raise ValueError("应用未注册 ycldd 启动链接")
    executable = archive.getinfo(BUNDLE + NAME)
    if not executable.file_size or not (executable.external_attr >> 16) & 0o111:
        raise ValueError("主程序为空或缺少执行权限")
    return info


def prepare_stage(root, prefix):
    """Normalize Theos output before signing, including rootless installation paths."""
    executable = Path("Applications", NAME + ".app", NAME)
    if not (root / executable).is_file():
        raise ValueError("暂存目录缺少灵动岛主程序")
    info = root / executable.parent / "Info.plist"
    metadata = plistlib.loads(info.read_bytes())
    metadata["CFBundleExecutable"] = NAME
    metadata.pop("CFBundleIconName", None)
    info.write_bytes(plistlib.dumps(metadata))
    daemon = root / "Library/LaunchDaemons/ch.xxtou.hudservices.plist"
    launch = plistlib.loads(daemon.read_bytes())
    launch["ProgramArguments"] = [prefix.rstrip("/") + "/" + executable.as_posix(), "-hud"]
    daemon.write_bytes(plistlib.dumps(launch))


def package(app, output):
    if not app.is_dir() or app.name != NAME + ".app":
        raise ValueError("找不到灵动岛应用目录")
    suffix = os.getenv("IK_SUFFIX", "")
    if suffix and not re.fullmatch(r"[a-zA-Z0-9._-]+", suffix):
        raise ValueError("IK_SUFFIX 的格式无效")
    output.mkdir(exist_ok=True, parents=True)
    with TemporaryDirectory(dir=output) as work:
        tmp = Path(work) / "signed.tipa"
        with ZipFile(tmp, "w", compression=ZIP_DEFLATED) as archive:
            archive.write(app.parent, "Payload/")
            for file in [app, *sorted(app.rglob("*"))]:
                if file.is_symlink():
                    raise ValueError(f"安装包不应包含符号链接 {file}")
                archive.write(file, "Payload/" + file.relative_to(app.parent).as_posix())
        with ZipFile(tmp) as archive:
            info = verify(archive)
        version = info["CFBundleShortVersionString"]
        if not re.fullmatch(r"\d+(?:\.\d+){0,2}", version):
            raise ValueError("应用版本号无效")
        dest = output / (f"{NAME}_{version}" + ("-" + suffix if suffix else "") + ".tipa")
        os.replace(tmp, dest)
        print(f"Packaged: {dest}")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--stage"]:
        prepare_stage(Path(sys.argv[2]), sys.argv[3])
    else:
        package(Path(sys.argv[1]), Path(sys.argv[2]))
