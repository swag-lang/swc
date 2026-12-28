//! Compresses the scanline blocks of OpenEXR files.
//! Every method starts from a block whose rows interleave the channels, as in uncompressed files.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

// Method applied to the samples of an OpenEXR file.
public enum Compression
{
    None          // Store every sample as it is; the fastest choice.
    Rle           // Lossless run-length encoding of each row, for flat images.
    Zips          // Lossless Deflate encoding of each row.
    Zip           // Lossless Deflate encoding of 16 rows together.
    Piz           // Lossless wavelet encoding of 32 rows, well suited to photographic noise.
    Pxr24         // Deflate encoding that rounds full floats to 24 bits and keeps half floats exact.
    B44           // Fixed-rate encoding of half floats at 2.3 to 1, with a small loss. Full floats are stored.
    B44A          // Like `B44`, with a shorter form for flat areas.
    Dwaa          // Lossy cosine transform of color channels in blocks of 32 rows. Other channels stay exact.
    Dwab          // Like `Dwaa`, in blocks of 256 rows, which pack tighter and read slower.
    Zstd = 13     // Lossless Zstandard encoding of each row. Readers need OpenEXR 3.5 or a later version.
}

// Configures how [[Pixel.Exr.encode]] compresses samples.
public struct EncodeOptions
{
    public
    {
        compression: Compression     // Compression method; defaults to `.None`.
        level = Compress.Deflate.CompressionLevel.Default     // Deflate level of `Zips`, `Zip`, `Pxr24` and the DWA methods.
        dwaLevel:    f32 = 45        // Loss of `Dwaa` and `Dwab`, from 0 to 100000. Larger values make smaller files.
    }
}

// Encodes an image as OpenEXR and returns an owned, segmented [[Core.ConcatBuffer]].
//
// Full-float formats keep 32-bit samples and every other format becomes half floats.
// Premultiplied images are converted to straight alpha.
public func encode(image: Image, options: EncodeOptions = {})->ConcatBuffer fail
    => try image.encodeWith!{Encoder}(options)

// Working buffers of one worker.
struct CompressScratch
{
    zlib:    Compress.ZLib
    words:   Array!{u16}
    huffman: PizEncodeScratch
}

// Splits a block into its even and odd bytes, then replaces each byte with its difference from the
// previous one. This is the inverse of `undoZipPredictor`.
func applyZipPredictor(source: [..] const u8, output: *Array!{u8})
    where ends output
{
    #[Swag.Trusted("The two loops below write each pair of bytes, and the last byte alone")]
    {
        output.resizeUninitialized(source.count)
    }

    let low   = output.toSlice()
    let high  = low[(source.count + 1) / 2 to]
    let pairs = source.count / 2
    var pair: u64
    while pairs - pair >= 16
    {
        let block = source[pair * 2 until pair * 2 + 32]
        let a     = Slice.loadAt!{Simd.U8x16}(block, 0)
        let b     = Slice.loadAt!{Simd.U8x16}(block, 16)
        Slice.storeAt(low[pair until pair + 16], 0, Simd.deinterleaveEven(a, b))
        Slice.storeAt(high[pair until pair + 16], 0, Simd.deinterleaveOdd(a, b))
        pair += 16
    }

    while pair < pairs
    {
        low[pair]  = source[pair * 2]
        high[pair] = source[pair * 2 + 1]
        pair       += 1
    }

    if source.count & 1
    {
        low[pair] = source[source.count - 1]
    }

    // Work from the end, so that each step still sees the original previous byte.
    let bias = Simd.splat(128_u8)
    var end  = source.count
    while end >= 17
    {
        let block    = low[end - 17 until end]
        let current  = Slice.loadAt!{Simd.U8x16}(block, 1)
        let previous = Slice.loadAt!{Simd.U8x16}(block, 0)
        Slice.storeAt(block, 1, (current - previous) ^ bias)
        end -= 16
    }

    while end > 1
    {
        end      -= 1
        low[end] = cast(u8, (cast(u32, low[end]) + 384 - low[end - 1]) & 0xFF)
    }
}

