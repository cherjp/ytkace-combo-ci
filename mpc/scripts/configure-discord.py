#!/usr/bin/env python3
"""Patch a private checkout with the numeric Discord Application ID.

The ID is public configuration, not a secret. Never put a Discord client secret,
bot token, or access token in this repository.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

PLACEHOLDER = "discord-config_token"
PATTERN = re.compile(r"^[0-9]{15,21}$")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parents[1])
    parser.add_argument("--app-id", required=True)
    args = parser.parse_args()
    if not PATTERN.fullmatch(args.app_id):
        parser.error("--app-id must be a numeric Discord Application ID (15-21 digits)")
    scheme = f"discord-{args.app_id}"
    files = 0
    for path in sorted((args.root / "src").glob("*")):
        if path.suffix not in {".m", ".mm", ".x"}:
            continue
        text = path.read_text(encoding="utf-8")
        if PLACEHOLDER in text:
            path.write_text(text.replace(PLACEHOLDER, scheme), encoding="utf-8")
            files += 1
    if files == 0:
        # Allow a second run only if the same scheme is already configured.
        already = all(
            scheme in path.read_text(encoding="utf-8")
            for path in (args.root / "src").glob("*")
            if path.name in {"YTLiteMobileRPC.x", "YTLiteMobileRPCSettings.m"}
        )
        if not already:
            print("No placeholder found and configured scheme doesn't match.", file=sys.stderr)
            return 1
    print(f"Configured {scheme} in {files} source file(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
