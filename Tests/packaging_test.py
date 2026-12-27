"""Portable packaging contracts. No network, installation or SDK is needed."""
import contextlib
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


def tool(name):
    file = Path(__file__).resolve().parents[1] / "Packaging/Qt" / (name + ".py")
    spec = importlib.util.spec_from_file_location(name, file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


versions = tool("release_version")
runtime = tool("windows-runtime")


class PackagingTests(unittest.TestCase):
    def test_wrong_qt_archive_rejected_before_staging(self):
        script = Path(__file__).resolve().parents[1] / "Packaging/Qt/notices.py"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "qtbase-6.8.3.tar.gz").write_bytes(b"unexpected source")
            target = root / "package"
            target.mkdir()
            result = subprocess.run([sys.executable, "-B", script, target], cwd=root, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"Review the Qt Base source archive", result.stderr)
            self.assertFalse(list(target.iterdir()))

    def test_release_label(self):
        numeric = {"CFBundleShortVersionString": "0.7.0"}
        self.assertEqual(versions.release_version(numeric), "0.7.0")
        for tag in ("0.7.0-alpha.1", "0.7.0-rc.3", "1.2.3"):
            info = dict(numeric, AgentMeterReleaseVersion=tag)
            self.assertEqual(versions.release_version(info), tag)
            self.assertEqual(info["CFBundleShortVersionString"], "0.7.0")
        for bad in ("v0.7.0", "0.7.0/", "0.7.0-alpha.1\n", "0.7.0-01", "0.7.0-", "0.7.0-..", None, 7):
            with self.assertRaises(ValueError):
                versions.release_version(dict(numeric, AgentMeterReleaseVersion=bad))
        with self.assertRaises(ValueError):
            versions.release_version({"CFBundleShortVersionString": "0.7.0-alpha.1"})

    def test_windows_import_names(self):
        listing = b"Image imports:\r\n    SwiftCore.dll\r\n    _FoundationICU.DLL\r\n\r\n  Summary\r\n"
        with patch.object(runtime.subprocess, "check_output", return_value=listing):
            self.assertEqual(runtime.imported_dlls("dumpbin", Path("engine")),
                             {"swiftcore.dll", "_foundationicu.dll"})

    def test_windows_runtime_closure(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            stage, kit = base / "test stage", base / "test kit"
            stage.mkdir()
            kit.mkdir()
            app = base / "AgentMeterEngine.dll"
            app.write_bytes(b"engine")
            for name in ("swiftCore.dll", "Foundation.dll", "unused.dll", "vcruntime140.dll"):
                (kit / name).write_bytes(b"test")
            imports = {
                "AgentMeterDesktop.exe": {"agentmeterengine.dll", "qt6widgets.dll"},
                "agentmeter.exe": {"agentmeterengine.dll"},
                "AgentMeterEngine.dll": {"foundation.dll", "kernel32.dll"},
                "Foundation.dll": {"swiftcore.dll", "vcruntime140.dll"},
                "swiftCore.dll": {"foundation.dll"},
            }
            output = io.StringIO()
            with patch.object(runtime, "find_runtime", return_value=kit), \
                    patch.object(runtime, "imported_dlls", side_effect=lambda _, f: imports[f.name]), \
                    contextlib.redirect_stdout(output):
                runtime.stage_engine(stage, "dumpbin", app)
                expected = {"AgentMeterEngine.dll", "swiftCore.dll", "Foundation.dll"}
                self.assertEqual({f.name for f in stage.iterdir()}, expected)
                self.assertEqual(set(output.getvalue().splitlines()), expected)
                imports["agentmeter.exe"].add("qt6gui.dll")
                with self.assertRaisesRegex(RuntimeError, "GUI"):
                    runtime.stage_engine(stage, "dumpbin", app)


if __name__ == "__main__":
    unittest.main()
