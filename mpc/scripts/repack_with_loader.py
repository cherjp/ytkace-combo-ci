"""Repack an unmodified YouTube base IPA with tweak files from a donor IPA.

Instead of letting cyan add 25+ LC_LOAD_* commands (which overflow the free header
padding and overwrite __text at 0x4000), this script:
  1. Starts from the clean base IPA (code and load commands 100% unmodified).
  2. Copies tweak .dylib / .framework / .bundle files and Info.plist from the donor.
  3. Inserts a single LC_LOAD_DYLIB for MPTweakLoader.dylib into empty header padding.
  4. Asserts the executable's __text is byte-identical to the clean base.
"""

import argparse
import plistlib
import struct
import sys
import zipfile

LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_LOAD_DYLIB = 0x0C


def find_app_root(zf):
    candidates = [
        n for n in zf.namelist()
        if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2
    ]
    if len(candidates) != 1:
        raise ValueError(f"Expected one app bundle, got {candidates}")
    return candidates[0][:-len("Info.plist")]  # includes trailing '/'


def patch_main_executable(exe_data, dylib_rpath, executable_name_hint=""):
    magic, cpu, sub, ftype, ncmds, sizeofcmds, flags, res = struct.unpack_from("<8I", exe_data, 0)
    if magic != 0xFEEDFACF or cpu != 0x0100000C:
        raise ValueError("Expected thin arm64 Mach-O executable")

    end = 32 + sizeofcmds
    cmds = []
    text_off = None
    sig = None
    pos = 32
    for _ in range(ncmds):
        cmd, length = struct.unpack_from("<II", exe_data, pos)
        if length < 8 or pos + length > len(exe_data):
            raise ValueError(f"Invalid load command at {pos:#x}")
        raw = exe_data[pos:pos + length]
        if cmd == LC_CODE_SIGNATURE:
            sig = struct.unpack_from("<I", raw, 8)[0]  # dataoff
        elif cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", raw, 64)[0]
            for i in range(nsects):
                so = 72 + i * 80
                sect, seg = struct.unpack_from("<16s16s", raw, so)
                if sect.rstrip(b"\0") == b"__text" and seg.rstrip(b"\0") == b"__TEXT":
                    text_off = struct.unpack_from("<I", raw, so + 48)[0]
        if cmd != LC_CODE_SIGNATURE:
            cmds.append(raw)
        pos += length
    if pos != end or text_off is None:
        raise ValueError("Malformed load commands or missing __text")

    name_bytes = dylib_rpath.encode("utf-8") + b"\0"
    padded = (len(name_bytes) + 7) & ~7
    cmdsize = 24 + padded
    name_struct = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x10000, 0x10000)
    new_cmd = name_struct + name_bytes + b"\0" * (padded - len(name_bytes))
    cmds.append(new_cmd)

    new_cmds_blob = b"".join(cmds)
    new_sizeofcmds = len(new_cmds_blob)
    new_ncmds = len(cmds)
    new_end = 32 + new_sizeofcmds

    if new_end >= text_off:
        raise ValueError(f"Load commands end {new_end:#x} >= __text {text_off:#x}")

    out = bytearray(exe_data)
    struct.pack_into("<I", out, 16, new_ncmds)
    struct.pack_into("<I", out, 20, new_sizeofcmds)
    out[32:new_end] = new_cmds_blob
    # Zero the remainder of the header padding so no stale bytes remain.
    out[new_end:text_off] = b"\0" * (text_off - new_end)

    # Drop the stale App Store code-signature blob from EOF if it is trailing.
    if sig is not None and sig >= text_off and sig <= len(out):
        out = out[:sig]

    # Prove code section (everything up to the removed signature blob) is byte-identical.
    tail_end = sig if (sig is not None and sig >= text_off and sig <= len(exe_data)) else len(exe_data)
    assert bytes(out[text_off:]) == exe_data[text_off:tail_end], "Code section was modified!"
    print(f"patched executable: ncmds {ncmds}->{new_ncmds}, sizeofcmds {sizeofcmds:#x}->{new_sizeofcmds:#x}, "
          f"end {new_end:#x}, __text {text_off:#x}, gap {text_off - new_end} bytes; __text identical")
    return bytes(out)


