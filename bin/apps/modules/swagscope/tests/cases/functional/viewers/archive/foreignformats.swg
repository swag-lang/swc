#global private

using Core, Gui, Gui.Testing, Viewers

const CsvText = "id,reading\n1,20.5\n2,21.0\n3,19.75\n\n"

// Loads one member and returns its bytes as text, or fails the test.
func memberText(fileName, member: string)->String
{
    let archive = expect Archive.Zip.load(fileName)
    let entry   = unwrap archive.tryFindEntry(member)
    let bytes   = expect Archive.Zip.loadEntry(fileName, entry)
    return String.from(cast(string, bytes.toSlice()))
}

// Every format exposes the same field kit with the same member sizes.
func requireFieldKit(fileName: string)
{
    let archive = expect Archive.Zip.load(fileName)
    var files   = 0
    for entry in archive.entries where not entry.isDirectory and not entry.isLink() and entry.path != "data/big.txt"
    {
        files += 1
    }

    Swag.require(files == 3)
    Swag.require(archive.tryFindEntry("data/observations.csv")!.uncompressedSize == 45)
    Swag.require(archive.tryFindEntry("notes/README.txt")!.uncompressedSize == 29)
    Swag.require(archive.tryFindEntry("src/sensor.cpp")!.uncompressedSize == 28)
    Swag.require(Utf8.startsWith(memberText(fileName, "notes/README.txt").toString(), "Field kit notes"))
    Swag.require(Utf8.startsWith(memberText(fileName, "src/sensor.cpp").toString(), "int sensor()"))
}

#test
{
    requireFieldKit(scopeTestFixturePath("bz2/field-kit.tar.bz2"))
    requireFieldKit(scopeTestFixturePath("xz/field-kit.tar.xz"))
}

// A bare bzip2 or xz file shows its one decoded payload under the stem of its name.
#test
{
    for fileName, index in ["bz2/field-notes.txt.bz2", "xz/field-notes.txt.xz"]
    {
        let path    = scopeTestFixturePath(fileName)
        let archive = expect Archive.Zip.load(path)
        Swag.require(archive.entries.count == 1 and archive.entries[0].path == "field-notes.txt")
        Swag.require(memberText(path, "field-notes.txt").toString() == "Plain text compressed on its own.\n")
        Swag.require(archive.entries[0].codec == index + 1)
    }
}

// 7z reads encoded headers and decodes copy, LZMA2, deflate and bzip2 folders.
#test
{
    for name in ["7z/field-kit.7z", "7z/field-kit-copy.7z", "7z/field-kit-deflate.7z", "7z/field-kit-bzip2.7z"]
    {
        requireFieldKit(scopeTestFixturePath(name))
    }
}

// The synthetic machine code of the filter fixtures: 256 blocks with CALL and JMP operands.
func codeBytes()->Array!{u8}
{
    var result: Array!{u8}
    for k in 256
    {
        let block: [16] u8 = [0xE8, cast(u8, k), 0, 0, 0, 0x90, 0x90, 0x90, 0xE9, cast(u8, k ^ 0x55), 1, 0, 0, 0x55, 0x89, 0xE5]
        result.add(cast([..] const u8, block))
    }

    return result
}

// 7z filter chains (BCJ x86, ARM, delta) in front of LZMA2 give back the original bytes.
#test
{
    let code = codeBytes()
    for name in ["7z/code-bcj.7z", "7z/code-arm.7z", "7z/code-delta.7z"]
    {
        let path    = scopeTestFixturePath(name)
        let archive = expect Archive.Zip.load(path)
        Swag.require(archive.entries.count == 1 and archive.entries[0].path == "code.bin")
        let bytes = expect Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("code.bin"))
        Swag.require(Slice.equals(bytes.toSlice(), code.toSlice()))
    }
}

// xz blocks chain branch and delta filters and verify SHA-256, CRC-64 and CRC-32 checks.
#test
{
    let code = codeBytes()
    for name in ["xz/code-bcj-sha256.xz", "xz/code-delta-crc64.xz", "xz/code-arm.xz"]
    {
        let path    = scopeTestFixturePath(name)
        let archive = expect Archive.Zip.load(path)
        Swag.require(archive.entries.count == 1)
        let bytes = expect Archive.Zip.loadEntry(path, ref archive.entries[0])
        Swag.require(Slice.equals(bytes.toSlice(), code.toSlice()))
    }
}

