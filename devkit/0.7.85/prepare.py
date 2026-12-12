"""Apply the three App changes to a new, private build directory. Inputs stay read-only."""
import argparse
from difflib import unified_diff
from hashlib import sha256
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
# Original files from 8399e1c. Generate the diff against these, never against later edits.
BASE_FILES = {
    "sources/IKStore.swift": "e8545f31021d601be73dc456a1541306b2f10c64cf9fed25df30b1d754315640",
    "sources/IKViews.swift": "a5d613e8b057486b0a5115eb8733fb3c6e5b3123cd95aefe95b1b280e3dace1d",
    "Resources/Info.plist": "ef54563732bc731b8b076c5c2b50aa8c89df35b86b08c0536f6a4f7b2472de07",
}


def changes(base):
    original = {}
    for name, digest in BASE_FILES.items():
        data = (base / name).read_bytes()
        if sha256(data).hexdigest() != digest:
            raise ValueError(f"{name} 与 8399e1c 不一致。请指定原始基线，将后续工程作为 --source 传入。")
        original[name] = data.decode()
    marker = "\n@MainActor\nfinal class HUDRunStatus:"
    _, suffix = original["sources/IKStore.swift"].split(marker, 1)
    updated = {
        "sources/IKStore.swift": (HERE / "IKUpdates.swift").read_text() + marker + suffix,
        "sources/IKViews.swift": original["sources/IKViews.swift"]
            .replace("updates.downloadTarget(for: release)", "updates.downloadPage")
            .replace("updates.downloadOpened(opened, for: release, target: target)",
                     "updates.downloadOpened(opened, for: release)"),
        "Resources/Info.plist": original["Resources/Info.plist"].replace(
            "\t<key>IKUpdateDownloadHosts</key>\n\t<array/>\n", ""),
    }
    for name, text in updated.items():
        # Keep the old portrait URL out of logs and distributable files.
        yield name, "".join(unified_diff(original[name].splitlines(True), text.splitlines(True),
                                         fromfile=name, tofile=name))


def prepare(base, source):
    diffs = list(changes(base))
    info = plistlib.loads((source / "Resources/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")) != (
            "com.YiChen.LDDMH", "0.7.85", "107"):
        raise ValueError("仅支持灵动岛美化 0.7.85（107）工程。")
    if not (source / "TrollSpeed.xcodeproj/project.pbxproj").is_file():
        raise ValueError("缺少 TrollSpeed.xcodeproj 工程。")
    parent = HERE.parents[1] / ".build"
    parent.mkdir(exist_ok=True)
    project = Path(tempfile.mkdtemp(prefix="app-107-", dir=parent))
    try:
        # Copy only Xcode build inputs. No deployment data, signing material or local settings.
        suffixes = {".swift", ".h", ".m", ".mm", ".pch", ".plist", ".tbd", ".strings", ".json",
                    ".png", ".jpg", ".txt", ".css", ".html", ".js", ".pbxproj", ".xcscheme", ".xcworkspacedata"}
        for folder in ("sources", "supports", "headers", "libraries", "Resources", "TrollSpeed.xcodeproj"):
            for path in (source / folder).rglob("*"):
                if path.suffix not in suffixes or path.is_symlink() or not path.is_file() or "xcuserdata" in path.parts:
                    continue
                dest = project / path.relative_to(source)
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, dest)
        for name in ("get-version.sh", "layout/DEBIAN/control"):
            (project / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, project / name)
        for name, diff in diffs:
            applied = subprocess.run(["patch", "-f", "-F", "0", "-p0"], input=diff, text=True, cwd=project,
                                     capture_output=True, timeout=10)
            if applied.returncode:
                raise ValueError(f"{name} 存在冲突，已停止构建。")
            (project / (name + ".orig")).unlink(missing_ok=True)
        return project
    except BaseException:
        shutil.rmtree(project)
        raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path, help="Original 8399e1c checkout")
    parser.add_argument("--source", type=Path, help="Optional 0.7.85 tree containing other edits")
    args = parser.parse_args()
    try:
        print(prepare(args.base, args.source or args.base))
    except (OSError, ValueError) as error:
        parser.error(str(error))
