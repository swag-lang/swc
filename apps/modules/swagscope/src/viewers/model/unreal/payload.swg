#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const TrailerHeader         = 0xD1C43B2E80A5F697_u64
private const TrailerFooter         = 0x29BFCA045138DE76_u64
const CompressedBufferMagic = 0xB7756362_u32
private const EditorBulkInTrailer   = 1 << 9

// How the bytes of a bulk payload are stored.
enum PayloadStorage: u8
{
    Plain
    Blocks     // An Unreal compressed buffer.
    ZLib       // The chunk table of older packages.
}

// Where a bulk payload lies, so that it can be read when it is needed.
struct PayloadLocation
{
    path:    String     // Empty when the package was opened from memory.
    offset:  u64
    size:    u64
    rawSize: u64
    storage: PayloadStorage
}

// Reads one editor bulk payload by the ID stored in its owning export.
func readEditorPayload(package: *const Package, reader: *Archive, allowEmpty = false)->Array!{u8} fail
    => try readPayload(package, try locateEditorPayload(package, reader, allowEmpty))

// Finds an editor bulk payload without decoding it. An allowed empty payload has no raw bytes.
func locateEditorPayload(package: *const Package, reader: *Archive, allowEmpty = false)->PayloadLocation fail
{
    let flags = try reader.number!{u32}()
    try reader.skip(16)     // Bulk data ID.
    let identifier = try reader.read(20)
    let rawSize    = try reader.number!{u64}()
    if not rawSize
    {
        if allowEmpty
        {
            return {}
        }

        fail UnsupportedFormatError{"This Unreal bulk export has no payload bytes."}
    }

    let bytes  = package.bytes()
    var stored: [..] const u8 = []
    if flags & EditorBulkInTrailer
    {
        stored = try findTrailerPayload(bytes, identifier)
    }
    else
    {
        // Earlier UE5 packages store the payload offset directly in the export.
        let offset = try reader.number!{u64}()
        if offset >= bytes.count
        {
            fail UnsupportedFormatError{"The Unreal bulk payload is stored outside this package."}
        }

        stored = bytes[offset to]
    }

    // The compressed buffer records its own size.
    var header = Archive{bytes: stored}
    let size = Math.readBigEndian!{u64}(try header.read(64), 24)
    if size < 64 or size > stored.count
    {
        fail InvalidFormatError{"Invalid Unreal compressed buffer size."}
    }

    return {path: package.path, offset: package.offsetOf(stored), size: size, rawSize: rawSize, storage: .Blocks}
}

// Reads the payload at `location`, which `package` or a file beside it holds.
func readPayload(package: *const Package, location: PayloadLocation)->Array!{u8} fail
{
    if not location.rawSize
    {
        return {}
    }

    var sidecar: File.MappedRegion
    var stored:  [..] const u8 = []
    if location.path == package.path
    {
        var archive = Archive{bytes: package.bytes(), offset: location.offset}
        stored = try archive.read(location.size)
    }
    else
    {
        var file = try File.MappedFile.open(location.path, share: .Read | .Delete)
        sidecar = try file.map(location.offset, location.size)
        stored  = sidecar.bytes()
    }

    return try decodePayload(stored, location.storage, location.rawSize)
}

// Decodes the stored bytes of a payload.
func decodePayload(stored: [..] const u8, storage: PayloadStorage, rawSize: u64)->Array!{u8} fail
{
    switch #complete storage
    {
    case .Blocks: return try decompressPayload(stored, rawSize)
    case .ZLib:   return try inflateLegacyPayload(stored, rawSize)
    case .Plain:
        if stored.count != rawSize
        {
            fail InvalidFormatError{"Invalid legacy Unreal bulk size."}
        }

        var result: Array!{u8}
        result.add(stored)
        return #move result
    }
}