// Packs runs of three or more equal bytes, and groups the other bytes into literal packets.
func encodeRle(source: [..] const u8, output: *Array!{u8})
    where ends output
{
    const LongestRun = 127_u64
    output.clear()
    var start: u64
    while start < source.count
    {
        var end = start + 1
        while end < source.count and source[end] == source[start] and end - start <= LongestRun
        {
            end += 1
        }

        if end - start >= 3
        {
            output.add(cast(u8, end - start - 1))
            output.add(source[start])
            start = end
            continue
        }

        // Extend the literals up to the next run worth packing.
        while end < source.count and
              (end + 1 >= source.count or
               source[end] != source[end + 1] or
               end + 2 >= source.count or
               source[end + 1] != source[end + 2]) and
              end - start < LongestRun
        {
            end += 1
        }

        output.add(cast(u8, 256 - (end - start)))
        output.add(source[start until end])
        start = end
    }
}

// Rounds a float to 24 bits. The largest finite values are truncated instead of becoming infinite.
#[Swag.Inline]
func roundPxr24(bits: u32)->u32
{
    let sign        = (bits & 0x8000_0000_u32) >> 8
    let exponent    = bits & 0x7F80_0000
    let significand = bits & 0x007F_FFFF
    if exponent == 0x7F80_0000
    {
        let payload = significand >> 8
        return sign | (exponent >> 8) | payload | (significand and not payload ? 1 : 0)
    }

    let magnitude = exponent | significand
    let rounded   = (magnitude + (significand & 0x80)) >> 8
    return sign | (rounded >= 0x7F_8000 ? magnitude >> 8 : rounded)
}

// Separates the bytes of the horizontal differences of each channel row.
func applyPxr24(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, output: *Array!{u8})
    where ends output
{
    output.resize(source.count)
    let packed = output.toSlice()
    var used: u64
    for row in rows
    {
        for ref plane in planes
        {
            let width = plane.width
            let start = plane.offset + row * plane.stride
            let input = source[start until start + width * plane.sampleBytes]

            // Integers keep their four bytes, and floats lose the lowest one.
            let bytes  = plane.pixelType == HalfSamples ? 2_u64 : (plane.pixelType == FloatSamples ? 3_u64 : 4_u64)
            let target = packed[used until used + width * bytes]
            used += width * bytes
            var previous: u32
            if plane.pixelType == HalfSamples
            {
                for x in width
                {
                    let value = cast(u32, Math.readLittleEndian!{u16}(input, x * 2))
                    let delta = cast #wrap(u32, cast(s64, value) - previous)
                    previous          = value
                    target[x]         = cast(u8, (delta >> 8) & 0xFF)
                    target[width + x] = cast(u8, delta & 0xFF)
                }

                continue
            }

            if plane.pixelType != FloatSamples
            {
                for x in width
                {
                    let value = Math.readLittleEndian!{u32}(input, x * 4)
                    let delta = value - #wrap previous
                    previous = value
                    for byte in 4_u64
                    {
                        target[width * byte + x] = cast(u8, (delta >> cast(u32, 24 - byte * 8)) & 0xFF)
                    }
                }

                continue
            }

            for x in width
            {
                let value = roundPxr24(Math.readLittleEndian!{u32}(input, x * 4))
                let delta = cast #wrap(u32, cast(s64, value) - previous)
                previous              = value
                target[x]             = cast(u8, (delta >> 16) & 0xFF)
                target[width + x]     = cast(u8, (delta >> 8) & 0xFF)
                target[width * 2 + x] = cast(u8, delta & 0xFF)
            }
        }
    }

    output.resize(used)
}

// Divides by a power of two and rounds ties to the even result.
#[Swag.Inline]
private func shiftAndRound(value: s32, shift: u32)->s32
{
    let doubled = value << 1
    let bias    = cast(s32, (1_u32 << shift) - 1)
    return (doubled + bias + ((doubled >> (shift + 1)) & 1)) >> (shift + 1)
}

