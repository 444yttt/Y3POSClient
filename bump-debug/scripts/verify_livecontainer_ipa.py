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
import re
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


def verify_macho(original, packaged, *, inject, retain_signature=False):
    before, old_end = commands(original)
    after, new_end = commands(packaged)
    require(len(original) == len(packaged), "Mach-O length changed")
    require(original[:16] == packaged[:16] and original[24:32] == packaged[24:32], "Mach-O identity/flags changed")
    retained = [value for kind, value in before if kind != 0x1D or retain_signature]
    values = [value for _, value in after]
    if not retain_signature:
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


def entitlement_xml(data):
    table, _ = commands(data)
    signatures = [raw for kind, raw in table if kind == 0x1D]
    require(len(signatures) == 1, "Expected the original entitlement-bearing signature command")
    offset, size = struct.unpack_from("<II", signatures[0], 8)
    blob = data[offset:offset+size]
    require(len(blob) == size and len(blob) >= 12, "Truncated signature blob")
    magic, length, count = struct.unpack_from(">III", blob)
    require(magic == 0xFADE0CC0 and length <= len(blob) and 12 + count * 8 <= length, "Invalid signature superblob")
    for index in range(count):
        slot, start = struct.unpack_from(">II", blob, 12 + index * 8)
        if slot != 5:
            continue
        require(start + 8 <= length, "Invalid entitlement slot")
        magic, size = struct.unpack_from(">II", blob, start)
        require(magic == 0xFADE7171 and size >= 8 and start + size <= length, "Invalid entitlement blob")
        payload = blob[start+8:start+size]
        value = plistlib.loads(payload)
        require(isinstance(value, dict), "Invalid entitlement dictionary")
        return payload, value
    raise ValueError("Original XML entitlement slot is missing")


def verify(original, packaged, library, *, mode="livecontainer", team_id=None):
    require(mode in ("livecontainer", "sidestore"), "Unsupported verifier mode")
    if mode == "sidestore":
        require(isinstance(team_id, str) and re.fullmatch(r"[A-Z0-9]{10}", team_id), "SideStore requires a valid team ID")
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
        before_main, after_main = source.read(main), output.read(main)
        checks = verify_macho(before_main, after_main, inject=True, retain_signature=mode == "sidestore")
        entitlement_check = None
        if mode == "sidestore":
            before_xml, before_entitlements = entitlement_xml(before_main)
            after_xml, _ = entitlement_xml(after_main)
            require(before_xml == after_xml, "Original entitlement payload changed")
            groups = before_entitlements.get("keychain-access-groups", [])
            require(any(re.fullmatch(r"[A-Z0-9]{10}\.co\.amo\.shared-group", g) for g in groups), "Source does not declare the shared Keychain group")
            entitlement_check = {"original_payload_sha256": digest(before_xml), "original_payload_bytes": len(before_xml), "original_shared_keychain_declaration_preserved": True}
        retained = plists = 0
        remapped = []
        for name in source_names:
            if metadata(name) or name == main:
                continue
            before, after = source.read(name), output.read(name)
            if mode == "sidestore" and name.endswith("/Info.plist") and "KEYCHAIN_SHARED_GROUP" in plistlib.loads(before):
                expected_info = plistlib.loads(before)
                require(re.fullmatch(r"[A-Z0-9]{10}\.co\.amo\.shared-group", expected_info["KEYCHAIN_SHARED_GROUP"]), "Unexpected original Keychain configuration")
                expected_info["KEYCHAIN_SHARED_GROUP"] = team_id + ".co.amo.shared-group"
                require(plistlib.loads(after) == expected_info, "Unexpected SideStore configuration edit: " + name)
                remapped.append(name)
            else:
                require(before == after, "Archive content changed: " + name)
                retained += 1
                plists += name.endswith("/Info.plist")
            require(source.getinfo(name).external_attr == output.getinfo(name).external_attr,
                    "Archive permissions changed: " + name)
        lib_checks = verify_macho(Path(library).read_bytes(), output.read(LIBRARY), inject=False)
        require((output.getinfo(LIBRARY).external_attr >> 16) & 0o777 == 0o755, "Dylib is not executable")
    return {"verified": True, "packaging_mode": mode, "sha256": file_digest(packaged),
            "bytes": Path(packaged).stat().st_size, "input_sha256": PINNED_SHA256,
            "unchanged_archive_entries": retained, "unchanged_info_plists": plists,
            "main": checks, "library": lib_checks, "library_input_sha256": file_digest(library),
            "sidestore_team_id": team_id, "keychain_configuration_files": remapped,
            "entitlements": entitlement_check,
            "runtime_validation": "not performed; external installer must sign this package"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("packaged", type=Path)
    parser.add_argument("library", type=Path)
    parser.add_argument("--mode", choices=("livecontainer", "sidestore"), default="livecontainer")
    parser.add_argument("--team-id")
    args = parser.parse_args()
    print(json.dumps(verify(args.original, args.packaged, args.library, mode=args.mode, team_id=args.team_id), indent=2))


if __name__ == "__main__":
    main()
