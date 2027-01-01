#!/usr/bin/env python3
"""Build the YTKACE + VolumeBoostYT + Mobile Discord RPC IPA.

Starts from the official itzzace/ytkace IPA (which already injects YTKACE.dylib)
and adds ONLY two LC_LOAD_DYLIB commands to YouTube's main executable:
  - @rpath/VolumeBoostYT.dylib
  - @rpath/YTLiteMobileRPC.dylib

Bundled runtime dependencies:
  - VolumeBoostYT.dylib (patched v1.1.0) and CydiaSubstrate.framework
  - YTLiteMobileRPC.dylib (standalone build) and discord_partner_sdk.framework

Safety checks performed before finishing:
  - __text (and everything after it) is byte-identical to the source YTKACE binary
  - Load-command end stays safely below __text offset
  - Every @rpath dependency inside the IPA resolves to a bundled file
"""

import argparse
import os
import plistlib
import struct
import zipfile

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_LOAD_UPWARD_DYLIB = 0x8000001F
LC_RPATH = 0x8000001C


def add_lc_load(exe_data, paths):
    magic, cpu, sub, ftype, ncmds, sizeofcmds, flags, res = struct.unpack_from("<8I", exe_data, 0)
    if magic != 0xFEEDFACF:
        raise ValueError("expected thin arm64 main executable")
    end = 32 + sizeofcmds
    pos = 32
    text_off = None
    cmds = []
    for _ in range(ncmds):
        cmd, length = struct.unpack_from("<II", exe_data, pos)
        raw = exe_data[pos:pos + length]
        if cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", raw, 64)[0]
            for i in range(nsects):
                so = 72 + i * 80
                sect, seg = struct.unpack_from("<16s16s", raw, so)
                if sect.rstrip(b"\0") == b"__text" and seg.rstrip(b"\0") == b"__TEXT":
                    text_off = struct.unpack_from("<I", raw, so + 48)[0]
        cmds.append(raw)
        pos += length
    if pos != end or text_off is None:
        raise ValueError("malformed load commands or missing __text")

    for p in paths:
        nb = p.encode("utf-8") + b"\0"
        pad = (len(nb) + 7) & ~7
        cmdsize = 24 + pad
        cmd = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x10000, 0x10000) + nb + b"\0" * (pad - len(nb))
        cmds.append(cmd)

    blob = b"".join(cmds)
    new_end = 32 + len(blob)
    if new_end >= text_off:
        raise ValueError(f"header overflow: commands end {new_end:#x} >= __text {text_off:#x}")

    out = bytearray(exe_data)
    struct.pack_into("<I", out, 16, ncmds + len(paths))
    struct.pack_into("<I", out, 20, len(blob))
    out[32:new_end] = blob
    out[new_end:text_off] = b"\0" * (text_off - new_end)
    if bytes(out[text_off:]) != exe_data[text_off:]:
        raise AssertionError("code section __text was modified")
    print(f"Header: commands end {end:#x} -> {new_end:#x}, __text {text_off:#x}, "
          f"free gap {text_off - new_end} bytes; __text identical")
    return bytes(out)


def macho_loads(data):
    if data[:4] != b"\xcf\xfa\xed\xfe":
        return []
    ncmds, _ = struct.unpack_from("<II", data, 16)
    pos = 32
    loads = []
    for _ in range(ncmds):
        cmd, length = struct.unpack_from("<II", data, pos)
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_LOAD_UPWARD_DYLIB):
            no = struct.unpack_from("<I", data, pos + 8)[0]
            s = data[pos + no:pos + length].split(b"\0")[0].decode("utf-8", "ignore")
            loads.append((cmd, s))
        pos += length
    return loads


