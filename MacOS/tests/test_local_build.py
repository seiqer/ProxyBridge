"""Check fork build settings in disposable copies. No Xcode, keychain or signing required."""
from pathlib import Path
import os
import plistlib
import subprocess
import tempfile
import unittest

from prepare_local_build import prepare, SOURCE, UPSTREAM


class LocalBuildTests(unittest.TestCase):
    bundle = "org.example.ProxyBridgeTest"

    def test_no_upstream_updater(self):
        # Catch a future merge accidentally bringing the original distribution channel back.
        for path in (SOURCE / "ProxyBridge").glob("*.swift"):
            for marker in ("download.interceptsuite.com", "installUpdateAndQuit", "checkForUpdatesOnStartup"):
                self.assertNotIn(marker, path.read_text(), path.name)

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dest = Path(directory.name) / "project"

    def test_signed_settings(self):
        prepare(self.dest, self.bundle, "EXAMPLE123", "Example App", "Example Extension")
        self.check_settings("Developer ID Application", "-systemextension")

    def test_development_settings(self):
        prepare(self.dest, self.bundle, "EXAMPLE123", "Example App", "Example Extension", signing_mode="development")
        self.check_settings("Apple Development", "")

    def check_settings(self, identity, provider_suffix):
        project = (self.dest / "ProxyBridge.xcodeproj/project.pbxproj").read_text()
        self.assertIn(f"{self.bundle}.extension.systemextension", project)
        self.assertNotIn("PROVISIONING_PROFILE_SPECIFIER[sdk=", project)
        self.assertNotIn(UPSTREAM, project)
        for key, suffix, profile in (("app", "", "Example App"), ("ext", ".extension", "Example Extension")):
            config = (self.dest / f"Signing-Config-{key}.xcconfig").read_text()
            self.assertIn(f"CODE_SIGN_IDENTITY = {identity}\n", config)
            self.assertIn(f"PRODUCT_BUNDLE_IDENTIFIER = {self.bundle}{suffix}\n", config)
            self.assertIn(f"PROVISIONING_PROFILE_SPECIFIER = {profile}\n", config)
            self.assertIn("DEVELOPMENT_TEAM = EXAMPLE123\n", config)
            self.assertNotIn("CODE_SIGNING_ALLOWED = NO", config)
            if key == "ext":
                self.assertIn("PRODUCT_NAME = $(PRODUCT_BUNDLE_IDENTIFIER)", config)
                self.assertIn("PRODUCT_MODULE_NAME = ProxyBridgeExtension", config)
        for path in self.dest.rglob("*.swift"):
            self.assertNotIn(UPSTREAM, path.read_text())
        for name in ["ProxyBridge", "extension"]:
            data = plistlib.loads((self.dest / name / f"{name}Release.entitlements").read_bytes())
            self.assertEqual(data["com.apple.security.application-groups"], ["group." + self.bundle])
            self.assertEqual(set(data["com.apple.developer.networking.networkextension"]),
                             {"app-proxy-provider" + provider_suffix, "dns-proxy" + provider_suffix})
            self.assertTrue(data["com.apple.security.app-sandbox"])
            self.assertEqual(bool(data.get("com.apple.developer.system-extension.install")), name == "ProxyBridge")

    def test_unsigned_copy_and_no_overwrite(self):
        prepare(self.dest, self.bundle)
        for key in ("app", "ext"):
            self.assertIn("CODE_SIGNING_ALLOWED = NO", (self.dest / f"Signing-Config-{key}.xcconfig").read_text())
        with self.assertRaises(FileExistsError):
            prepare(self.dest, self.bundle)

    def test_rejects_bad_input_before_writing(self):
        for values in [(UPSTREAM,), ("bad/id",), (self.bundle, "EXAMPLE123"),
                       (self.bundle, "EXAMPLE123", "App\nOTHER = 1", "Extension")]:
            with self.assertRaises(ValueError):
                prepare(self.dest, *values)
        with self.assertRaises(ValueError):
            prepare(SOURCE, self.bundle)
        with self.assertRaises(ValueError):
            prepare(self.dest, self.bundle, signing_mode="unknown")
        self.assertFalse(self.dest.exists())

    def test_loopback_profile_scope(self):
        from tree_cli import profile

        data = profile({"socks1080": 51000, "socks1082": 51002})
        self.assertIs(data["dnsEnabled"], False)
        self.assertEqual(len(data["proxyRules"]), 2)
        self.assertEqual(len(data["proxyConfigs"]), 2)
        ports = {}
        for proxy in data["proxyConfigs"]:
            self.assertEqual((proxy["type"], proxy["host"], proxy["sendDomain"]), ("socks5", "127.0.0.1", False))
            ports[proxy["id"]] = proxy["port"]
        roots = {}
        for rule in data["proxyRules"]:
            self.assertTrue(rule["enabled"] and rule["includeChildren"] and rule["includeLocalhost"])
            self.assertEqual((rule["protocol"], rule["targetHosts"]), ("TCP", "127.0.0.1;::1"))
            roots[rule["processNames"]] = ports[rule["action"]]
        self.assertEqual(roots, {"pbtree": 51000, "pbtree-stalled": 51002})

    @unittest.skipUnless(os.environ.get("PB_SWIFT_SDK"), "set PB_SWIFT_SDK to compile both macOS targets")
    def test_swift_build(self):
        prepare(self.dest, self.bundle)
        env = os.environ.copy()
        env.pop("CPATH", None)  # Don't mix the caller's SDK headers with the selected SDK.
        sdk = subprocess.check_output(["xcrun", "--sdk", env["PB_SWIFT_SDK"], "--show-sdk-path"], text=True).strip()
        for arch in ("arm64", "x86_64"):
            for name in ("extension", "ProxyBridge"):
                print(f"Compiling {name} ({arch})", flush=True)
                output = self.dest / f"{name}-{arch}"
                cmd = ["swiftc", "-O", "-whole-module-optimization", "-suppress-warnings", "-swift-version", "5",
                       "-target", f"{arch}-apple-macosx15.0", "-sdk", sdk,
                       "-enable-upcoming-feature", "MemberImportVisibility"]
                if name == "ProxyBridge":
                    cmd.extend(["-default-isolation", "MainActor"])
                subprocess.run([*cmd, *sorted((self.dest / name).glob("*.swift")), "-o", output], env=env, check=True)
                subprocess.run(["lipo", output, "-verify_arch", arch], check=True)
        help_text = subprocess.check_output([self.dest / f"ProxyBridge-{os.uname().machine}", "--help"], text=True)
        self.assertIn("ProxyBridge CLI", help_text)
        self.assertIn("without contacting a server", help_text)
        app = self.dest / f"ProxyBridge-{os.uname().machine}"
        self.assertNotIn(b"download.interceptsuite.com", app.read_bytes())
        output = subprocess.check_output([app, "--update"], text=True, timeout=5)
        self.assertIn("Upstream updates are disabled", output)


if __name__ == "__main__":
    unittest.main()
