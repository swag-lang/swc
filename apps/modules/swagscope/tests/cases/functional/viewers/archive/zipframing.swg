#global private

using Core, Gui, Viewers

// A streaming Python ZipFile uses signed descriptors, with forced ZIP64 only in the local record
// when the small member's final sizes still fit in a classic central directory.
#test
{
    let source  = scopeTestFixturePath("zip/zip-stream-layouts.zip")
    let archive = expect Archive.Zip.load(source)
    let report  = expect archive.verify(source)
    Swag.require(archive.entries.count == 4 and report.verified == 4)
    for ref entry, index in archive.entries
    {
        let prefix = entry.method == 0 ? "stored" : "deflate"
        let width  = Utf8.endsWith(entry.path.toString(), "64.txt") ? "64" : "32"
        let line   = Format.toString("Scope % % streaming ZIP payload.\n", prefix, width)
        var expected: String
        for _ in 5
        {
            expected += line
        }

        let destination = Testing.tempFilePath("scope-stream-zip-", ".txt")
        defer discard catch File.delete(destination)
        var range: Archive.MemberRange
        expect Archive.Zip.extractEntry(source, entry, destination, sourceRange: ref range)
        Swag.require((expect File.readAllText(destination)) == expected)
        Swag.require(range.known and range.length == entry.compressedSize)
        Swag.require(range.offset == report.entries[index].range.offset)
    }
}

