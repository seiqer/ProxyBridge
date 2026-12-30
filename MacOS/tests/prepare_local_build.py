#!/usr/bin/env python3
"""Stage a separate Release project for a fork. Never edit the checkout or install anything."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess

SOURCE = Path(__file__).resolve().parents[1] / "ProxyBridge"
UPSTREAM = "com.interceptsuite.ProxyBridge"
PROVIDERS = ("app-proxy-provider", "dns-proxy")
SIGNING_IDENTITIES = {"developer-id": "Developer ID Application", "development": "Apple Development"}


def replace_setting(config, key, value):
    text, count = re.subn(rf"^{key}\s*=.*$", f"{key} = {value}", config, flags=re.MULTILINE)
    if count != 1:
        raise ValueError(f"Expected exactly one {key} in the signing template")
    return text


def configure_target(dest, target, bundle_id, team, profile, signing_mode):
    template = (SOURCE / f"proxybridge-{target}.xcconfig").read_text()
    settings = {
        "CODE_SIGN_IDENTITY": SIGNING_IDENTITIES[signing_mode],
        "DEVELOPMENT_TEAM": team or "",
        "PROVISIONING_PROFILE_SPECIFIER": profile or "",
        "PRODUCT_BUNDLE_IDENTIFIER": bundle_id,
    }
    if target == "ext":
        settings["PRODUCT_MODULE_NAME"] = "ProxyBridgeExtension"
        # Embed System Extensions expects the product filename recorded in project.pbxproj.
        template += "\nPRODUCT_NAME = $(PRODUCT_BUNDLE_IDENTIFIER)\n"
    for key, value in settings.items():
        template = replace_setting(template, key, value)
    if not team:
        template += "\nCODE_SIGNING_ALLOWED = NO\n"
    (dest / f"Signing-Config-{target}.xcconfig").write_text(template)


def prepare(dest, bundle_id, team=None, app_profile=None, extension_profile=None, *, signing_mode="developer-id"):
    dest = dest.resolve()
    if signing_mode not in SIGNING_IDENTITIES:
        raise ValueError("Unsupported signing mode")
    if SOURCE.parents[1] in (dest, *dest.parents):
        raise ValueError("Use a new directory outside this checkout")
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle_id) or bundle_id.lower() == UPSTREAM.lower():
        raise ValueError("Provide your own reverse-DNS application bundle identifier")
    if any(value is not None for value in (team, app_profile, extension_profile)):
        if not re.fullmatch(r"[A-Z0-9]{10}", team or "") or not all(
                re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._()-]*", s or "") for s in (app_profile, extension_profile)):
            raise ValueError("Signing needs a team ID and both profile names or UUIDs")

    # Only copy the two source trees and shared Xcode project. Don't copy user settings,
    # local signing files, previous products or installer scripts.
    dest.mkdir(mode=0o700)
    for name in ("ProxyBridge", "extension", "ProxyBridge.xcodeproj"):
        shutil.copytree(SOURCE / name, dest / name, ignore=shutil.ignore_patterns("xcuserdata", ".DS_Store"))
    project = dest / "ProxyBridge.xcodeproj" / "project.pbxproj"
    # The target's SDK-specific profile setting takes precedence over its .xcconfig.
    text, count = re.subn(r'^\s*"PROVISIONING_PROFILE_SPECIFIER\[sdk=macosx\*\]" = "[^"]*";$',
                          "", project.read_text(), flags=re.MULTILINE)
    if count != 2 or f"{UPSTREAM}.extension.systemextension" not in text:
        raise ValueError("Xcode project layout changed. Review signing and embedding settings.")
    project.write_text(text.replace(UPSTREAM, bundle_id))
    configure_target(dest, "app", bundle_id, team, app_profile, signing_mode)
    configure_target(dest, "ext", bundle_id + ".extension", team, extension_profile, signing_mode)

    for path in dest.rglob("*.swift"):
        text = path.read_text()
        if UPSTREAM in text:
            path.write_text(text.replace(UPSTREAM, bundle_id))
    # Apple Development uses the standard provider values even for a packaged system extension.
    suffix = "-systemextension" if signing_mode == "developer-id" else ""
    for path in (dest / "ProxyBridge/ProxyBridgeRelease.entitlements", dest / "extension/extensionRelease.entitlements"):
        entitlements = plistlib.loads(path.read_bytes())
        entitlements["com.apple.security.application-groups"] = ["group." + bundle_id]
        entitlements["com.apple.developer.networking.networkextension"] = [name + suffix for name in PROVIDERS]
        path.write_bytes(plistlib.dumps(entitlements, sort_keys=False))
    subprocess.run(["plutil", "-lint", project, dest / "extension/Info.plist"], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new directory outside the repository")
    parser.add_argument("--bundle-id", required=True, help="app ID, also used for group.<ID> and <ID>.extension")
    parser.add_argument("--signing-mode", choices=SIGNING_IDENTITIES, default="developer-id",
                        help="development for registered Macs, developer-id for direct distribution (default)")
    parser.add_argument("--team", help="Team ID (omit team and both profiles for an unsigned build)")
    parser.add_argument("--app-profile", help="main app provisioning profile name or UUID")
    parser.add_argument("--extension-profile", help="system extension provisioning profile name or UUID")
    args = parser.parse_args()
    try:
        prepare(args.destination, args.bundle_id, args.team, args.app_profile, args.extension_profile,
                signing_mode=args.signing_mode)
    except (ValueError, OSError) as error:
        parser.error(str(error))
    print("Prepared Release project" if args.team else "Prepared unsigned Release project")
