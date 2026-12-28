//! Format: Limited Error Raster Compression (LERC) decoder component.
//! Supported: Lerc2 blobs of versions 1 to 6, with 8-, 16- and 32-bit integers, 32- and 64-bit floating point, several values per pixel, and validity masks.
//! Not supported: The first generation of LERC ("CntZImage") and blobs that reuse the mask of a previous one.
//! Role: This file reads the header, the mask and the tiles of a blob.
//
#global #[Swag.StrictSafety]
#global namespace Lerc

using Core, Core.Errors

// Type of the stored values, with its number in the header.
enum SampleType: s32
{
    S8  = 0
    U8  = 1
    S16 = 2
    U16 = 3
    S32 = 4
    U32 = 5
    F32 = 6
    F64 = 7
}

private const SampleTypes: [8] SampleType = [.S8, .U8, .S16, .U16, .S32, .U32, .F32, .F64]

// Decoded blob.
struct Raster
{
    samples: Array!{u8}     // Interleaved values; zero where a pixel is missing.
    valid:   Array!{u8}     // One byte per pixel, zero when it is missing. Empty when all are present.
    depth:   u64            // Values per pixel.
}

private const MaxTileSide = 32

private struct Header
{
    version:    u32
    width:      u64
    height:     u64
    depth:      u64
    validCount: u64
    tileSide:   u64
    type:       SampleType
    step:       f64     // Distance between two quantized values.
    minimum:    f64
    maximum:    f64
}

private func checksum(bytes: [..] const u8)->u32
{
    const PairsBeforeOverflow = 359_u64
    var low, high = 0xFFFF_u32
    var at        = 0_u64
    while at + 1 < bytes.count
    {
        for _ in Math.min(PairsBeforeOverflow, (bytes.count - at) / 2)
        {
            low  += (cast(u32, bytes[at]) << 8) + bytes[at + 1]
            high += low
            at   += 2
        }

        low  = (low & 0xFFFF) + (low >> 16)
        high = (high & 0xFFFF) + (high >> 16)
    }

    if at < bytes.count
    {
        low  += cast(u32, bytes[at]) << 8
        high += low
    }

    low  = (low & 0xFFFF) + (low >> 16)
    high = (high & 0xFFFF) + (high >> 16)
    return (high << 16) | low
}

private func readHeader(reader: *Reader)->Header fail
{
    const Key           = "Lerc2 "
    const LastVersion   = 6
    const ChecksumStart = 14_u64
    const ExactInteger  = 0.5
    if not Slice.equals(try reader.take(Key.count), cast([..] const u8, Key))
    {
        fail InvalidFormatError{"invalid LERC signature"}
    }

    var result: Header
    result.version = try reader.read!{u32}()
    if not result.version or result.version > LastVersion
    {
        fail UnsupportedFormatError{"LERC version is not supported"}
    }

    let expected = result.version >= 3 ? try reader.read!{u32}() : 0_u32
    let height   = try reader.read!{s32}()
    let width    = try reader.read!{s32}()
    let depth    = result.version >= 4 ? try reader.read!{s32}() : 1
    let valid    = try reader.read!{s32}()
    let tileSide = try reader.read!{s32}()
    let size     = try reader.read!{s32}()
    let type     = try reader.read!{s32}()
    if result.version >= 6
    {
        // Number of blobs that follow, and flags about the missing value.
        discard try reader.read!{u64}()
    }

    let tolerance = try reader.read!{f64}()
    result.minimum = try reader.read!{f64}()
    result.maximum = try reader.read!{f64}()
    if result.version >= 6
    {
        discard try reader.take(16)
    }

    if width <= 0 or
       height <= 0 or
       depth <= 0 or
       valid < 0 or
       cast(s64, valid) > cast(s64, width) * height or
       tileSide <= 0 or
       tileSide > MaxTileSide or
       size <= 0 or
       cast(u64, size) < reader.at or
       cast(u64, size) > reader.bytes.count or
       type < 0 or
       type > cast(s32, SampleType.F64)
    {
        fail InvalidFormatError{"LERC header is invalid"}
    }

    reader.bytes = reader.bytes[until cast(u64, size)]
    if result.version >= 3 and checksum(reader.bytes[ChecksumStart until ]) != expected
    {
        fail InvalidFormatError{"LERC checksum does not match"}
    }

    result.width      = cast(u64, width)
    result.height     = cast(u64, height)
    result.depth      = cast(u64, depth)
    result.validCount = cast(u64, valid)
    result.tileSide   = cast(u64, tileSide)
    result.type       = SampleTypes[type]
    result.step       = 2 * tolerance
    return result
}