def repack(base_path, donor_path, loader_path, out_path, display_name=None, bundle_id=None, replace_dylibs=None, remove_dylibs=None, keep_only_dylibs=None, replace_bundles=None):
    with zipfile.ZipFile(base_path) as zbase, zipfile.ZipFile(donor_path) as zdonor:
        b_app = find_app_root(zbase)
        d_app = find_app_root(zdonor)

        files = {}
        for info in zbase.infolist():
            name = info.filename
            if name.endswith("/"):
                continue
            if name == b_app + "Info.plist":
                continue
            rel = name[len(b_app):] if name.startswith(b_app) else name
            top = rel.split("/")[0]
            if top in ("Extensions", "PlugIns", "Watch") or rel == "Watch":
                continue
            if name.startswith("Payload/Watch/"):
                continue
            files[name] = zbase.read(name)

        # Copy donor tweak resources (dylibs, frameworks, root .bundle directories,
        # OpenYouTubeSafariExtension.appex; Info.plist is handled below).
        copied = 0
        for info in zdonor.infolist():
            name = info.filename
            if name.endswith("/") or not name.startswith(d_app):
                continue
            rel = name[len(d_app):]
            top = rel.split("/")[0]
            skip = False
            for rm in (remove_dylibs or []):
                stem = rm[:-len(".dylib")] if rm.endswith(".dylib") else rm
                if rel == f"Frameworks/{rm}" or rel.startswith(f"Frameworks/{stem}.bundle/") or rel.startswith(f"Frameworks/{stem}.framework/"):
                    skip = True
                    break
            if skip:
                continue
            if keep_only_dylibs and top == "Frameworks" and rel.count("/") == 1 and rel.endswith(".dylib"):
                if rel[len("Frameworks/"):] not in keep_only_dylibs:
                    continue
            keep = (
                top == "Frameworks"
                or top.endswith(".bundle")
                or (top == "PlugIns" and rel.startswith("PlugIns/OpenYouTubeSafariExtension.appex/"))
            )
            if keep:
                files[b_app + rel] = zdonor.read(name)
                copied += 1

        plist_bytes = zdonor.read(d_app + "Info.plist")
        plist = plistlib.loads(plist_bytes)
        if display_name:
            plist["CFBundleDisplayName"] = display_name
        if bundle_id:
            plist["CFBundleIdentifier"] = bundle_id
        files[b_app + "Info.plist"] = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)

        # Replace specific tweak dylibs with freshly built versions.
        for name, path in (replace_dylibs or {}).items():
            key = b_app + "Frameworks/" + name
            with open(path, "rb") as f:
                files[key] = f.read()
            print(f"replaced {name} from {path}")

        # Replace root .bundle resources (e.g. YTLite.bundle) from a directory.
        import os
        for bname, src_dir in (replace_bundles or {}).items():
            prefix = b_app + bname + "/"
            for stale in [k for k in list(files.keys()) if k.startswith(prefix)]:
                del files[stale]
            count = 0
            for root, _, fnames in os.walk(src_dir):
                for fn in fnames:
                    full = os.path.join(root, fn)
                    rel = os.path.relpath(full, src_dir).replace("\\", "/")
                    with open(full, "rb") as fh:
                        files[prefix + rel] = fh.read()
                    count += 1
            print(f"replaced {bname} from {src_dir} ({count} files)")

        # Bundle the loader dylib.
        with open(loader_path, "rb") as f:
            loader_bytes = f.read()
        files[b_app + "Frameworks/MPTweakLoader.dylib"] = loader_bytes

        # Patch main executable: exactly ONE LC_LOAD_DYLIB.
        exe_name = plist.get("CFBundleExecutable", "YouTube")
        exe_key = b_app + exe_name
        base_exe = zbase.read(exe_key)
        files[exe_key] = patch_main_executable(base_exe, "@rpath/MPTweakLoader.dylib")

        with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zout:
            for name, data in files.items():
                zout.writestr(name, data)

        print(f"wrote {out_path}: {len(files)} files ({copied} donor files copied), loader injected once")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--base", required=True)
    p.add_argument("--donor", required=True)
    p.add_argument("--loader", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--display-name")
    p.add_argument("--bundle-id")
    p.add_argument("--replace-dylib", action="append", default=[], metavar="NAME=PATH",
                   help="Replace Frameworks/<NAME> with the dylib at PATH (repeatable)")
    p.add_argument("--remove-dylib", action="append", default=[], metavar="NAME",
                   help="Omit Frameworks/<NAME> and matching .bundle/.framework from the donor")
    p.add_argument("--keep-only-dylib", action="append", default=[], metavar="NAME",
                   help="When set (repeatable), copy ONLY these Frameworks/*.dylib files from the donor")
    p.add_argument("--replace-bundle", action="append", default=[], metavar="NAME=DIR",
                   help="Replace app-root bundle NAME with contents of directory DIR")
    args = p.parse_args()
    replacements = {}
    for spec in args.replace_dylib:
        name, path = spec.split("=", 1)
        replacements[name] = path
    bundles = {}
    for spec in args.replace_bundle:
        name, path = spec.split("=", 1)
        bundles[name] = path
    repack(args.base, args.donor, args.loader, args.output, args.display_name, args.bundle_id, replacements,
           args.remove_dylib, set(args.keep_only_dylib), bundles)
