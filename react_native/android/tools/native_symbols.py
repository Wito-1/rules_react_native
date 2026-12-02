"""Writes the symbol tables Play reads from an app bundle for the native libraries it packages.

For each packaged library (`--lib ABI=PATH`) this looks for an unstripped copy with the same GNU
build ID among `--candidate ABI=PATH` (an AAR's prefab/ copy, the NDK's libc++_shared.so) and
writes `<out_dir>/<ABI>/<basename>.sym` with its debug info stripped and its symbol table kept, as
AGP's `debugSymbolLevel 'SYMBOL_TABLE'` does. A library with no matching copy gets no file: the
build ID is what makes the table describe the code the app ships.
"""

import argparse
import os
import struct
import subprocess
import sys

_SHT_NOTE = 7
_NT_GNU_BUILD_ID = 3


def build_id(data: bytes) -> str | None:
    """The GNU build ID of a little-endian ELF file, in hex, or None."""
    if data[:4] != b"\x7fELF" or data[5] != 1:
        return None
    if data[4] == 2:
        shoff = struct.unpack_from("<Q", data, 0x28)[0]
        shentsize, shnum = struct.unpack_from("<HH", data, 0x3A)
    else:
        shoff = struct.unpack_from("<I", data, 0x20)[0]
        shentsize, shnum = struct.unpack_from("<HH", data, 0x2E)
    for i in range(shnum):
        header = shoff + i * shentsize
        if struct.unpack_from("<I", data, header + 4)[0] != _SHT_NOTE:
            continue
        if data[4] == 2:
            offset, size = struct.unpack_from("<QQ", data, header + 0x18)
        else:
            offset, size = struct.unpack_from("<II", data, header + 0x10)
        note = offset
        while note + 12 <= offset + size:
            namesz, descsz, kind = struct.unpack_from("<III", data, note)
            desc = note + 12 + ((namesz + 3) & ~3)
            if kind == _NT_GNU_BUILD_ID and data[note + 12 : note + 12 + namesz].rstrip(b"\0") == b"GNU":
                return data[desc : desc + descsz].hex()
            note = desc + ((descsz + 3) & ~3)
    return None


def _file_build_id(path: str) -> str | None:
    with open(path, "rb") as f:
        return build_id(f.read())


def _abi_path(value: str) -> tuple[str, str]:
    abi, sep, path = value.partition("=")
    if not sep:
        raise argparse.ArgumentTypeError(f"expected ABI=PATH, got {value}")
    return abi, path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--objcopy", required=True)
    parser.add_argument("--lib", type=_abi_path, action="append", default=[])
    parser.add_argument("--candidate", type=_abi_path, action="append", default=[])
    parser.add_argument("--out_dir", required=True)
    args = parser.parse_args()

    candidates: dict[tuple[str, str], str] = {}
    for abi, path in args.candidate:
        bid = _file_build_id(path)
        if bid:
            candidates.setdefault((abi, bid), path)
    os.makedirs(args.out_dir, exist_ok=True)
    for abi, path in args.lib:
        bid = _file_build_id(path)
        source = candidates.get((abi, bid)) if bid else None
        if source is None:
            continue
        out = os.path.join(args.out_dir, abi, os.path.basename(path) + ".sym")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        subprocess.run([args.objcopy, "--strip-debug", source, out], check=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