// Expands the run-length coded mask to one byte per pixel.
private func readMask(reader: *Reader, header: Header, valid: *Array!{u8}) fail
{
    let pixels = header.width * header.height
    let size   = try reader.read!{s32}()
    if not header.validCount or header.validCount == pixels
    {
        if size
        {
            fail InvalidFormatError{"LERC mask is not expected"}
        }

        return
    }

    if size <= 0
    {
        fail UnsupportedFormatError{"LERC blob depends on the mask of another blob"}
    }

    const EndOfRuns = -32768_s16
    var source    = Reader{try reader.take(cast(u64, size)), 0}
    var bits: Array!{u8}
    let byteCount = (pixels + 7) / 8
    bits.reserve(byteCount)
    for
    {
        let run = try source.read!{s16}()
        if run == EndOfRuns
        {
            break
        }

        let count = cast(u64, Math.abs(cast(s32, run)))
        if count > byteCount - bits.count
        {
            fail InvalidFormatError{"LERC mask is too long"}
        }

        if run > 0
        {
            bits.add(try source.take(count))
        }
        else
        {
            let value = try source.read!{u8}()
            for _ in count
            {
                bits.add(value)
            }
        }
    }

    if bits.count != byteCount
    {
        fail InvalidFormatError{"LERC mask is incomplete"}
    }

    valid.resize(pixels)
    let output = valid.toSlice()
    var total  = 0_u64
    for i in pixels
    {
        let present = (bits[i / 8] >> cast(u32, 7 - i % 8)) & 1
        output[i] = present
        total     += present
    }

    if total != header.validCount
    {
        fail InvalidFormatError{"LERC mask does not match its pixel count"}
    }
}

// Converts a restored value like the encoder expects. Damaged data can leave the range of `T`.
#[Swag.Inline]
private func toSample!{T}(value, minimum, maximum: f64)->T
{
    #static if #typeof(T) == f64
    {
        return value
    }
    else if #typeof(T) == f32
    {
        return cast(f32, value)
    }
    else
    {
        return value > minimum ? cast(T, Math.min(value, maximum)) : cast(T, minimum)
    }
}

// Decoding state of one blob with values of type `T`.
private struct Blob!{T}
{
    header: Header
    reader: Reader

    #[Swag.View]
    samples: [..] u8     // Bytes of the values, interleaved.

    #[Swag.View]
    valid: [..] const u8     // One byte per pixel, zero when it is missing. Empty when all are present.

    highs:  Array!{T}     // Largest value of each depth, for versions that store them.
    low:    f64
    high:   f64
    values: [MaxPackedValues] u32     // Packed values of the current tile.
}

private impl Blob
{
    #[Swag.Inline]
    mtd const isValid(pixel: u64)->bool => not .valid.count or .valid[pixel] != 0

