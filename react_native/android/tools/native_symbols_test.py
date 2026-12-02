import os
import stat
import struct
import subprocess
import sys
import tempfile
import unittest

import native_symbols


def elf(build_id: bytes | None, is64: bool = True, body: bytes = b"") -> bytes:
    """A minimal little-endian ELF: a header, an optional GNU build-ID note and a section table."""
    ehsize = 64 if is64 else 52
    note = b""
    if build_id is not None:
        note = struct.pack("<III", 4, len(build_id), 3) + b"GNU\0" + build_id
    note_offset = ehsize
    shoff = note_offset + len(note) + len(body)
    shentsize = 64 if is64 else 40
    ident = b"\x7fELF" + bytes([2 if is64 else 1, 1, 1]) + bytes(9)
    if is64:
        header = ident + struct.pack("<HHIQQQIHHHHHH", 3, 183, 1, 0, 0, shoff, 0, ehsize, 0, 0, shentsize, 2, 0)
        sections = bytes(shentsize) + struct.pack("<IIQQQQIIQQ", 0, 7, 0, 0, note_offset, len(note), 0, 0, 4, 0)
    else:
        header = ident + struct.pack("<HHIIIIIHHHHHH", 3, 40, 1, 0, 0, shoff, 0, ehsize, 0, 0, shentsize, 2, 0)
        sections = bytes(shentsize) + struct.pack("<IIIIIIIIII", 0, 7, 0, 0, note_offset, len(note), 0, 0, 4, 0)
    return header + note + body + sections


class BuildIdTest(unittest.TestCase):
    def test_64_bit(self):
        self.assertEqual(native_symbols.build_id(elf(b"\xab\xcd\x01")), "abcd01")

    def test_32_bit(self):
        self.assertEqual(native_symbols.build_id(elf(b"\x12\x34", is64=False)), "1234")

    def test_none(self):
        self.assertIsNone(native_symbols.build_id(elf(None)))
        self.assertIsNone(native_symbols.build_id(b"not an elf file"))


class MainTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        # Stands in for llvm-objcopy: records which file it was given as the output's content.
        self.objcopy = os.path.join(self.dir, "objcopy")
        with open(self.objcopy, "w") as f:
            f.write('#!/bin/sh\necho "$2" > "$3"\n')
        os.chmod(self.objcopy, os.stat(self.objcopy).st_mode | stat.S_IXUSR)

    def write(self, name: str, data: bytes) -> str:
        path = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        return path

    def run_tool(self, *args: str) -> str:
        out = os.path.join(self.dir, "out")
        subprocess.run(
            [sys.executable, native_symbols.__file__, "--objcopy", self.objcopy, "--out_dir", out, *args],
            check=True,
        )
        return out

    def test_matches_by_abi_and_build_id(self):
        lib = self.write("jni/arm64-v8a/libfoo.so", elf(b"\x01"))
        other_abi = self.write("jni/x86/libfoo.so", elf(b"\x02"))
        good = self.write("prefab/arm64/libfoo.so", elf(b"\x01", body=b"debug"))
        stale = self.write("prefab/old/libfoo.so", elf(b"\x09", body=b"debug"))
        x86 = self.write("prefab/x86/libfoo.so", elf(b"\x01", body=b"debug"))
        out = self.run_tool(
            f"--lib=arm64-v8a={lib}",
            f"--lib=x86={other_abi}",
            f"--candidate=arm64-v8a={stale}",
            f"--candidate=x86={x86}",
            f"--candidate=arm64-v8a={good}",
        )
        with open(os.path.join(out, "arm64-v8a", "libfoo.so.sym")) as f:
            self.assertEqual(f.read().strip(), good)
        # x86's copy has the arm64 build ID, not the packaged x86 library's.
        self.assertFalse(os.path.exists(os.path.join(out, "x86")))


if __name__ == "__main__":
    unittest.main()