// A wrong integrity check is reported instead of returning damaged bytes.
#test
{
    var packed = expect File.readAllBytes(scopeTestFixturePath("xz/code-delta-crc64.xz"))

    // The last byte of the block check sits before the 8-byte index and the 12-byte footer.
    packed[packed.count - 12 - 4 - 8 - 1] ^= 1
    let path = Testing.tempFilePath("scope-xz-check-", ".xz")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, packed.toSlice())
    var failure: Swag.Error
    let archive = catch Archive.Zip.load(path) into failure orelse {}
    if failure.value() == null
    {
        discard catch Archive.Zip.loadEntry(path, ref archive.entries[0]) into failure
    }

    Swag.require(failure.value() != null)
}

// ISO 9660 uses the Joliet names and strips version suffixes from the plain ones.
#test
{
    let path = scopeTestFixturePath("iso/field-kit.iso")
    requireFieldKit(path)
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.tryFindEntry("data")!.isDirectory)
    Swag.require(archive.tryFindEntry("data/observations.csv")!.modified.year == 2026)
}

// CAB stores or inflates its folders, carrying the deflate window across blocks.
#test
{
    requireFieldKit(scopeTestFixturePath("cab/field-kit.cab"))
    let path = scopeTestFixturePath("cab/field-kit-mszip.cab")
    requireFieldKit(path)
    let big = memberText(path, "data/big.txt")
    Swag.require(big.count == 90000 and Utf8.startsWith(big.toString(), "The quick brown fox"))
}

// CAB LZX: verbatim, aligned and uncompressed blocks across frames, with the E8 call translation.
#test
{
    let path    = scopeTestFixturePath("cab/field-kit-lzx.cab")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 3)
    let code = expect Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("bin/code.bin"))
    Swag.require(Slice.equals(code.toSlice(), codeBytes().toSlice()))
    let text = expect Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("data/mixed.txt"))
    var hash = 0x811C9DC5_u32
    for byte in text
    {
        hash = (hash ^ cast(u32, byte)) * 0x0100_0193
    }

    Swag.require(text.count == 49655 and hash == 0x286904AF)
}

// cpio (newc and odc) lists directories, files and symbolic links, and ISO Rock Ridge supplies names and links.
#test
{
    for name in ["cpio/field-kit-newc.cpio", "cpio/field-kit-odc.cpio", "iso/field-kit-rockridge.iso"]
    {
        let path = scopeTestFixturePath(name)
        requireFieldKit(path)
        let archive = expect Archive.Zip.load(path)
        let link    = unwrap archive.tryFindEntry("readme-link")
        Swag.require(link.isLink())
        Swag.require(expect Archive.Zip.loadLinkTarget(path, link) == "notes/README.txt")
        Swag.require(archive.tryFindEntry("notes/README.txt")!.unixModeKnown)
    }
}

// A 7z written by libarchive and a bare Zstandard file are read too.
#test
{
    requireFieldKit(scopeTestFixturePath("7z/field-kit-libarchive.7z"))
    let path    = scopeTestFixturePath("zst/field-note.txt.zst")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 1 and
                 archive.entries[0].path == "field-note.txt" and
                 archive.entries[0].codec == 0)
    Swag.require(Utf8.startsWith(memberText(path, "field-note.txt").toString(), "A single Zstandard frame"))
}

// RAR5 and RAR4 list their members and extract the stored ones.
#test
{
    requireFieldKit(scopeTestFixturePath("rar/field-kit.rar"))
    requireFieldKit(scopeTestFixturePath("rar/field-kit-v4.rar"))
}

// A compressed RAR member is listed, but extraction says the method is unsupported.
#test
{
    let path    = scopeTestFixturePath("rar/field-kit-packed.rar")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 3)
    Swag.require(Utf8.startsWith(memberText(path, "src/sensor.cpp").toString(), "int sensor()"))
    var failure: Swag.Error
    discard catch Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("notes/README.txt")) into failure
    Swag.require(failure.value() != null)
}

// The registry picks the archive viewer for every new container suffix.
#test
{
    let registry = createViewerPluginRegistry()
    for name in ["a.7z", "a.rar", "a.cab", "a.iso", "a.tar.bz2", "a.tbz2", "a.tar.xz", "a.txz", "a.cpio"]
    {
        let choices = registry.choices(name)
        Swag.require(choices.count and choices[0].key == "archive")
    }
}