// Writes 4 by 4 half samples as one value, a shift and fifteen 6-bit differences.
func packB44Block(samples: [16] u16, flat: bool, output: *Array!{u8})
    where ends output
{
    // Order the values like the numbers they stand for. Infinities and NaNs become zero.
    var ordered: [16] s32
    var largest: s32
    for sample, index in samples
    {
        let value = cast(s32, sample)
        if (value & 0x7C00) == 0x7C00
        {
            ordered[index] = 0x8000
        }
        else
        {
            ordered[index] = value & 0x8000 ? 0xFFFF - value : value | 0x8000
        }

        largest = Math.max(largest, ordered[index])
    }

    // Find the smallest shift that brings every difference between neighbors into 6 bits.
    const Bias = 32
    const From: [15] u8 = [0, 4, 8, 0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14]
    const To:   [15] u8 = [4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
    var differences: [15] u32
    var first:       s32
    var shift:       u32
    var uniform:     bool
    for
    {
        var distances: [16] s32
        for index in 16_u64
        {
            distances[index] = shiftAndRound(largest - ordered[index], shift)
        }

        first   = distances[0]
        uniform = true
        var fits = true
        for index in 15_u64
        {
            let difference = distances[From[index]] - distances[To[index]] + Bias
            uniform = uniform and difference == Bias
            if difference < 0 or difference > 63
            {
                fits = false
                break
            }

            differences[index] = cast(u32, difference)
        }

        if fits
        {
            break
        }

        shift += 1
    }

    if uniform and flat
    {
        output.add([cast(u8, ordered[0] >> 8), cast(u8, ordered[0] & 0xFF), 0xFC])
        return
    }

    // Anchor the block so that its largest value is the most accurate one.
    let anchor = cast(u32, (largest - (first << shift)) & 0xFFFF)
    output.add([cast(u8, anchor >> 8), cast(u8, anchor & 0xFF)])
    var bits = shift
    var index: u64
    for _ in 4
    {
        // The shift and fifteen differences make four groups of 24 bits.
        for _ in 3
        {
            bits  = (bits << 6) | differences[index]
            index += 1
        }

        output.add([cast(u8, (bits >> 16) & 0xFF), cast(u8, (bits >> 8) & 0xFF), cast(u8, bits & 0xFF)])
        if index < 15
        {
            bits  = differences[index]
            index += 1
        }
    }
}

func encodeB44(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, flat: bool, output: *Array!{u8})
    where ends output
{
    output.clear()
    output.reserve(source.count)
    for ref plane in planes
    {
        let input = source[plane.offset to]
        if plane.pixelType != HalfSamples
        {
            for row in rows
            {
                output.add(input[row * plane.stride until row * plane.stride + plane.width * 4])
            }

            continue
        }

        var y: u64
        while y < rows
        {
            var x: u64
            while x < plane.width
            {
                // Incomplete blocks repeat their last column and row.
                var samples: [16] u16
                for index in 16_u64
                {
                    let row    = Math.min(y + index / 4, rows - 1)
                    let column = Math.min(x + index % 4, plane.width - 1)
                    samples[index] = Math.readLittleEndian!{u16}(input, row * plane.stride + column * 2)
                }

                packB44Block(samples, flat, output)
                x += 4
            }

            y += 4
        }
    }
}

private func packBlock(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, options: EncodeOptions, channels: [..] const Channel, dwa: *const DwaPlan, scratch: *CompressScratch)->Array!{u8} fail
    where result from nothing
    where ends scratch
{
    var packed, prepared: Array!{u8}
    switch options.compression
    {
    case .None:
        packed.add(source)

    case .Rle:
        applyZipPredictor(source, ref prepared)
        encodeRle(prepared.toSlice(), ref packed)

    case .Zips, .Zip:
        applyZipPredictor(source, ref prepared)
        packed = try scratch.zlib.compress(prepared.toSlice(), options.level)

    case .Piz:
        packed = encodePiz(source, planes, rows, ref scratch.words, ref scratch.huffman)

    case .Pxr24:
        applyPxr24(source, planes, rows, ref prepared)
        packed = try scratch.zlib.compress(prepared.toSlice(), options.level)

    case .B44, .B44A:
        encodeB44(source, planes, rows, options.compression == .B44A, ref packed)

    case .Dwaa, .Dwab:
        packed = try encodeDwa(source, planes, rows, channels, dwa, ref scratch.zlib, ref scratch.huffman, options.level)

    case .Zstd:
        packed = encodeZstdSamples(source, planes, rows)
    }

    return packed
}

// Compresses the bytes of one block, and returns either the packed bytes or, when they would not be
// smaller, the block itself. `channels` and `dwa` are only read by the DWA methods.
func compressBlock(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, options: EncodeOptions, channels: [..] const Channel, dwa: *const DwaPlan, scratch: *CompressScratch)->Array!{u8} fail
    where result from nothing
    where ends scratch
{
    let packed = try packBlock(source, planes, rows, options, channels, dwa, scratch)
    var result: #returntype
    result.add(packed.count < source.count ? packed.toSlice() : source)
    return result
}
