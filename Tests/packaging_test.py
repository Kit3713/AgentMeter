"""Portable packaging contracts. No network, installation or SDK is needed."""
import contextlib
import datetime
import hashlib
import importlib.util
import io
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile
from unittest.mock import patch


def tool(name, folder="Packaging/Qt"):
    file = Path(__file__).resolve().parents[1] / folder / (name + ".py")
    spec = importlib.util.spec_from_file_location(name, file)
    module = importlib.util.module_from_spec(spec)
    with patch.object(sys, "path", [str(file.parent), *sys.path]):
        spec.loader.exec_module(module)
    return module


versions = tool("release_version")
runtime = tool("windows-runtime")
release = tool("release_manifest")
qa = tool("check_windows_stage")
notices = tool("swift_notices")
upgrade = tool("package_upgrade", "Tests")
plugins = tool("plugins", "Packaging")
review = tool("mac_review_profile", "Packaging")


class PackagingTests(unittest.TestCase):
    def test_private_review_entitlements_use_only_the_bundled_app_identity(self):
        now = datetime.datetime(2027, 1, 1)
        team = "TEST123456"
        leaf = b"disposable-certificate"
        claimed = {review.TEAM: team, review.APP: team+"."+review.BUNDLE}
        allowed = dict(claimed, **{"keychain-access-groups": [team+".*"],
                                  "com.apple.developer.endpoint-security.client": True})
        valid = dict(TeamIdentifier=[team], ApplicationIdentifierPrefix=[team], Platform=["OSX"],
                     DeveloperCertificates=[leaf], ProvisionsAllDevices=True, Entitlements=allowed,
                     CreationDate=now, ExpirationDate=now + datetime.timedelta(days=10))
        self.assertEqual(review.entitlements(valid, team, leaf, now), claimed)
        for invalid in [
            dict(TeamIdentifier=["OTHER12345"]), dict(ApplicationIdentifierPrefix=[]),
            dict(DeveloperCertificates=[b"other"]), dict(Platform=["iOS"]),
            dict(ExpirationDate=now), dict(CreationDate=now + datetime.timedelta(days=1)),
            dict(ProvisionsAllDevices=False), dict(ProvisionedDevices=["synthetic"]),
            dict(Entitlements={review.APP: team+".*", review.TEAM: team}),
            dict(Entitlements={review.APP: claimed[review.APP], review.TEAM: "OTHER12345"}),
            dict(Entitlements=dict(claimed, **{"com.apple.security.get-task-allow": True})),
            dict(Entitlements=dict(claimed, **{"get-task-allow": True})),
        ]:
            with self.subTest(fields=list(invalid)), self.assertRaises(ValueError):
                review.entitlements(dict(valid, **invalid), team, leaf, now)

    def test_profile_staging_is_explicit_outer_bundle_only_and_checks_readback(self):
        team, leaf = "TEST123456", b"disposable-certificate"
        claims = {review.TEAM: team, review.APP: team+"."+review.BUNDLE}
        profile = dict(TeamIdentifier=[team], ApplicationIdentifierPrefix=[team], Platform=["OSX"],
                       DeveloperCertificates=[leaf], ProvisionsAllDevices=True, Entitlements=claims,
                       CreationDate=datetime.datetime(2020, 1, 1), ExpirationDate=datetime.datetime(2099, 1, 1))
        fake = b"synthetic profile wrapper"
        with tempfile.TemporaryDirectory() as area:
            scratch = Path(area).resolve()
            root = scratch/"root/Applications/AgentMeter.app"
            contents = root/"Contents"
            contents.mkdir(parents=True)
            (contents/"Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=review.BUNDLE)))
            source = scratch/"input.provisionprofile"
            source.write_bytes(fake)
            calls = []
            def simulate(*args, payload=b""):
                if args[:3] == ("/usr/bin/security", "cms", "-D"):
                    self.assertEqual(payload, fake)
                    return subprocess.CompletedProcess(args, 0, stdout=plistlib.dumps(profile))
                self.assertEqual(args[0], "/usr/bin/codesign")
                if "--sign" in args:
                    self.assertEqual(Path(args[-1]), root)
                    path = Path(args[args.index("--entitlements")+1])
                    self.assertEqual(plistlib.loads(path.read_bytes()), claims)
                    calls.append("signed")
            with patch.object(review.sys, "platform", "darwin"), \
                    patch.dict(review.os.environ, {"APP_IDENTITY": "synthetic"}), \
                    patch.object(review, "command", side_effect=simulate), \
                    patch.object(review, "signer", return_value=(team, leaf)), \
                    patch.object(review, "claims", side_effect=[{}, {}, claims, {}]):
                review.stage(scratch, source)
                self.assertEqual(calls, ["signed"])
                self.assertEqual((contents/"embedded.provisionprofile").read_bytes(), fake)
                with self.assertRaises(ValueError):
                    review.stage(scratch, source)
                self.assertFalse(list(scratch.rglob("review.plist")))

    def test_upgrade_requires_verified_packages_before_extracting_or_installing(self):
        self.assertEqual(set(upgrade.ASSETS), {"0.6.1", "0.7.0", "0.8.1", "0.9.0", "0.9.1", "0.9.2"})
        with tempfile.TemporaryDirectory() as directory, patch.object(upgrade.subprocess, "run") as run:
            root = Path(directory)
            for version, hosts in upgrade.ASSETS.items():
                self.assertEqual(set(hosts), {"darwin", "linux", "win32"})
                releases = root / f"v{version}"
                releases.mkdir()
                for host, (suffix, checksum) in hosts.items():
                    self.assertRegex(checksum, r"^[0-9a-f]{64}$")
                    with self.subTest(version=version, host=host), patch.object(upgrade.sys, "platform", host):
                        with self.assertRaises(FileNotFoundError):
                            upgrade.prior_binary(root, version, root)
                        (releases / f"AgentMeter-{version}-{suffix}").write_bytes(b"bad content")
                        with self.assertRaisesRegex(RuntimeError, "download digest"):
                            upgrade.prior_binary(root, version, root)
            run.assert_not_called()

    def test_windows_upgrade_requires_a_disposable_hosted_runner(self):
        with patch.object(upgrade.sys, "platform", "win32"), patch.object(upgrade.subprocess, "run") as run:
            for env in ({}, {"RUNNER_ENVIRONMENT": "self-hosted", "GITHUB_ACTIONS": "true"},
                        {"RUNNER_ENVIRONMENT": "github-hosted"}):
                with patch.dict(upgrade.os.environ, env, clear=True):
                    with self.assertRaisesRegex(RuntimeError, "hosted CI runner"):
                        upgrade.setup("unused", Path("unused"))
            run.assert_not_called()

    def test_runtime_notices_are_available_offline_for_reviewed_release_kits(self):
        for host, version, count in (("win32", "6.4.4", 8), ("linux", "6.4.3", 5)):
            with self.subTest(host=host), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                destination = root / "licenses"
                destination.mkdir()
                if host == "win32":
                    (root / "FoundationNetworking.dll").write_bytes(b"fixture")
                else:
                    (root / "usr/lib").mkdir(parents=True)
                with patch.object(notices.sys, "platform", host), patch.object(
                        notices.subprocess, "check_output", return_value=f"Swift version {version}") as run:
                    notices.swift_notices(root)
                    run.assert_called_once_with(["swiftc", "--version"], text=True)
                manifest = (destination / "Swift-runtime.txt").read_text(encoding="utf-8")
                copies = [file for file in destination.iterdir() if file.name != "Swift-runtime.txt"]
                self.assertEqual(len(copies), count)
                self.assertIn(f"swift-{version}-RELEASE/", manifest)
                for file in copies:
                    self.assertIn(hashlib.sha256(file.read_bytes()).hexdigest(), manifest)

    def test_missing_or_altered_runtime_notice_blocks_packaging(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(notices, "TEXTS", Path(directory)):
            with self.assertRaisesRegex(RuntimeError, "Missing the reviewed"):
                notices.notice_text("6.4.4", "Swift", "https://example.invalid", "0"*64)
            (Path(directory) / "Swift.txt").write_text("changed")
            with self.assertRaisesRegex(RuntimeError, "Review the updated"):
                notices.notice_text("6.4.4", "Swift", "https://example.invalid", "0"*64)

    def test_portable_windows_qa_matches_only_installed_application_files(self):
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory) / "qt-stage"
            installed = Path(directory) / "fresh install"
            files = qa.REQUIRED | {"swiftCore.dll", "styles/native.dll", "licenses/Swift.txt"}
            for root in (stage, installed):
                for name in files:
                    file = root / name
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_bytes(b"matched")
            for suffix in ("dat", "exe"):
                (installed / ("unins000." + suffix)).write_bytes(b"Inno")
            self.assertEqual(qa.verify(stage, installed), len(files))
            (stage / "unins000.exe").write_bytes(b"Inno")
            with self.assertRaisesRegex(ValueError, "uninstaller"):
                qa.verify(stage, installed)
            (stage / "unins000.exe").unlink()
            (installed / "swiftCore.dll").write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "differs from Setup"):
                qa.verify(stage, installed)
            (installed / "swiftCore.dll").unlink()
            with self.assertRaisesRegex(ValueError, "file lists differ"):
                qa.verify(stage, installed)

    def test_plugins_match_release_and_each_rebuild(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = plugins.package(root / "first")
            again = plugins.package(root / "again")
            self.assertEqual(first.name, f"AgentMeter-{versions.project_version()}-Agent-Plugins.zip")
            self.assertIn(first.name, release.filenames(versions.project_version()))
            self.assertEqual(first.read_bytes(), again.read_bytes())
            with zipfile.ZipFile(first) as archive:
                self.assertEqual(set(archive.namelist()), {
                    "AgentMeter-Plugins/" + name.as_posix() for name in plugins.source
                })
                for name in (".agents/plugins/marketplace.json", ".claude-plugin/marketplace.json",
                             "plugins/agentmeter/.mcp.json", "plugins/agentmeter/README.md"):
                    self.assertIn("AgentMeter-Plugins/" + name, archive.namelist())
            with self.assertRaises(FileExistsError):
                plugins.package(root / "first")

    def test_all_eight_assets_and_remote_install_format(self):
        version = "0.7.0-alpha.1"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            qt = root / release.QT_SOURCE
            qt.write_bytes(b"synthetic source")
            for suffix in release.SUFFIXES:
                (root / f"AgentMeter-{version}-{suffix}").write_bytes(suffix.encode())
            expected = hashlib.sha256(qt.read_bytes()).hexdigest()
            with patch.object(release, "QT_SHA256", expected):
                release.run(root, version, True)
                checks = root / "SHA256SUMS"
                lines = checks.read_bytes().splitlines(keepends=True)
                self.assertEqual(len(lines), 8)
                self.assertTrue(any(b"Agent-Plugins.zip" in line for line in lines))
                for line in lines:
                    self.assertRegex(line, rb"^[0-9a-f]{64}  [A-Za-z0-9._-]+\n$")
                self.assertTrue(any(b"Windows-x64-CLI.zip" in line for line in lines))
                self.assertTrue(any(b"Linux-x86_64-CLI.tar.gz" in line for line in lines))
                with self.assertRaises(FileExistsError):
                    release.run(root, version, True)
                with self.assertRaises(ValueError):
                    release.run(root, "0.6.2", False)
                unexpected = root / "another-version.zip"
                unexpected.touch()
                with self.assertRaisesRegex(ValueError, "Unexpected file"):
                    release.run(root, version, False)
                unexpected.unlink()
                checks.write_bytes(b"".join(reversed(lines)))
                release.run(root, version, False)
                archive = root / f"AgentMeter-{version}-Windows-x64-CLI.zip"
                archive.write_bytes(b"changed")
                with self.assertRaisesRegex(ValueError, "does not match"):
                    release.run(root, version, False)
                archive.unlink()
                with self.assertRaisesRegex(ValueError, "nonempty"):
                    release.run(root, version, False)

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