    #[Swag.Inline]
    mtd const sampleAt(index: u64)->T
    {
        return Slice.loadAt!{T}(.samples, index * #sizeof(T))
    }

    #[Swag.Inline]
    mtd const setSampleAt(index: u64, value: T)
    {
        Slice.storeAt(.samples, index * #sizeof(T), value)
    }

    mtd decode() fail
        where ends .highs
    {
        let header = ref .header
        let depth  = header.depth
        if not header.validCount
        {
            return
        }

        var lows: Array!{T}
        lows.resize(depth)
        for i in depth
        {
            lows[i] = toSample!{T}(header.minimum, .low, .high)
        }

        if header.minimum == header.maximum
        {
            .fill(lows.toSlice())
            return
        }

        if header.version >= 4
        {
            var highs: Array!{T}
            highs.resize(depth)
            Slice.copy(Slice.asMutableBytes(lows.toSlice()), try .reader.take(depth * #sizeof(T)))
            Slice.copy(Slice.asMutableBytes(highs.toSlice()), try .reader.take(depth * #sizeof(T)))
            if Slice.equals(lows.toSlice(), highs.toSlice())
            {
                .fill(lows.toSlice())
                return
            }

            if depth > 1
            {
                .highs = #move highs
            }
        }

        if try .reader.read!{u8}()
        {
            try .readRaw()
            return
        }

        const Tiles       = 0
        const Differences = 1
        const Symbols     = 2
        const Lossless    = 3
        let version    = header.version
        let huffman    = #sizeof(T) == 1 and version >= 2 and header.step == 1
        let floating   = #typeof(T) == f32 or #typeof(T) == f64
        let floatCodes = floating and version >= 6 and header.step == 0
        let coding     = huffman or floatCodes ? try .reader.read!{u8}() : 0_u8
        switch coding
        {
        case Tiles:                     try .readTiles()
        case Differences where huffman: try .readSymbols(true)
        case Symbols where huffman and version >= 4: try .readSymbols(false)
        case Lossless where floatCodes: try .readLossless()
        default:                        fail InvalidFormatError{"LERC value coding is invalid"}
        }
    }

    mtd const fill(values: [..] const T)
    {
        let bytes = Slice.asBytes(values)
        for pixel in .header.width * .header.height where .isValid(pixel)
        {
            Slice.copy(.samples[pixel * bytes.count until (pixel + 1) * bytes.count], bytes)
        }
    }

    mtd readRaw() fail
    {
        let bytes  = .header.depth * #sizeof(T)
        var source = try .reader.take(.header.validCount * bytes)
        for pixel in .header.width * .header.height where .isValid(pixel)
        {
            Slice.copy(.samples[pixel * bytes until (pixel + 1) * bytes], source[until bytes])
            source = source[bytes to]
        }
    }

    mtd readLossless() fail
    {
        #static if #typeof(T) == f32 or #typeof(T) == f64
        {
            let header = ref .header
            let pixels = header.width * header.height
            var values: Array!{T}
            values.resize(header.depth * pixels)
            if header.depth == 1
            {
                try readFloats(ref .reader, values.toSlice(), header.width, header.height)
            }
            else
            {
                try readFloats(ref .reader, values.toSlice(), header.depth, pixels)
            }

            Slice.copy(.samples[until values.count * #sizeof(T)], Slice.asBytes(values.toSlice()))
        }
    }

    // Reads bytes coded one by one, or as differences with the value on the left or above.
    mtd readSymbols(differences: bool) fail
    {
        #static if #sizeof(T) == 1
        {
            let header  = ref .header
            let depth   = header.depth
            let width   = header.width
            let samples = .samples
            let offset  = #typeof(T) == s8 ? 128_u8 : 0_u8
            let count   = header.validCount * depth
            var codes: Codebook
            try codes.read(ref .reader, header.version)
            var decoded: Array!{u8}
            decoded.resize(count)
            try codes.decode(ref .reader, decoded.toSlice())
            let symbols = decoded.toSlice()
            var next    = 0_u64
            if not differences
            {
                for pixel in width * header.height where .isValid(pixel)
                {
                    let values = symbols[next until next + depth]
                    let target = samples[pixel * depth until (pixel + 1) * depth]
                    for i in depth
                    {
                        target[i] = values[i] - #wrap offset
                    }

                    next += depth
                }

                return
            }

            for plane in depth
            {
                var previous = 0_u8
                for y in header.height
                {
                    for x in width
                    {
                        let pixel = y * width + x
                        if not .isValid(pixel)
                        {
                            continue
                        }

                        let above     = y and not (x and .isValid(pixel - 1)) and .isValid(pixel - width)
                        let predictor = above ? samples[(pixel - width) * depth + plane] : previous
                        previous = (symbols[next] - #wrap offset) + #wrap predictor
                        samples[pixel * depth + plane] = previous
                        next     += 1
                    }
                }
            }
        }
    }

    mtd readTiles() fail
    {
        let header = ref .header
        let side   = header.tileSide
        var top    = 0_u64
        while top < header.height
        {
            var left = 0_u64
            while left < header.width
            {
                for plane in header.depth
                {
                    try .readTile(left, top, Math.min(side, header.width - left), Math.min(side, header.height - top), plane)
                }

                left += side
            }

            top += side
        }
    }

    // Reads the base value of a tile, stored in the smallest type that holds it.
    mtd readBase(difference: bool, reduction: u32)->f64 fail
    {
        let type = difference and .header.type < SampleType.F32 ? SampleType.S32 : .header.type
        var code = cast(s32, type)
        let by   = cast(s32, reduction)
        switch type
        {
        case .S16, .S32: code -= by
        case .U16, .U32: code -= 2 * by
        case .F32:       code = by == 0 ? code : (by == 1 ? cast(s32, SampleType.S16) : cast(s32, SampleType.U8))
        case .F64:       code = by == 0 ? code : code - 2 * by + 1
        case .S8, .U8:   break
        }

        if code < 0
        {
            fail InvalidFormatError{"LERC tile base has an invalid type"}
        }

        switch #complete SampleTypes[code]
        {
        case .S8:  return cast(f64, try .reader.read!{s8}())
        case .U8:  return cast(f64, try .reader.read!{u8}())
        case .S16: return cast(f64, try .reader.read!{s16}())
        case .U16: return cast(f64, try .reader.read!{u16}())
        case .S32: return cast(f64, try .reader.read!{s32}())
        case .U32: return cast(f64, try .reader.read!{u32}())
        case .F32: return cast(f64, try .reader.read!{f32}())
        case .F64: return try .reader.read!{f64}()
        }
    }

    // Writes a tile without missing pixels.
    mtd const writeFullTile(origin, width, height: u64, values: [..] const u32, base, maximum: f64, difference: bool)
    {
        let depth  = .header.depth
        let stride = .header.width * depth
        let step   = .header.step
        let low    = .low
        let high   = .high
        for y in height
        {
            let source = values[y * width until (y + 1) * width]
            let first  = origin + y * stride
            if difference
            {
                for x in width
                {
                    let target = first + x * depth
                    let value  = base + cast(f64, source[x]) * step + cast(f64, .sampleAt(target - 1))
                    .setSampleAt(target, toSample!{T}(Math.min(value, maximum), low, high))
                }
            }
            else if depth == 1
            {
                let row = .samples[first * #sizeof(T) until (first + width) * #sizeof(T)]
                for x in width
                {
                    Slice.storeAt(row, x * #sizeof(T), toSample!{T}(Math.min(base + cast(f64, source[x]) * step, maximum), low, high))
                }
            }
            else
            {
                for x in width
                {
                    .setSampleAt(first + x * depth, toSample!{T}(Math.min(base + cast(f64, source[x]) * step, maximum), low, high))
                }
            }
        }
    }

    mtd readTile(left, top, width, height, plane: u64) fail
    {
        const Raw      = 0
        const Packed   = 1
        const Zero     = 2
        const Constant = 3
        let version    = .header.version
        let flags      = cast(u32, try .reader.read!{u8}())
        let difference = version >= 5 and (flags & 4) != 0
        let pattern    = version >= 5 ? 14_u32 : 15_u32
        if ((flags >> 2) & pattern) != (cast(u32, left >> 3) & pattern) or (difference and not plane)
        {
            fail InvalidFormatError{"LERC tile marker is invalid"}
        }

        let depth  = .header.depth
        let origin = top * .header.width + left
        let coding = flags & 3
        var count  = 0_u64
        var base   = 0.0_f64
        switch coding
        {
        case Raw:
            if difference
            {
                fail InvalidFormatError{"LERC tile marker is invalid"}
            }

            for y in height
            {
                let row = origin + y * .header.width
                for pixel in row until row + width where .isValid(pixel)
                {
                    .setSampleAt(pixel * depth + plane, try .reader.read!{T}())
                }
            }

            return

        case Packed:
            base  = try .readBase(difference, flags >> 6)
            count = try .reader.readPacked(.values[until width * height], version)

        case Constant:
            base = try .readBase(difference, flags >> 6)

        case Zero:
            break
        }

        let maximum = .highs.count ? cast(f64, .highs[plane]) : .header.maximum
        let step    = .header.step
        if coding == Packed and not .valid.count and count == width * height
        {
            .writeFullTile(origin * depth + plane, width, height, .values[until width * height], base, maximum, difference)
            return
        }

        var next = 0_u64
        for y in height
        {
            let row = origin + y * .header.width
            for pixel in row until row + width where .isValid(pixel)
            {
                let target = pixel * depth + plane
                var value  = base
                if coding == Packed
                {
                    if next == count
                    {
                        fail InvalidFormatError{"LERC tile has too few values"}
                    }

                    value += cast(f64, .values[next]) * step
                    next  += 1
                }

                if difference
                {
                    value += cast(f64, .sampleAt(target - 1))
                }

                // Rounding can take the last quantized value past the real maximum.
                let limited = coding == Packed or (difference and coding == Constant)
                .setSampleAt(target, toSample!{T}(limited ? Math.min(value, maximum) : value, .low, .high))
            }
        }
    }
}

private func decodeBlob!{T}(header: Header, reader: Reader, result: *Raster, low, high: f64) fail
{
    var blob = Blob!{T}{header: header, reader: reader, samples: result.samples.toSlice(), valid: result.valid.toSlice(), low: low, high: high}
    try blob.decode()
}

// Decodes one blob that must have the given size and value type, and between one and `maxDepth`
// values per pixel.
func decode(source: [..] const u8, width, height, maxDepth: u64, type: SampleType)->Raster fail
{
    var reader = Reader{source, 0}
    let header = try readHeader(ref reader)
    if header.width != width or
       header.height != height or
       header.depth > maxDepth or
       header.type != type
    {
        fail InvalidFormatError{"LERC blob does not match its image"}
    }

    var result: Raster
    result.depth = header.depth
    try readMask(ref reader, header, ref result.valid)

    const SampleBytes: [8] u64 = [1, 1, 2, 2, 4, 4, 4, 8]
    let byteCount = width * height * header.depth * SampleBytes[cast(u64, type)]
    result.samples.resize(byteCount)
    if not header.validCount
    {
        result.valid.resize(width * height)
        return result
    }

    let output = ref result
    switch #complete type
    {
    case .S8:  try decodeBlob!{s8}(header, reader, output, cast(f64, Swag.S8.Min), cast(f64, Swag.S8.Max))
    case .U8:  try decodeBlob!{u8}(header, reader, output, 0, cast(f64, Swag.U8.Max))
    case .S16: try decodeBlob!{s16}(header, reader, output, cast(f64, Swag.S16.Min), cast(f64, Swag.S16.Max))
    case .U16: try decodeBlob!{u16}(header, reader, output, 0, cast(f64, Swag.U16.Max))
    case .S32: try decodeBlob!{s32}(header, reader, output, cast(f64, Swag.S32.Min), cast(f64, Swag.S32.Max))
    case .U32: try decodeBlob!{u32}(header, reader, output, 0, cast(f64, Swag.U32.Max))
    case .F32: try decodeBlob!{f32}(header, reader, output, 0, 0)
    case .F64: try decodeBlob!{f64}(header, reader, output, 0, 0)
    }

    return result
}
