"""Check a thin arm64 IPA executable for load commands overlapping __text."""

import argparse
import plistlib
import struct
import sys
import zipfile


def check(path):
    with zipfile.ZipFile(path) as ipa:
        info, = [name for name in ipa.namelist()
                 if name.startswith("Payload/") and name.endswith(".app/Info.plist")
                 and name.count("/") == 2]
        executable = plistlib.loads(ipa.read(info))["CFBundleExecutable"]
        with ipa.open(info.rsplit("/", 1)[0] + "/" + executable) as stream:
            magic, cpu, _, _, count, size, _, _ = struct.unpack("<8I", stream.read(32))
            if magic != 0xFEEDFACF or cpu != 0x0100000C:
                raise ValueError("Expected a thin arm64 Mach-O")
            commands = stream.read(size)

    pos = 0
    start = None
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", commands, pos)
        if length < 8 or pos + length > len(commands):
            raise ValueError("Invalid load command size")
        if cmd == 0x19:  # LC_SEGMENT_64
            sections, = struct.unpack_from("<I", commands, pos + 64)
            if 72 + sections * 80 > length:
                raise ValueError("Invalid section count")
            for i in range(sections):
                offset = pos + 72 + i * 80
                name, segment = struct.unpack_from("<16s16s", commands, offset)
                if name.rstrip(b"\0") == b"__text" and segment.rstrip(b"\0") == b"__TEXT":
                    start, = struct.unpack_from("<I", commands, offset + 48)
        pos += length
    if pos != size or start is None:
        raise ValueError("Invalid command table or missing __TEXT,__text")
    end = 32 + size
    print(f"{path}: commands end={end:#x}, __text={start:#x}, gap={start-end} bytes")
    return end <= start


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", nargs="+")
    results = [check(path) for path in parser.parse_args().ipa]
    sys.exit(0 if all(results) else 1)
