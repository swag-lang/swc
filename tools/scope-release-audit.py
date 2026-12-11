"""Check that a staged Windows Swag Scope release is one executable with system imports."""

import argparse
import mmap
from pathlib import Path
import re
import struct
import sys


# Windows inbox libraries used by the Swag runtime or Scope's standard modules. Keep this
# explicit so a new redistributable or application DLL requires a packaging review.
SYSTEM_LIBRARIES = {
    "advapi32.dll", "avrt.dll", "comctl32.dll", "d3d11.dll", "dwmapi.dll", "gdi32.dll",
    "gdiplus.dll", "iphlpapi.dll", "kernel32.dll", "ole32.dll", "opengl32.dll",
    "shell32.dll", "ucrtbase.dll", "user32.dll", "winhttp.dll", "winspool.drv",
    "ws2_32.dll", "wtsapi32.dll", "xaudio2_9.dll", "xinput1_4.dll",
}
API_SET = re.compile(r"(?:api|ext)-ms-win-[a-z0-9-]+\.dll\Z")
LIBRARY_NAME = re.compile(rb"[a-zA-Z0-9_.-]+\Z")


def imported_libraries(data: mmap.mmap) -> set[str]:
    if data[:2] != b"MZ":
        raise ValueError("missing DOS header")
    (pe_offset,) = struct.unpack_from("<I", data, 0x3C)
    if data[pe_offset:pe_offset + 4] != b"PE\0\0":
        raise ValueError("missing PE header")
    machine, section_count, _, _, _, optional_size, flags = struct.unpack_from(
        "<HHIIIHH", data, pe_offset + 4
    )
    optional = pe_offset + 24
    (magic,) = struct.unpack_from("<H", data, optional)
    if machine != 0x8664 or magic != 0x20B or not flags & 2 or flags & 0x2000:
        raise ValueError("expected a Windows x64 executable")
    if optional_size < 112:
        raise ValueError("truncated PE optional header")
    (image_base,) = struct.unpack_from("<Q", data, optional + 24)
    (header_size,) = struct.unpack_from("<I", data, optional + 60)
    (directory_count,) = struct.unpack_from("<I", data, optional + 108)
    if directory_count > (optional_size - 112) // 8:
        raise ValueError("PE data directories exceed the optional header")
    section_table = optional + optional_size
    section_end = section_table + 40 * section_count
    if not 1 <= section_count <= 96 or not section_end <= header_size <= len(data):
        raise ValueError("invalid PE section table")

    sections = []
    for index in range(section_count):
        start = section_table + index * 40
        _, address, length, offset = struct.unpack_from("<IIII", data, start + 8)
        sections.append((address, length, offset))

    def file_range(rva: int, length: int) -> tuple[int, int]:
        if rva <= 0:
            raise ValueError("missing PE import address")
        if rva < header_size and length <= header_size - rva:
            return rva, header_size
        for address, raw_length, offset in sections:
            relative = rva - address
            end = offset + raw_length
            if 0 <= relative < raw_length and length <= raw_length - relative and end <= len(data):
                return offset + relative, end
        raise ValueError("import data is outside the PE file")

    libraries = set()
    # PE import directory and delay-import directory, respectively.
    for directory, descriptor_size, name_field in ((1, 20, 12), (13, 32, 4)):
        if directory >= directory_count:
            continue
        rva, length = struct.unpack_from("<II", data, optional + 112 + directory * 8)
        if rva == length == 0:
            continue
        if not rva or length < descriptor_size:
            raise ValueError("truncated import directory")

        table, _ = file_range(rva, length)
        for descriptor in range(table, table + length - descriptor_size + 1, descriptor_size):
            if data[descriptor:descriptor + descriptor_size] == bytes(descriptor_size):
                break
            (name_rva,) = struct.unpack_from("<I", data, descriptor + name_field)
            if directory == 13:
                (attributes,) = struct.unpack_from("<I", data, descriptor)
                if attributes == 0:
                    name_rva -= image_base  # Legacy delay imports store a virtual address.
                elif attributes != 1:
                    raise ValueError("unsupported delay-import attributes")
            name, end = file_range(name_rva, 1)
            terminator = data.find(b"\0", name, min(end, name + 256))
            if terminator < 0 or not LIBRARY_NAME.fullmatch(data[name:terminator]):
                raise ValueError("invalid imported library name")
            libraries.add(data[name:terminator].decode("ascii").lower())
        else:
            raise ValueError("import directory has no terminator")

    return libraries


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="directory containing only the staged swagscope.exe")
    args = parser.parse_args()
    try:
        entries = list(args.directory.iterdir())
        if (len(entries) != 1 or entries[0].name != "swagscope.exe" or entries[0].is_symlink()
                or not entries[0].is_file()):
            raise ValueError("the release directory must contain only the regular file swagscope.exe")
        with entries[0].open("rb") as executable, mmap.mmap(executable.fileno(), 0, access=mmap.ACCESS_READ) as data:
            libraries = imported_libraries(data)
        unexpected = sorted(name for name in libraries if name not in SYSTEM_LIBRARIES and not API_SET.fullmatch(name))
        if unexpected:
            raise ValueError("non-system imports: " + ", ".join(unexpected))
    except (OSError, ValueError, struct.error) as error:
        print(f"scope-release-audit: {error}", file=sys.stderr)
        return 1

    print("scope-release-audit: single x64 Windows executable")
    for name in sorted(libraries):
        print(f"system import: {name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
