#!/usr/bin/env python3
"""Package the Windows portable build as a standard zip.

Root cause of the 2027-01-02 failure: PowerShell Compress-Archive
writes entry names with backslash separators (core\\sing-box.exe).
Windows Explorer's built-in extractor rejects such archives as
invalid. The zip spec mandates forward slashes, so build the
archive with zipfile and verify every entry name before finishing.

Usage: package-windows-zip.py <release_dir> <output_zip>
"""
import os
import sys
import zipfile


def package(release_dir: str, output_zip: str) -> int:
    release_dir = os.path.abspath(release_dir)
    count = 0
    with zipfile.ZipFile(output_zip, "w", zipfile.ZIP_DEFLATED) as zf:
        for root, dirs, files in os.walk(release_dir):
            dirs.sort()
            for name in sorted(files):
                full = os.path.join(root, name)
                arc = os.path.relpath(full, release_dir).replace(os.sep, "/")
                zf.write(full, arc)
                count += 1
    # Verify: readable, CRCs ok, and no backslash separators anywhere.
    with zipfile.ZipFile(output_zip) as zf:
        bad = zf.testzip()
        if bad is not None:
            raise SystemExit(f"corrupt entry in zip: {bad}")
        names = zf.namelist()
        backslash = [n for n in names if "\\" in n]
        if backslash:
            raise SystemExit(f"backslash separators in zip: {backslash[:5]}")
        for required in ("EasyLink.exe", "core/sing-box.exe",
                         "core/usque.exe", "core/wintun.dll"):
            if required not in names:
                raise SystemExit(f"missing required entry: {required}")
    print(f"packaged {count} files -> {output_zip} "
          f"({os.path.getsize(output_zip)} bytes), forward-slash verified")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    sys.exit(package(sys.argv[1], sys.argv[2]))
