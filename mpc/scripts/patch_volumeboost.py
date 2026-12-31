"""Patch VolumeBoostYT 1.1.0 sources for Linux Theos and right-bar coexistence."""

import sys

root = sys.argv[1]

mpath = root + "/Makefile"
s = open(mpath, encoding="utf-8").read()
s = s.replace("ARCHS = arm64 arm64e", "ARCHS = arm64")
s = s.replace("TARGET := iphone:clang:latest:16.0", "TARGET := iphone:clang:16.5:15.1")
s = s.replace(
    "VolumeBoostYT_CFLAGS = -fobjc-arc",
    "VolumeBoostYT_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-lambda-capture",
)
s = "\n".join(line for line in s.splitlines() if "LOGOSFLAGS" not in line) + "\n"
open(mpath, "w", encoding="utf-8", newline="\n").write(s)

tpath = root + "/Tweak.x"
t = open(tpath, encoding="utf-8").read()
old = (
    "- (BOOL)shouldBeRequiredToFailByGestureRecognizer:\n"
    "      (UIGestureRecognizer *)otherGestureRecognizer {\n"
    "    return [otherGestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]] ||\n"
    "           [otherGestureRecognizer isKindOfClass:[UISwipeGestureRecognizer class]];\n"
    "  }"
)
# Match flexibly on whitespace so indentation differences cannot break the patch.
import re
pattern = re.compile(
    r"-\s*\(BOOL\)shouldBeRequiredToFailByGestureRecognizer:\s*\(UIGestureRecognizer\s*\*\)otherGestureRecognizer\s*\{[^}]*\}"
)
replacement = (
    "- (BOOL)shouldBeRequiredToFailByGestureRecognizer:\n"
    "    (UIGestureRecognizer *)otherGestureRecognizer {\n"
    "  return NO; // Never delay scroll views or right-side bars.\n"
    "}"
)
t, count = pattern.subn(replacement, t, count=1)
if count != 1:
    raise SystemExit("shouldBeRequiredToFailByGestureRecognizer method not found")
open(tpath, "w", encoding="utf-8", newline="\n").write(t)
print("VolumeBoostYT sources patched (Linux Makefile + non-blocking edge gesture)")
