import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


TOOL = Path(__file__).with_name("inspect-player-crash.py")


class PlayerCrashTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "fixture.ips"
        self.header = {"bundleID": "com.tencent.QQMusic"}
        self.report = {"termination": {"namespace": "CODESIGNING", "code": 2},
                       "exception": {"rawCodes": [0, 4096]},
                       "usedImages": [{"base": 0, "size": 4096, "name": "dyld"}]}

    def read(self, single=False):
        lines = [dict(self.report, bundleInfo={"CFBundleIdentifier": "com.netease.cloudmusic"})] if single else [self.header, self.report]
        self.path.write_text("\n".join(json.dumps(line) for line in lines))
        return subprocess.run([sys.executable, TOOL, self.path], capture_output=True, text=True, timeout=5)

    def test_unmapped_address_at_exclusive_end(self):
        self.assertIn("未匹配到具名映射", self.read().stdout)

    def test_image_at_first_byte(self):
        self.report["usedImages"].append({"base": 4096, "size": 256, "path": "/private/opaque/Example.dylib"})
        result = self.read(single=True)
        self.assertEqual(result.returncode, 0)
        self.assertIn("网易云音乐", result.stdout)
        self.assertIn("故障地址位于 Example.dylib", result.stdout)
        self.assertNotIn("opaque", result.stdout)

    def test_named_vm_region_even_before_image_registration(self):
        self.report["exception"] = {"codes": "0x00000002, 0x00001000"}
        self.report["vmRegionInfo"] = ("--->  mapped file  1000-2000 [ 4K] r--/rwx SM=COW  /private/opaque/Library.dylib\n"
                                       "      mapped file  2000-3000 [ 4K] r--/rwx SM=COW  /private/opaque/Other.dylib\n")
        self.assertIn("故障地址位于 Library.dylib", self.read().stdout)

    def test_anonymous_region(self):
        self.report["vmRegionInfo"] = "--->  mapped file   1000-2000 [ 4K] r--/rwx SM=COW (no file name)"
        self.assertIn("未匹配到具名映射", self.read().stdout)

    def test_loader_stack_does_not_name_the_unregistered_file(self):
        self.report["faultingThread"] = 0
        self.report["threads"] = [{"frames": [{"imageIndex": 0, "symbol": "dyld3::MachOFile::isMachO(...)"}]}]
        self.report["vmRegionInfo"] = "--->  mapped file  1000-2000 [ 4K] r-x/rwx SM=COW"
        line = self.read().stdout
        self.assertIn("dyld 在检查 Mach-O 文件头", line)
        self.assertIn("映射起点", line)
        self.assertIn("无法定位文件", line)

    def test_conflicting_evidence(self):
        self.report["usedImages"].append({"base": 4096, "size": 64, "name": "A"})
        self.report["vmRegionInfo"] = "--->  mapped file  1000-2000 [ 4K]  /private/B"
        self.assertIn("冲突", self.read().stdout)

    def test_host_arch_comes_from_executable_slice(self):
        self.header["slice_uuid"] = "6bd50856-765c-4578-ad40-e1a0b4e2ec15"
        self.report["usedImages"][0].update(arch="arm64e", uuid="other-image")
        self.assertNotIn("主程序架构", self.read().stdout)
        self.report["usedImages"].append({"arch": "arm64", "uuid": self.header["slice_uuid"].upper()})
        output = self.read().stdout
        self.assertIn("主程序架构为 arm64。", output)
        self.assertNotIn(self.header["slice_uuid"], output)

    def test_rpath_is_a_loading_stage_and_not_a_file_identity(self):
        symbols = ["dyld3::MachOFile::isMachO", "dyld3::MachOFile::forEachRPath",
                   "dyld4::JustInTimeLoader::loadDependents", "dyld4::prepare"]
        frames = [{"imageIndex": 0, "symbol": name + "(...)"} for name in symbols]
        self.report.update(faultingThread=0, threads=[{"frames": frames}],
                           vmRegionInfo="--->  mapped file  1000-29000 [160K] r-x/rwx SM=COW")
        line = self.read().stdout
        self.assertIn("启动时解析 @rpath 依赖", line)
        self.assertIn("160 KiB", line)
        self.assertIn("无法定位文件", line)
        frames[-1]["imageIndex"] = 1
        self.assertNotIn("@rpath", self.read().stdout)

    def test_other_termination_or_missing_address(self):
        self.report["exception"] = {}
        self.assertIn("缺少故障地址", self.read().stdout)
        self.report["termination"]["namespace"] = "SIGNAL"
        self.assertIn("没有记录 CODESIGNING", self.read().stdout)

    def test_other_app_or_malformed_file(self):
        self.header = {"bundleID": "example.other"}
        self.assertEqual(self.read().returncode, 2)
        self.path.write_text("fixture-private-value")
        result = subprocess.run([sys.executable, TOOL, self.path], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("fixture-private-value", result.stdout)


if __name__ == "__main__":
    unittest.main()
