#!/usr/bin/env python3
"""Host-side tests for the configuration and IPA patch scripts (no Xcode needed)."""
from __future__ import annotations

import importlib.util
import pathlib
import plistlib
import tempfile
import unittest
import zipfile

MPC = pathlib.Path(__file__).resolve().parents[1]
APP_ID = "123456789012345678"


def load_script(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), MPC / "scripts" / name)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PrepareIpaTests(unittest.TestCase):
    def test_preserves_app_and_embeds_device_framework(self):
        prepare = load_script("prepare_ipa.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            src = tmp / "input.ipa"
            dst = tmp / "output.ipa"
            sdk = tmp / "sdk.zip"
            original = {
                "CFBundleIdentifier": "com.google.ios.youtube",
                "CFBundleURLTypes": [{"CFBundleURLName": "existing", "CFBundleURLSchemes": ["existingapp"]}],
                "LSApplicationQueriesSchemes": ["discord"],
            }
            with zipfile.ZipFile(src, "w") as z:
                z.writestr("Payload/YouTube.app/Info.plist", plistlib.dumps(original, fmt=plistlib.FMT_BINARY))
                z.writestr("Payload/YouTube.app/YouTube", b"binary")
                z.writestr("Payload/YouTube.app/_CodeSignature/CodeResources", b"stale")
                z.writestr("Payload/YouTube.app/PlugIns/YouTube.appex/Info.plist", plistlib.dumps({"x": 1}))
            with zipfile.ZipFile(sdk, "w") as z:
                base = "discord_social_sdk/lib/release/discord_partner_sdk.xcframework/"
                z.writestr(base + "ios-arm64/discord_partner_sdk.framework/Info.plist", plistlib.dumps({"CFBundleExecutable": "discord_partner_sdk"}))
                z.writestr(base + "ios-arm64/discord_partner_sdk.framework/discord_partner_sdk", b"device bin")
                z.writestr(base + "ios-arm64/discord_partner_sdk.framework/_CodeSignature/CodeResources", b"stale")
                z.writestr(base + "debug_should_not_be_embedded.txt", b"debug marker")
                debug_base = "discord_social_sdk/lib/debug/discord_partner_sdk.xcframework/"
                z.writestr(debug_base + "ios-arm64/discord_partner_sdk.framework/Info.plist", b"debug")
                z.writestr(debug_base + "ios-arm64/discord_partner_sdk.framework/discord_partner_sdk", b"debug bin")
                z.writestr(base + "ios-arm64_x86_64-simulator/discord_partner_sdk.framework/Info.plist", b"sim")
            prepare.settings_from_plist(original, APP_ID)
            self.assertIn(f"discord-{APP_ID}", [s for t in original["CFBundleURLTypes"] for s in t["CFBundleURLSchemes"]])
            self.assertEqual(original["LSApplicationQueriesSchemes"], ["discord"])
            prepare.settings_from_plist(original, APP_ID)
            self.assertEqual(len(original["CFBundleURLTypes"]), 2)
            self.assertEqual(original["LSApplicationQueriesSchemes"], ["discord"])
            # Run the actual command path through subprocess-like monkeypatch is not needed:
            # import the module's main with argv is covered by running the builder directly.
            import argparse
            old_argv = __import__("sys").argv
            __import__("sys").argv = ["prepare_ipa.py", "--input", str(src), "--output", str(dst), "--app-id", APP_ID, "--sdk-zip", str(sdk)]
            try:
                self.assertEqual(prepare.main(), 0)
            finally:
                __import__("sys").argv = old_argv
            with zipfile.ZipFile(dst) as z:
                names = set(z.namelist())
                info = plistlib.loads(z.read("Payload/YouTube.app/Info.plist"))
                fw = "Payload/YouTube.app/Frameworks/discord_partner_sdk.framework/"
                self.assertIn(fw + "Info.plist", names)
                self.assertIn(fw + "discord_partner_sdk", names)
                self.assertNotIn(fw + "_CodeSignature/CodeResources", names)
                self.assertNotIn("Payload/YouTube.app/_CodeSignature/CodeResources", names)
                self.assertNotIn("simulator", " ".join(names))
                self.assertNotIn("debug bin", {z.read(n) for n in names if n.endswith("/discord_partner_sdk")})
                self.assertEqual(z.read(fw + "discord_partner_sdk"), b"device bin")
                self.assertEqual(z.read("Payload/YouTube.app/YouTube"), b"binary")
                self.assertIn("Payload/YouTube.app/PlugIns/YouTube.appex/Info.plist", names)
                self.assertIn(f"discord-{APP_ID}", [s for t in info["CFBundleURLTypes"] for s in t["CFBundleURLSchemes"]])
                self.assertEqual(info["CFBundleIdentifier"], "com.google.ios.youtube")

    def test_invalid_app_id_rejected(self):
        prepare = load_script("prepare_ipa.py")
        with self.assertRaises(SystemExit):
            old = __import__("sys").argv
            __import__("sys").argv = ["prepare_ipa.py", "--input", "x", "--output", "y", "--app-id", "not-a-digit"]
            try:
                prepare.main()
            finally:
                __import__("sys").argv = old


class ConfigureTests(unittest.TestCase):
    def test_configure_is_idempotent(self):
        configure = load_script("configure-discord.py")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "src").mkdir()
            for name in ("YTLiteMobileRPC.x", "YTLiteMobileRPCSettings.m"):
                (root / "src" / name).write_text('@"discord-config_token"\n', encoding="utf-8")
            old = __import__("sys").argv
            try:
                __import__("sys").argv = ["configure-discord.py", "--root", str(root), "--app-id", APP_ID]
                self.assertEqual(configure.main(), 0)
                self.assertEqual(configure.main(), 0)
            finally:
                __import__("sys").argv = old
            text = (root / "src" / "YTLiteMobileRPC.x").read_text(encoding="utf-8")
            self.assertEqual(text, f'@"discord-{APP_ID}"\n')


if __name__ == "__main__":
    unittest.main()
