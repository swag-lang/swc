#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const TrailerHeader         = 0xD1C43B2E80A5F697_u64
private const TrailerFooter         = 0x29BFCA045138DE76_u64
private const CompressedBufferMagic = 0xB7756362_u32
private const EditorBulkInTrailer   = 1 << 9
private const MaximumPayloadBytes   = 128 * 1024 * 1024_u64

// Reads one editor bulk payload by the ID stored in its owning export.
func readEditorPayload(package: *const Package, reader: *Archive, maximumSize = MaximumPayloadBytes, allowEmpty = false)->Array!{u8} fail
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

    if rawSize > maximumSize
    {
        let detail = Format.toString("The Unreal bulk payload has % bytes, above the % byte import limit.", rawSize, maximumSize)
        fail UnsupportedFormatError{Errors.mkString(detail)}
    }

    if flags & EditorBulkInTrailer
    {
        let payload = try findTrailerPayload(package.bytes(), identifier)
        return try decompressPayload(payload, rawSize)
    }

    // Earlier UE5 packages store the payload offset directly in the export.
    let offset = try reader.number!{u64}()
    let bytes  = package.bytes()
    if offset >= bytes.count
    {
        fail UnsupportedFormatError{"The Unreal bulk payload is stored outside this package."}
    }

    return try decompressPayload(bytes[offset to], rawSize)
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
    let entries = try header.count(262144)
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
    var reader = Archive{bytes: bytes}
    let header = try reader.read(64)
    if Math.readBigEndian!{u32}(header, 0) != CompressedBufferMagic
    {
        fail InvalidFormatError{"Invalid Unreal compressed buffer signature."}
    }

    let method = header[8]
    let stored = Math.readBigEndian!{u64}(header, 24)
    if Math.readBigEndian!{u64}(header, 16) != expectedSize or stored < 64 or stored > bytes.count
    {
        fail InvalidFormatError{"Invalid Unreal compressed buffer size."}
    }

    reader.bytes = bytes[until stored]
    var result: Array!{u8}
    if method == 0
    {
        if stored - 64 != expectedSize
        {
            fail InvalidFormatError{"Invalid size for an uncompressed Unreal payload."}
        }

        result.add(try reader.read(expectedSize))
        return #move result
    }

    if (method != 3 and method != 4) or header[11] > 28
    {
        fail UnsupportedFormatError{"Unsupported Unreal bulk compression method."}
    }

    let blockSize = 1_u64 << header[11]
    let count     = cast(u64, Math.readBigEndian!{u32}(header, 12))
    if count != (expectedSize + blockSize - 1) / blockSize or count > 32768
    {
        fail InvalidFormatError{"Invalid Unreal compression block count."}
    }

    let sizes = try reader.read(count * 4)
    result.resize(expectedSize)
    var library: NativeLibrary
    for index in count
    {
        if Swag.isCancelled()
        {
            fail Prism.ImportCancelledError{"Unreal import cancelled."}
        }

        let size    = cast(u64, Math.readBigEndian!{u32}(sizes, index * 4))
        let input   = try reader.read(size)
        let at      = index * blockSize
        let outSize = Math.min(blockSize, expectedSize - at)
        let output  = result.toSlice()[at until at + outSize]
        if size == outSize
        {
            Memory.copy(output.buffer, input.buffer, outSize)
        }
        else if size == 0 or size > outSize
        {
            fail InvalidFormatError{"Invalid Unreal compression block."}
        }
        else if method == 4
        {
            try Compress.Lz4.decompressInto(output, input)
        }
        else
        {
            // Editor packages normally contain independent Kraken blocks.
            // Keep the native decoder for other codecs and coding modes.
            if input.count >= 2 and input[1] == 6 and outSize <= 262144
            {
                catch
                {
                    try Compress.Kraken.decompressInto(output, input)
                    continue
                } as error
                {
                    if not (error is UnsupportedFormatError)
                    {
                        fail error
                    }
                }
            }

            if not library.isOpen()
            {
                library = #move try loadOodleLibrary()
            }

            try decompressOodle(ref library, input, output)
        }
    }

    if reader.offset != stored
    {
        fail InvalidFormatError{"Unexpected trailing bytes in an Unreal compressed buffer."}
    }

    return #move result
}

private func loadOodleLibrary()->NativeLibrary fail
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

private func decompressOodle(library: *const NativeLibrary, input: [..] const u8, output: [..] u8) fail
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

func readLegacyPayload(package: *const Package, reader: *Archive, maximumSize = MaximumPayloadBytes, elementSize = 1_u64)->Array!{u8} fail
{
    let flags = try reader.number!{u32}()
    let wide  = (flags & (1 << 13)) != 0
    let count = wide ? try reader.number!{u64}() : cast(u64, try reader.number!{u32}())
    let disk  = wide ? try reader.number!{u64}() : cast(u64, try reader.number!{u32}())
    var start = try reader.number!{u64}()
    if not count or not elementSize or count > maximumSize / elementSize
    {
        fail UnsupportedFormatError{"Unsupported legacy Unreal bulk payload."}
    }

    let size = count * elementSize
    if flags & (1 << 15)
    {
        try reader.skip(2)
    }

    var payload: [..] const u8 = []
    var sidecar: File.MappedRegion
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
        let path = Path.combine(folder, Format.toString("%.ubulk", stem))
        var file = try File.MappedFile.open(path, share: .Read | .Delete)
        sidecar = try file.map(start, disk)
        payload = sidecar.bytes()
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
        payload = try storage.read(disk)
    }
    else
    {
        payload = try reader.read(disk)
    }

    var result: Array!{u8}
    if not (flags & 2)
    {
        if size != disk
        {
            fail InvalidFormatError{"Invalid legacy Unreal bulk size."}
        }

        result.add(payload)
        return #move result
    }

    var stream = Archive{bytes: payload}
    if (try stream.number!{u64}()) != PackageSignature
    {
        fail InvalidFormatError{"Invalid legacy Unreal compression signature."}
    }

    let chunk = try stream.number!{u64}()
    discard try stream.number!{u64}()     // Total bytes on disk.
    let outputSize = try stream.number!{u64}()
    if not chunk or chunk > MaximumPayloadBytes or outputSize != size
    {
        fail InvalidFormatError{"Invalid legacy Unreal compression size."}
    }

    let chunks = (size + chunk - 1) / chunk
    if chunks > 32768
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