private func findTrailerPayload(bytes, identifier: [..] const u8)->[..] const u8 fail
{
    if bytes.count < 48
    {
        fail InvalidFormatError{"Truncated Unreal package trailer."}
    }

    var footer = Archive{bytes: bytes, offset: bytes.count - 20}
    if (try footer.number!{u64}()) != TrailerFooter
    {
        fail InvalidFormatError{"Missing Unreal package trailer."}
    }

    let length = try footer.number!{u64}()
    if length < 48 or length > bytes.count
    {
        fail InvalidFormatError{"Invalid Unreal package trailer length."}
    }

    let start  = bytes.count - length
    var header = Archive{bytes: bytes, offset: start}
    if (try header.number!{u64}()) != TrailerHeader
    {
        fail InvalidFormatError{"Invalid Unreal package trailer signature."}
    }

    let version     = try header.number!{u32}()
    let headerSize  = try header.number!{u32}()
    let payloadSize = try header.number!{u64}()
    if version < 1 or
       headerSize < 28 or
       headerSize > length - 20 or
       payloadSize > length - 20 - headerSize
    {
        fail UnsupportedFormatError{"Unsupported Unreal package trailer layout."}
    }

    let tableEnd = start + headerSize
    header.bytes = bytes[until tableEnd]
    let entries = try header.elements()
    for _ in entries
    {
        let hash   = try header.read(20)
        let offset = try header.number!{u64}()
        let size   = try header.number!{u64}()
        try header.skip(8)     // Raw size.
        if version >= 2
        {
            try header.skip(4)     // Payload and filter flags.
        }

        let access = try header.number!{u8}()
        if not Slice.equals(hash, identifier)
        {
            continue
        }

        if access != 0
        {
            fail UnsupportedFormatError{"The Unreal bulk payload is referenced outside its package."}
        }

        if offset > payloadSize or size > payloadSize - offset
        {
            fail InvalidFormatError{"Invalid Unreal bulk payload range."}
        }

        let at = tableEnd + offset
        return bytes[at until at + size]
    }

    fail InvalidFormatError{"The Unreal bulk payload ID is missing from its package."}
}

private func decompressPayload(bytes: [..] const u8, expectedSize: u64)->Array!{u8} fail
{
    var reader = try PayloadReader.open(bytes, expectedSize)
    return try reader.readAll()
}

func loadOodleLibrary()->NativeLibrary fail
{
    let configured = Env.variable("SWAGSCOPE_OODLE_LIBRARY")
    let directory  = Path.directoryName(Env.executablePath()) orelse "."
    let name       = #os == Swag.TargetOs.Windows ? "oo2core_9_win64.dll" : "liboo2corelinux64.so.9"
    let path       = configured.isEmpty() ? Path.combine(directory, name) : configured
    return catch NativeLibrary.load(try Path.absolute(path))
    {
        fail UnsupportedFormatError{"This Unreal payload requires the native Oodle decoder beside SwagScope."}
    }
}

#[Swag.CallingConvention(.C)]
private alias OodleDecompress = func([*] const u8, s64, [*] u8, s64, s32, s32, s32,
                                     maybe *void, s64, maybe *void, maybe *void, maybe *void, s64, s32)->s64

func decompressOodle(library: *const NativeLibrary, input: [..] const u8, output: [..] u8) fail
{
    let decompress = library.load!{OodleDecompress}("OodleLZ_Decompress")
    if not decompress
    {
        fail UnsupportedFormatError{"The native Oodle decoder has no OodleLZ_Decompress entry point."}
    }

    // Ask the decoder for fuzz-safe processing. No callbacks or output history are shared.
    let decoded = decompress(input.buffer,
                             cast(s64, input.count),
                             output.buffer,
                             cast(s64, output.count),
                             1,
                             0,
                             0,
                             null,
                             0,
                             null,
                             null,
                             null,
                             0,
                             3)
    if decoded != cast(s64, output.count)
    {
        fail InvalidFormatError{"Oodle could not decode the Unreal payload."}
    }
}