private func zipFramingU64(bytes: *Array!{u8}, value: u64)
{
    zipFixtureU32(bytes, cast #wrap (u32, value))
    zipFixtureU32(bytes, cast(u32, value >> 32))
}

private const DescriptorName = "reports\\café.txt"

// The unsigned CRC is intentionally the same word as the optional descriptor signature.
private const DescriptorPlain: [4] u8 = [0xAC, 0x0A, 0x7A, 0xD5]
private const DescriptorCrc = 0x08074B50_u32

func unsignedDescriptorFixture(wide: bool, keep: u64 = Swag.U64.Max, padding = false)->Array!{u8}
{
    const Flags = 0x0808_u16
    let method = padding ? 8_u16 : 0_u16
    var packedBytes: Array!{u8}
    if padding
    {
        var deflate: Compress.Deflate
        deflate.init(.Default, flags: .Zero)
        expect deflate.compress(ref packedBytes, DescriptorPlain)
        packedBytes.add(0xA5_u8)
    }
    else
    {
        packedBytes.add(DescriptorPlain)
    }

    let packed = cast(u32, packedBytes.count)
    var bytes: #returntype
    zipFixtureU32(ref bytes, 0x04034B50)
    zipFixtureU16(ref bytes, wide ? 45 : 20)
    zipFixtureU16(ref bytes, Flags)
    zipFixtureU16(ref bytes, method)
    zipFixtureU32(ref bytes, 0)     // Timestamps.
    zipFixtureU32(ref bytes, 0)     // CRC and sizes are deferred.
    zipFixtureU32(ref bytes, wide ? Swag.U32.Max : 0)
    zipFixtureU32(ref bytes, wide ? Swag.U32.Max : 0)
    zipFixtureU16(ref bytes, DescriptorName.count)
    zipFixtureU16(ref bytes, wide ? 20 : 0)
    bytes.add(cast([..] const u8, DescriptorName))
    if wide
    {
        zipFixtureU16(ref bytes, 1)
        zipFixtureU16(ref bytes, 16)
        zipFramingU64(ref bytes, 0)
        zipFramingU64(ref bytes, 0)
    }

    bytes.add(packedBytes.toSlice())
    var descriptor: Array!{u8}
    zipFixtureU32(ref descriptor, DescriptorCrc)
    if wide
    {
        zipFramingU64(ref descriptor, packed)
        zipFramingU64(ref descriptor, DescriptorPlain.count)
    }
    else
    {
        zipFixtureU32(ref descriptor, packed)
        zipFixtureU32(ref descriptor, DescriptorPlain.count)
    }

    bytes.add(descriptor.toSlice()[until Math.min(keep, descriptor.count)])
    let directory = bytes.count
    zipFixtureU32(ref bytes, 0x02014B50)
    zipFixtureU16(ref bytes, 0x033F)
    zipFixtureU16(ref bytes, 45)
    zipFixtureU16(ref bytes, Flags)
    zipFixtureU16(ref bytes, method)
    zipFixtureU32(ref bytes, 0)
    zipFixtureU32(ref bytes, DescriptorCrc)
    zipFixtureU32(ref bytes, wide ? Swag.U32.Max : packed)
    zipFixtureU32(ref bytes, wide ? Swag.U32.Max : DescriptorPlain.count)
    zipFixtureU16(ref bytes, DescriptorName.count)
    zipFixtureU16(ref bytes, wide ? 20 : 12)
    zipFixtureU16(ref bytes, 0)
    zipFixtureU16(ref bytes, 0)
    zipFixtureU16(ref bytes, 0)
    zipFixtureU32(ref bytes, 0)

    // In the classic case, only the local offset uses ZIP64. The descriptor still uses 32-bit sizes.
    zipFixtureU32(ref bytes, wide ? 0 : Swag.U32.Max)
    bytes.add(cast([..] const u8, DescriptorName))
    zipFixtureU16(ref bytes, 1)
    zipFixtureU16(ref bytes, wide ? 16 : 8)
    if wide
    {
        zipFramingU64(ref bytes, DescriptorPlain.count)
        zipFramingU64(ref bytes, packed)
    }
    else
    {
        zipFramingU64(ref bytes, 0)
    }

    let directorySize = bytes.count - directory
    zipFixtureU32(ref bytes, 0x06054B50)
    zipFixtureU16(ref bytes, 0)
    zipFixtureU16(ref bytes, 0)
    zipFixtureU16(ref bytes, 1)
    zipFixtureU16(ref bytes, 1)
    zipFixtureU32(ref bytes, cast(u32, directorySize))
    zipFixtureU32(ref bytes, cast(u32, directory))
    zipFixtureU16(ref bytes, 0)
    return bytes
}

// A signature-looking CRC can still begin an unsigned descriptor. The filename remains browsable.
#test
{
    for wide in [false, true]
    {
        let source = Testing.tempFilePath("scope-zip-unsigned-", ".zip")
        defer discard catch File.delete(source)
        var fixture = unsignedDescriptorFixture(wide)
        expect File.writeAllBytes(source, fixture.toSlice())
        let archive = expect Archive.Zip.load(source)
        let entry   = unwrap archive.tryFindEntry("reports/café.txt")
        let report  = expect archive.verify(source)
        let payload = expect Archive.Zip.loadEntry(source, entry)
        Swag.require(report.entries[0].state == .Verified and report.entries[0].range.length == DescriptorPlain.count)
        Swag.require(Slice.equals(payload.toSlice(), DescriptorPlain))
    }
}

struct FramingEdit
{
    offset: u64
    detail: string
    mask:   u8 = 1
}

// Contradictions in a local header or in the signed ZIP64 descriptor fail before preview or output.
#test
{
    let source  = scopeTestFixturePath("zip/zip-stream-layouts.zip")
    let archive = expect Archive.Zip.load(source)
    let member  = unwrap archive.tryFindEntry("stored-64.txt")
    var range: Archive.MemberRange
    discard expect Archive.Zip.loadEntry(source, member, sourceRange: ref range)
    let descriptor = range.offset + range.length
    let local      = member.localOffset
    let labels     = Archive.texts()
    let edits: [8] FramingEdit = [
        FramingEdit{offset: local + 6, detail: labels.err_LocalMethodFlags, mask: 8},
        FramingEdit{offset: local + 8, detail: labels.err_LocalMethodFlags, mask: 8},
        FramingEdit{offset: local + 14, detail: labels.err_LocalCrc},
        FramingEdit{offset: local + 30, detail: labels.err_LocalName},
        FramingEdit{offset: range.offset - 16, detail: labels.err_LocalSizes},
        FramingEdit{offset: descriptor + 4, detail: labels.err_DescriptorMismatch},
        FramingEdit{offset: descriptor + 8, detail: labels.err_DescriptorMismatch},
        FramingEdit{offset: descriptor + 20, detail: labels.err_DescriptorMismatch}]
    for change in edits
    {
        var bytes = expect File.readAllBytes(source)
        bytes[change.offset] ^= change.mask
        let bad = Testing.tempFilePath("scope-zip-record-conflict-", ".zip")
        defer discard catch File.delete(bad)
        expect File.writeAllBytes(bad, bytes.toSlice())
        let listed = expect Archive.Zip.load(bad)
        let entry  = unwrap listed.tryFindEntry("stored-64.txt")
        let tested = expect listed.verify(bad)
        Swag.require(tested.verified == 3 and tested.other == 1)
        for ref result in tested.entries where result.state != .Verified
        {
            Swag.require(result.state == .Damaged and not result.range.known)
        }

        var previewError: Swag.Error
        discard catch Archive.Zip.loadEntry(bad, entry) into previewError
        Swag.require(previewError.value() is Errors.InvalidFormatError)
        Swag.require(Errors.message(previewError.value()) == change.detail)

        let destination = Testing.tempFilePath("scope-zip-record-output-", ".txt")
        defer discard catch File.delete(destination)
        var extractError: Swag.Error
        catch Archive.Zip.extractEntry(bad, entry, destination) into extractError
        Swag.require(extractError.value() is Errors.InvalidFormatError and not File.exists(destination))
    }
}

// The central directory cannot supply bytes missing from a short data descriptor.
#test
{
    for keep in [0_u64, 8, 16]
    {
        let source = Testing.tempFilePath("scope-zip-short-descriptor-", ".zip")
        defer discard catch File.delete(source)
        let fixture = unsignedDescriptorFixture(true, keep)
        expect File.writeAllBytes(source, fixture.toSlice())
        let archive = expect Archive.Zip.load(source)
        let report  = expect archive.verify(source)
        Swag.require(report.entries[0].state == .Damaged)
        var failure: Swag.Error
        discard catch Archive.Zip.loadEntry(source, ref archive.entries[0]) into failure
        Swag.require(failure.value() is Errors.InvalidFormatError)
        Swag.require(Errors.message(failure.value()) == Archive.texts().err_DescriptorTruncated)
    }
}

// Matching descriptor lengths cannot hide extra bytes after the final Deflate block.
#test
{
    let source = Testing.tempFilePath("scope-zip-padded-deflate-", ".zip")
    defer discard catch File.delete(source)
    let fixture = unsignedDescriptorFixture(false, padding: true)
    expect File.writeAllBytes(source, fixture.toSlice())
    let archive = expect Archive.Zip.load(source)
    let report  = expect archive.verify(source)
    Swag.require(report.entries[0].state == .Damaged)
    var failure: Swag.Error
    discard catch Archive.Zip.loadEntry(source, ref archive.entries[0]) into failure
    Swag.require(failure.value() is Errors.InvalidFormatError)
    Swag.require(Errors.message(failure.value()) == Archive.texts().err_VerifyPackedSize)
}

// A ZIP64 member without bit 3 must supply exact local sizes, not deferred values.
#test
{
    let source  = scopeTestFixturePath("zip/zip64.zip")
    let archive = expect Archive.Zip.load(source)
    var range: Archive.MemberRange
    discard expect Archive.Zip.loadEntry(source, ref archive.entries[0], sourceRange: ref range)
    var bytes = expect File.readAllBytes(source)
    Memory.clear(ref bytes[range.offset - 16], 16)
    let bad = Testing.tempFilePath("scope-zip64-zero-sizes-", ".zip")
    defer discard catch File.delete(bad)
    expect File.writeAllBytes(bad, bytes.toSlice())
    let listed = expect Archive.Zip.load(bad)
    let report = expect listed.verify(bad)
    Swag.require(report.entries[0].state == .Damaged)
    var failure: Swag.Error
    discard catch Archive.Zip.loadEntry(bad, ref listed.entries[0]) into failure
    Swag.require(failure.value() is Errors.InvalidFormatError)
    Swag.require(Errors.message(failure.value()) == Archive.texts().err_LocalSizes)
}

// The listing shows the extended timestamp's UTC time in the local zone, and keeps the MS-DOS fields
// only when no such time is recorded.
#test
{
    // Two empty stored members, `a` with the extended time and `b` without. Both hold 2025-07-15 23:21:06.
    let dos:      [4] u8 = [0xA3, 0xBA, 0xEF, 0x5A]
    let extended: [9] u8 = [0x55, 0x54, 5, 0, 1, 0xD3, 0x44, 0x77, 0x68]
    var archive:   Array!{u8}
    var directory: Array!{u8}
    for name, index in ["a", "b"]
    {
        let offset = archive.count
        let extra  = index ? 0_u64 : cast(u64, extended.count)
        for value in [0x50_u8, 0x4B, 3, 4, 20, 0, 0, 0, 0, 0]
        {
            archive.add(value)
        }

        archive.add(dos)
        for _ in 12
        {
            archive.add(0_u8)
        }

        for value in [1_u8, 0, 0, 0]
        {
            archive.add(value)
        }

        archive.add(cast([..] const u8, name))
        for value in [0x50_u8, 0x4B, 1, 2, 20, 0, 20, 0, 0, 0, 0, 0]
        {
            directory.add(value)
        }

        directory.add(dos)
        for _ in 12
        {
            directory.add(0_u8)
        }

        for value in [1_u8, 0, cast(u8, extra), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        {
            directory.add(value)
        }

        zipFixtureU32(ref directory, cast(u32, offset))
        directory.add(cast([..] const u8, name))
        if extra
        {
            directory.add(extended)
        }
    }

    let directoryOffset = archive.count
    archive.add(directory.toSlice())
    for value in [0x50_u8, 0x4B, 5, 6, 0, 0, 0, 0, 2, 0, 2, 0]
    {
        archive.add(value)
    }

    zipFixtureU32(ref archive, cast(u32, directory.count))
    zipFixtureU32(ref archive, cast(u32, directoryOffset))
    archive.add(0_u8)
    archive.add(0_u8)

    let source = Testing.tempFilePath("scope-zip-time-", ".zip")
    defer discard catch File.delete(source)
    expect File.writeAllBytes(source, archive.toSlice())
    let listed = expect Archive.Zip.load(source)
    let utc: Time.DateTime = {2025, 7, 16, 6, 21, 7}
    Swag.require((unwrap listed.tryFindEntry("a")).modified == utc.toLocal())
    Swag.require((unwrap listed.tryFindEntry("b")).modified == Time.DateTime{2025, 7, 15, 23, 21, 6})
}
