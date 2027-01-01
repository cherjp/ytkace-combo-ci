#!/usr/bin/env python3
"""Prepare an unsigned SideStore IPA for the private on-device RPC tweak.

Run after injecting ytplus.deb and the mobile RPC deb with cyan. This script:
  1. adds discord-<APP_ID> and discord query scheme to the app Info.plist,
  2. embeds the device slice of the official Discord Social SDK framework,
  3. removes stale code signatures from the modified outer app.
No client secret or Discord token is handled here.
"""
from __future__ import annotations

import argparse
import pathlib
import plistlib
import re
import sys
import zipfile


def settings_from_plist(info: dict, app_id: str) -> None:
    scheme = f"discord-{app_id}"
    types = info.setdefault("CFBundleURLTypes", [])
    if not isinstance(types, list):
        raise SystemExit("CFBundleURLTypes is not an array")
    if not any(scheme in entry.get("CFBundleURLSchemes", []) for entry in types if isinstance(entry, dict)):
        types.append({
            "CFBundleTypeRole": "Editor",
            "CFBundleURLName": f"YouTube Plus Mobile Discord RPC ({app_id})",
            "CFBundleURLSchemes": [scheme],
        })
    queries = info.setdefault("LSApplicationQueriesSchemes", [])
    if not isinstance(queries, list):
        raise SystemExit("LSApplicationQueriesSchemes is not an array")
    if "discord" not in queries:
        queries.append("discord")


def sdk_prefixes(path: pathlib.Path) -> list[str]:
    with zipfile.ZipFile(path) as zf:
        names = zf.namelist()
    marker = "/discord_partner_sdk.framework/"
    found = set()
    for name in names:
        normalized = name.replace("\\", "/")
        if marker not in normalized or "/ios-arm64/" not in normalized:
            continue
        if "simulator" in normalized.lower():
            continue
        framework_path = normalized.split(marker, 1)[0] + marker
        found.add(framework_path)
    if not found:
        raise SystemExit(f"No device discord_partner_sdk.framework found in {path}")
    # The official SDK archive contains both lib/debug and lib/release. Prefer
    # the release slice for the embedded IPA; debug is much larger and not for
    # distribution. If no release path exists, ignore any non-release debug
    # directory rather than failing just because both were shipped together.
    release = {item for item in found if "/release/" in item}
    if release:
        return sorted(release)
    non_debug = {item for item in found if "/debug/" not in item.lower()}
    return sorted(non_debug or found)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--app-id", required=True)
    parser.add_argument("--sdk-zip", type=pathlib.Path)
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9]{15,21}", args.app_id):
        parser.error("--app-id must be a 15-21 digit Discord Application ID")

    sdk_prefix = None
    if args.sdk_zip:
        prefixes = sdk_prefixes(args.sdk_zip)
        if len(prefixes) != 1:
            raise SystemExit(f"Expected exactly one device framework, found {prefixes}")
        sdk_prefix = prefixes[0]

    with zipfile.ZipFile(args.input) as source:
        infos = [n for n in source.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(infos) != 1:
            raise SystemExit(f"Expected one Payload/*.app/Info.plist, found {infos}")
        app_info = infos[0]
        app_prefix = app_info.removesuffix("/Info.plist")
        info = plistlib.loads(source.read(app_info))
        settings_from_plist(info, args.app_id)
        patched_info = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)

        sdk_entries: list[tuple[str, zipfile.ZipInfo]] = []
        if args.sdk_zip:
            with zipfile.ZipFile(args.sdk_zip) as sdk:
                for entry in sdk.infolist():
                    normalized = entry.filename.replace("\\", "/")
                    if not normalized.startswith(sdk_prefix):
                        continue
                    relative = normalized[len(sdk_prefix):]
                    if not relative or relative.endswith("/"):
                        continue
                    # We sign the final bundle on-device. Stale nested signatures
                    # must not cause SideStore/AltStore to reject the installed app.
                    if relative.startswith("_CodeSignature/") or relative.endswith(".DS_Store"):
                        continue
                    sdk_entries.append((relative, entry))

        args.output.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(args.output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as target:
            for entry in source.infolist():
                name = entry.filename
                if name == app_info:
                    target.writestr(name, patched_info)
                    continue
                if name.startswith(app_prefix + "/_CodeSignature/"):
                    continue
                if name.startswith(app_prefix + "/Frameworks/discord_partner_sdk.framework/"):
                    continue
                target.writestr(entry, source.read(entry.filename))
            if sdk_entries:
                with zipfile.ZipFile(args.sdk_zip) as sdk:
                    for relative, source_entry in sdk_entries:
                        name = app_prefix + "/Frameworks/discord_partner_sdk.framework/" + relative
                        target.writestr(name, sdk.read(source_entry.filename))

    print(f"Wrote {args.output} ({args.output.stat().st_size} bytes)")
    print(f"App: {app_prefix}")
    print(f"URL scheme: discord-{args.app_id}; query scheme: discord")
    if sdk_entries:
        print(f"Embedded discord_partner_sdk.framework ({len(sdk_entries)} device files)")
    else:
        print("WARNING: no SDK framework embedded")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