func readLegacyPayload(package: *const Package, reader: *Archive, elementSize = 1_u64)->Array!{u8} fail
    => try readPayload(package, try locateLegacyPayload(package, reader, elementSize))

// Finds the bulk payload of a package from before the editor payload trailer.
func locateLegacyPayload(package: *const Package, reader: *Archive, elementSize = 1_u64)->PayloadLocation fail
{
    let flags = try reader.number!{u32}()
    let wide  = (flags & (1 << 13)) != 0
    let count = wide ? try reader.number!{u64}() : cast(u64, try reader.number!{u32}())
    let disk  = wide ? try reader.number!{u64}() : cast(u64, try reader.number!{u32}())
    var start = try reader.number!{u64}()
    if not count or not elementSize or count > Swag.U64.Max / elementSize
    {
        fail UnsupportedFormatError{"Unsupported legacy Unreal bulk payload."}
    }

    let size = count * elementSize
    if flags & (1 << 15)
    {
        try reader.skip(2)
    }

    var result = PayloadLocation{path: package.path, size: disk, rawSize: size, storage: flags & 2 ? .ZLib : .Plain}
    if flags & (1 << 8)
    {
        // Only a direct offset into an adjacent, ordinary .ubulk is unambiguous.
        // Optional, memory-mapped and container payloads have other layouts.
        if not (flags & 1) or not (flags & (1 << 16)) or flags & ((1 << 11) | (1 << 12)) or package.path.isEmpty()
        {
            fail UnsupportedFormatError{"Unsupported external Unreal bulk layout."}
        }

        let folder = Path.directoryName(package.path) orelse "."
        let stem = Path.fileNameWithoutExtension(package.path) orelse ""
        result.path   = Path.combine(folder, Format.toString("%.ubulk", stem))
        result.offset = start
    }
    else if flags & 1
    {
        let bytes = package.bytes()
        if not (flags & (1 << 16))
        {
            if package.bulkStart > bytes.count or start > bytes.count - package.bulkStart
            {
                fail InvalidFormatError{"Invalid legacy Unreal bulk offset."}
            }

            start += package.bulkStart
        }

        var storage = Archive{bytes: bytes, offset: start}
        result.offset = package.offsetOf(try storage.read(disk))
    }
    else
    {
        result.offset = package.offsetOf(try reader.read(disk))
    }

    return #move result
}

private func inflateLegacyPayload(payload: [..] const u8, size: u64)->Array!{u8} fail
{
    var result: Array!{u8}
    var stream = Archive{bytes: payload}
    if (try stream.number!{u64}()) != PackageSignature
    {
        fail InvalidFormatError{"Invalid legacy Unreal compression signature."}
    }

    let chunk = try stream.number!{u64}()
    discard try stream.number!{u64}()     // Total bytes on disk.
    let outputSize = try stream.number!{u64}()
    if not chunk or outputSize != size
    {
        fail InvalidFormatError{"Invalid legacy Unreal compression size."}
    }

    // Every chunk has an entry in the table, so the stored bytes bound their number.
    let chunks = (size - 1) / chunk + 1
    if chunks > payload.count / 16
    {
        fail InvalidFormatError{"Too many legacy Unreal compression chunks."}
    }

    var table = Archive{bytes: try stream.read(chunks * 16)}
    var zlib: Compress.ZLib
    for _ in chunks
    {
        let stored = try table.number!{u64}()
        let raw    = try table.number!{u64}()
        if raw > size - result.count
        {
            fail InvalidFormatError{"Invalid legacy Unreal compression chunk size."}
        }

        let part = try zlib.decompress(try stream.read(stored), raw)
        if part.count != raw
        {
            fail InvalidFormatError{"Truncated legacy Unreal compression chunk."}
        }

        result.add(part.toSlice())
    }

    if result.count != size
    {
        fail InvalidFormatError{"Truncated legacy Unreal mesh."}
    }

    return #move result
}
