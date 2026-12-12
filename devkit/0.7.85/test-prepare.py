"""Check the App integration against a read-only 8399e1c checkout."""
import argparse
from pathlib import Path
import plistlib
import shutil
import tempfile

from prepare import BASE_FILES, HERE, prepare


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    base = parser.parse_args().base
    parent = HERE.parents[1] / ".build"
    parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=parent) as tmp:
        source = Path(tmp)
        for name in [*BASE_FILES, "TrollSpeed.xcodeproj/project.pbxproj", "layout/DEBIAN/control", "get-version.sh"]:
            (source / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(base / name, source / name)
        for name in ("sources/IKStore.swift", "sources/IKViews.swift"):
            path = source / name
            path.write_text("// Independent edit\n" + path.read_text())
        info = source / "Resources/Info.plist"
        info.write_text(info.read_text().replace("</dict>\n</plist>", "<key>IndependentEdit</key><true/>\n</dict>\n</plist>"))
        before = {name: (source / name).read_bytes() for name in BASE_FILES}
        project = prepare(base, source)
        try:
            store = (project / "sources/IKStore.swift").read_text()
            views = (project / "sources/IKViews.swift").read_text()
            assert store.startswith("// Independent edit\n" + (HERE / "IKUpdates.swift").read_text())
            assert views.startswith("// Independent edit\n") and "updates.downloadPage" in views
            assert "IndependentEdit" in (project / "Resources/Info.plist").read_text()
            assert all((source / name).read_bytes() == data for name, data in before.items())
            print("App integration: independent edits in all three files retained, inputs untouched")
        finally:
            shutil.rmtree(project)

        views = source / "sources/IKViews.swift"
        views.write_text(views.read_text().replace("updates.downloadTarget(for: release)", "otherPage"))
        original = views.read_bytes()
        try:
            invalid = prepare(base, source)
        except ValueError as error:
            assert "IKViews.swift" in str(error) and views.read_bytes() == original
        else:
            shutil.rmtree(invalid)
            raise AssertionError("Conflicting edit was overwritten")
        info.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "2.0", "CFBundleVersion": "c016dd82"}))
        try:
            invalid = prepare(base, source)
        except ValueError as error:
            assert "0.7.85" in str(error)
        else:
            shutil.rmtree(invalid)
            raise AssertionError("Unexpectedly accepted a 2.0 project")
        print("App integration: overlapping edits and 2.0 rejected")


if __name__ == "__main__":
    main()