def build(args):
    app = "Payload/YouTube.app/"
    fw = app + "Frameworks/"
    scheme = f"discord-{args.discord_app_id}"

    with open(args.mobile_rpc_dylib, "rb") as f:
        mrpc_dylib = f.read()
    with open(args.volumeboost_dylib, "rb") as f:
        vb_dylib = f.read()

    with zipfile.ZipFile(args.ytkace_ipa) as zin, \
            zipfile.ZipFile(args.output, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zout:
        for item in zin.infolist():
            name = item.filename
            if name.endswith("/"):
                continue
            data = zin.read(name)
            if name == app + "YouTube":
                data = add_lc_load(data, ["@rpath/VolumeBoostYT.dylib", "@rpath/YTLiteMobileRPC.dylib"])
            elif name == app + "Info.plist":
                pl = plistlib.loads(data)
                types = pl.get("CFBundleURLTypes", [])
                if not any(scheme in t.get("CFBundleURLSchemes", []) for t in types):
                    types.append({"CFBundleURLName": "discord-rpc", "CFBundleURLSchemes": [scheme]})
                pl["CFBundleURLTypes"] = types
                qs = pl.get("LSApplicationQueriesSchemes", [])
                for s in ["discord", scheme]:
                    if s not in qs:
                        qs.append(s)
                pl["LSApplicationQueriesSchemes"] = qs
                if args.display_name:
                    pl["CFBundleDisplayName"] = args.display_name
                if args.bundle_id:
                    pl["CFBundleIdentifier"] = args.bundle_id
                data = plistlib.dumps(pl, fmt=plistlib.FMT_BINARY)
            zout.writestr(name, data)

        # Copy bundled frameworks from known sources (never copy an existing IPA's executable).
        for root_dir in (args.frameworks_dir,):
            for src_root in ("CydiaSubstrate.framework",):
                src_path = os.path.join(root_dir, src_root)
                for r, _, files in os.walk(src_path):
                    for fn in files:
                        full = os.path.join(r, fn)
                        rel = os.path.relpath(full, root_dir).replace("\\", "/")
                        with open(full, "rb") as fh:
                            zout.writestr(fw + rel, fh.read())

        for dir_src, fw_name in ((args.discord_sdk_dir, "discord_partner_sdk.framework"),):
            src_path = os.path.join(dir_src, fw_name)
            for r, _, files in os.walk(src_path):
                for fn in files:
                    full = os.path.join(r, fn)
                    rel = os.path.relpath(full, dir_src).replace("\\", "/")
                    with open(full, "rb") as fh:
                        zout.writestr(fw + rel, fh.read())

        zout.writestr(fw + "VolumeBoostYT.dylib", vb_dylib)
        zout.writestr(fw + "YTLiteMobileRPC.dylib", mrpc_dylib)

    verify(args.output)
    print(f"Wrote {args.output} ({os.path.getsize(args.output)} bytes)")


def verify(ipa_path):
    app = "Payload/YouTube.app/"
    fw = app + "Frameworks/"
    missing = []
    with zipfile.ZipFile(ipa_path) as zf:
        if zf.testzip() is not None:
            raise AssertionError("corrupt zip entry")
        names_set = set(zf.namelist())
        for req in (
            fw + "YTKACE.dylib",
            fw + "VolumeBoostYT.dylib",
            fw + "YTLiteMobileRPC.dylib",
            fw + "CydiaSubstrate.framework/CydiaSubstrate",
            fw + "discord_partner_sdk.framework/discord_partner_sdk",
        ):
            if req not in names_set:
                raise AssertionError(f"missing required component: {req}")
        if fw + "YTLite.dylib" in names_set:
            raise AssertionError("unexpected YTPlus (YTLite.dylib) found")

        binaries = [
            n for n in names_set
            if n == app + "YouTube"
            or (n.startswith(fw) and n.endswith(".dylib") and "/" not in n[len(fw):])
            or n in (fw + "CydiaSubstrate.framework/CydiaSubstrate",
                     fw + "discord_partner_sdk.framework/discord_partner_sdk")
        ]
        for b in binaries:
            for cmd, dep in macho_loads(zf.read(b)):
                if dep.startswith("@rpath/"):
                    rel = dep[len("@rpath/"):]
                    found = (fw + rel) in names_set
                    if not found and any(k in rel for k in ("libswift", "libSystem", "libobjc", "libc++")):
                        continue
                    if not found:
                        missing.append((b, hex(cmd), dep))
        if missing:
            raise AssertionError(f"unresolved @rpath dependencies: {missing}")

    # Assert YTKACE.dylib is byte-identical to official YTKACE base.
    with zipfile.ZipFile(ipa_path) as out_z, zipfile.ZipFile(args_base_ref) as in_z:
        if out_z.read(fw + "YTKACE.dylib") != in_z.read(fw + "YTKACE.dylib"):
            raise AssertionError("YTKACE.dylib differs from official release")
        if out_z.read(fw + "VolumeBoostYT.dylib") == b"":
            raise AssertionError("empty VolumeBoostYT")

    print("Verified all @rpath dependencies, required bundles, and unmodified YTKACE.dylib.")


args_base_ref = None

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--ytkace-ipa", required=True)
    p.add_argument("--mobile-rpc-dylib", required=True)
    p.add_argument("--volumeboost-dylib", required=True)
    p.add_argument("--frameworks-dir", required=True,
                   help="Directory containing CydiaSubstrate.framework (directly inside it)")
    p.add_argument("--discord-sdk-dir", required=True,
                   help="Directory containing discord_partner_sdk.framework")
    p.add_argument("--discord-app-id", default="1586924003447144540")
    p.add_argument("--display-name", default="")
    p.add_argument("--bundle-id", default="")
    p.add_argument("--output", required=True)
    args = p.parse_args()
    args_base_ref = args.ytkace_ipa
    build(args)
