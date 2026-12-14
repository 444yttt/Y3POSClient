#!/usr/bin/env python3
"""Verify a preserved-identity LiveContainer package against the pinned original.

Independent of the packaging implementation: every retained archive entry and
all executable bytes outside load commands must match the supplied original.
This checks provenance, not successful guest execution on a device.
"""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import struct
import zipfile

PINNED_SHA256 = "0b18338b5db68e39ba1de6f5e45c8c79d2211d25da58dc9d4ffa6783bb41773e"
ROOT = "Payload/Location.app/"
LIBRARY = ROOT + "Frameworks/BumpLocationDebug.dylib"
LOAD_PATH = b"@executable_path/Frameworks/BumpLocationDebug.dylib"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def metadata(name):
    parts = PurePosixPath(name).parts
    return "_CodeSignature" in parts or parts[-1:] == ("embedded.mobileprovision",)


def commands(data):
    require(len(data) >= 32, "Truncated Mach-O")
    magic, cpu, _, _, count, size, _, _ = struct.unpack_from("<8I", data)
    require(magic == 0xFEEDFACF and cpu == 0x100000C, "Expected thin ARM64 Mach-O")
    end = 32 + size
    require(end <= len(data), "Invalid Mach-O header bounds")
    result = []
    offset = 32
    for _ in range(count):
        require(offset + 8 <= end, "Truncated load command")
        kind, length = struct.unpack_from("<II", data, offset)
        require(length >= 8 and length % 8 == 0 and offset + length <= end, "Invalid load command")
        result.append((kind, data[offset:offset + length]))
        offset += length
    require(offset == end, "Load-command bounds mismatch")
    return result, end


def verify_macho(original, packaged, *, inject):
    before, old_end = commands(original)
    after, new_end = commands(packaged)
    require(len(original) == len(packaged), "Mach-O length changed")
    require(original[:16] == packaged[:16] and original[24:32] == packaged[24:32], "Mach-O identity/flags changed")
    retained = [value for kind, value in before if kind != 0x1D]
    values = [value for _, value in after]
    require(all(kind != 0x1D for kind, _ in after), "Stale code-signature command")
    if inject:
        require(len(values) == len(retained) + 1 and values[:-1] == retained, "Unexpected main load-command edits")
        command = values[-1]
        require(len(command) >= 24, "Truncated injected command")
        kind, length, name_offset, timestamp, current, compatibility = struct.unpack_from("<6I", command)
        require((kind, length, name_offset, timestamp, current, compatibility) == (0xC, len(command), 24, 0, 0, 0), "Unexpected injected command")
        require(command[24:].split(b"\0", 1)[0] == LOAD_PATH, "Unexpected dylib path")
    else:
        require(values == retained, "Unexpected dylib load-command edits")
    bound = max(old_end, new_end)
    require(not any(original[old_end:bound]), "Injection overwrote nonblank data")
    require(not any(packaged[new_end:bound]), "Old command bytes retained")
    require(packaged[bound:] == original[bound:], "Native executable payload changed")
    return {"original_load_command_end": old_end, "packaged_load_command_end": new_end,
            "payload_preserved_from_offset": bound, "payload_sha256": digest(packaged[bound:])}


def verify(original, packaged, library):
    require(file_digest(original) == PINNED_SHA256, "Original IPA is not the pinned input")
    with zipfile.ZipFile(original) as source, zipfile.ZipFile(packaged) as output:
        source_names, output_names = source.namelist(), output.namelist()
        require(len(set(source_names)) == len(source_names), "Duplicate source entry")
        require(len(set(output_names)) == len(output_names), "Duplicate output entry")
        expected = {name for name in source_names if not metadata(name)} | {LIBRARY}
        require(set(output_names) == expected, "Unexpected added or missing archive entries")
        require(output.testzip() is None, "Archive CRC failure")
        info = plistlib.loads(source.read(ROOT + "Info.plist"))
        require(info["CFBundleIdentifier"] == "co.amo.ios.location", "Unexpected original bundle ID")
        main = ROOT + info["CFBundleExecutable"]
        checks = verify_macho(source.read(main), output.read(main), inject=True)
        retained = plists = 0
        for name in source_names:
            if metadata(name) or name == main:
                continue
            require(source.read(name) == output.read(name), "Archive content changed: " + name)
            require(source.getinfo(name).external_attr == output.getinfo(name).external_attr,
                    "Archive permissions changed: " + name)
            retained += 1
            plists += name.endswith("/Info.plist")
        lib_checks = verify_macho(Path(library).read_bytes(), output.read(LIBRARY), inject=False)
        require((output.getinfo(LIBRARY).external_attr >> 16) & 0o777 == 0o755, "Dylib is not executable")
    return {"verified": True, "packaging_mode": "livecontainer", "sha256": file_digest(packaged),
            "bytes": Path(packaged).stat().st_size, "input_sha256": PINNED_SHA256,
            "unchanged_archive_entries": retained, "unchanged_info_plists": plists,
            "main": checks, "library": lib_checks, "library_input_sha256": file_digest(library),
            "runtime_validation": "not performed; LiveContainer signs at import/launch"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("packaged", type=Path)
    parser.add_argument("library", type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.original, args.packaged, args.library), indent=2))


if __name__ == "__main__":
    main()
