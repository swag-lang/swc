#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The high-level memory encoder mirrors `Image.decode` without touching the file system.
#test
{
    var source = Image.create(2, 1, .RGBA8)
    source.fill(Color.fromArgb(200_u8, 10_u8, 20_u8, 30_u8))

    var encoded = expect source.encode("memory.png")
    encoded.makeLinear()
    let bytes = nnBytes(encoded.toSlice())
    Swag.require(bytes.count > 8)

    let decoded = expect Image.decode("memory.png", bytes)
    assertImage(decoded, 2, 1, .RGBA8)
    Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)
}

// The direct PNG encoder preserves the bytes produced by extension-based encoding.
#test
{
    var source = Image.create(9, 7, .RGBA8)
    source.fill(Color.fromArgb(200_u8, 10_u8, 20_u8, 30_u8))
    let premultiplied = source.convertedAlphaTo(.Premultiplied)
    let options       = Png.EncodeOptions{compressionLevel: .BestSpeed, filtering: false, interlace: true}

    var direct  = expect Png.encode(premultiplied, options)
    let generic = expect premultiplied.encodeToBytes("memory.png", options)
    direct.makeLinear()
    let bytes = nnBytes(direct.toSlice())
    Swag.require(bytes.count == generic.count)
    Swag.require(Memory.compare(bytes.buffer, generic.storage(), bytes.count) == 0)

    var errorOutcome: Swag.Error
    catch { discard try Png.encode(Image{}) } into errorOutcome
    Swag.require(errorOutcome.value() is Core.Errors.InvalidFormatError)
}

// Released or truncated public pixel storage is rejected before PNG row traversal.
#test
{
    var released = Image.create(1, 1, .RGBA8)
    released.pixels.free()
    var errorOutcome: Swag.Error
    catch { discard try released.encodeToBytes("released.png") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    var truncated = Image.create(1, 1, .RGBA8)
    truncated.pixels.count = 0
    errorOutcome = {}
    catch { discard try truncated.encodeToBytes("truncated.png") } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

func assertPngPixelAt(img: Image, x, yFromBottom: s32, r, g, b, a: u8)
{
    let color = img.pixelColor(x, img.height - yFromBottom - 1)
    Swag.require(color.r == r and color.g == g and color.b == b and color.a == a,
                 Format.toString("PNG pixel (%, %) is (%, %, %, %), expected (%, %, %, %)", x, yFromBottom, color.r, color.g, color.b, color.a, r, g, b, a).toString())
}

func assertLoadedPng(fileName: string, width, height: s32, pf: PixelFormat, r, g, b, a: u8)
{
    let img = expect Image.load(getTestFixturePath(fileName))
    Swag.require(img.isValid())
    Swag.require(img.width == width)
    Swag.require(img.height == height)
    Swag.require(img.pixelFormat == pf)
    Swag.require(img.bitsPerPixel == pf.bitsPerPixel())
    Swag.require(img.bytesPerPixel == pf.channels())
    Swag.require(img.pixels.count == cast(u64, width) * cast(u64, height) * img.bytesPerPixel)
    assertPngPixelAt(img, 0, 0, r, g, b, a)
}

func assertPngHasChunk(bytes: [..] const u8, c0, c1, c2, c3: u8)
{
    var i = 8_u64
    while i + 12 <= bytes.count
    {
        if bytes[i + 4] == c0 and bytes[i + 5] == c1 and bytes[i + 6] == c2 and bytes[i + 7] == c3
        {
            return
        }

        let length = (cast(u64, bytes[i]) << 24) |
                     (cast(u64, bytes[i + 1]) << 16) |
                     (cast(u64, bytes[i + 2]) << 8) |
                     cast(u64, bytes[i + 3])
        i += length + 12
    }

    Swag.require(false)
}

func assertEncodedPngRoundtrip(src: Image, expectedPf: PixelFormat, options: maybe any = null)
{
    let cb    = expect src.encode("memory.png", options)
    let bytes = nnBytes(cb.toSlice())
    Swag.require(bytes.count > 33)
    Swag.require(bytes[0] == 137_u8 and bytes[1] == 80_u8 and bytes[2] == 78_u8 and bytes[3] == 71_u8)
    assertPngHasChunk(bytes, 73_u8, 72_u8, 68_u8, 82_u8)
    assertPngHasChunk(bytes, 73_u8, 68_u8, 65_u8, 84_u8)
    assertPngHasChunk(bytes, 73_u8, 69_u8, 78_u8, 68_u8)

    let img = expect Image.decode("encoded.png", bytes, {})
    Swag.require(img.width == src.width)
    Swag.require(img.height == src.height)
    Swag.require(img.pixelFormat == expectedPf)
    Swag.require(img.pixels.count == src.pixels.count)
    Swag.require(Memory.compare(src.pixels.storage(), img.pixels.storage(), src.pixels.count) == 0)
}

func fillSolidPngImage(img: *Image, r, g, b, a: u8)
{
    var pix = img.pixels.storage()
    for img.width * img.height
    {
        switch img.pixelFormat
        {
        case .BGR8:
            pix[0] = b
            pix[1] = g
            pix[2] = r

        case .RGB8:
            pix[0] = r
            pix[1] = g
            pix[2] = b

        case .BGRA8:
            pix[0] = b
            pix[1] = g
            pix[2] = r
            pix[3] = a

        case .RGBA8:
            pix[0] = r
            pix[1] = g
            pix[2] = b
            pix[3] = a

        default:
            break
        }

        pix += img.bytesPerPixel
    }
}

#test
{
    // SIMD strides and scalar fallbacks agree for every vector/tail boundary,
    // unaligned pointer, carry between blocks, modulo wrap, and sentinel.
    const Capacity = 192
    var source:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1] = 255
            for i in count
            {
                let left  = i >= bytesPerPixel ? expected[3 + i - bytesPerPixel] : 0_u8
                let value = cast(u16, source[1 + i]) + left
                expected[3 + i] = cast(u8, (value & 0xFF))
            }

            PackedPixel.restoreHorizontalDeltas(ref source[1], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }

            if count % bytesPerPixel == 0
            {
                Memory.copy(ref actual[3], ref source[1], count)
                Swag.require(PackedPixel.restoreHorizontalDeltasInPlace(actual[3 until 3 + count], bytesPerPixel))
                for i in Capacity
                {
                    Swag.require(actual[i] == expected[i])
                }
            }
        }
    }
}

#test
{
    const Samples: [4] u8 = [2, 4, 7, 11]
    var row = Samples
    Swag.require(not PackedPixel.restoreHorizontalDeltasInPlace(row, 0))
    Swag.require(not PackedPixel.restoreHorizontalDeltasInPlace(row, 3))
    Swag.require(Slice.equals(row, Samples))
}

#test
{
    // The packed reconstruction carries the left pixel in a register and writes eight bytes a
    // step, so this covers every pixel stride, both sides of that eight-byte window, the bytes
    // a step writes past its own pixel, unaligned pointers, and the sentinel around the row.
    const Capacity = 192
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, count) * 7) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1]   = 255
            previous[2] = 255

            for i in count
            {
                let left    = i >= bytesPerPixel ? expected[3 + i - bytesPerPixel] : 0_u8
                let average = cast(u8, ((cast(u16, previous[2 + i]) + left) >> 1))
                expected[3 + i] = cast(u8, ((cast(u16, source[1 + i]) + average) & 0xFF))
            }

            Png.defilterAverageRow(ref source[1], ref previous[2], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }
        }
    }
}

#test
{
    // Same coverage as the Average reconstruction, plus the Paeth ties: the extremes planted in
    // the first two pixels make the three distances collide, which is where a packed predictor
    // and the ordered scalar comparisons part company if the preference order is wrong.
    const Capacity = 192
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, count) * 7) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1]                   = 0
            source[1 + bytesPerPixel]   = 255
            previous[2]                 = 255
            previous[2 + bytesPerPixel] = 0

            for i in count
            {
                let left      = i >= bytesPerPixel ? expected[3 + i - bytesPerPixel] : 0_u8
                let upLeft    = i >= bytesPerPixel ? previous[2 + i - bytesPerPixel] : 0_u8
                let predictor = Png.filterPaeth(left, previous[2 + i], upLeft)
                expected[3 + i] = cast(u8, ((cast(u16, source[1 + i]) + predictor) & 0xFF))
            }

            Png.defilterPaethRow(ref source[1], ref previous[2], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }
        }
    }
}

#test
{
    // Every pixel stride, vector/tail boundary, unaligned pointer, Paeth tie,
    // extreme predictor, wrapping subtraction, and sentinel matches scalar.
    //
    // A score reads the residual as the byte PNG stores, so it is never negative:
    // scoring the signed difference lets a noisy row cancel itself out.
    const Capacity = 192
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, count) * 7) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1]                   = 0
            source[1 + bytesPerPixel]   = 255
            previous[2]                 = 255
            previous[2 + bytesPerPixel] = 0
            var expectedScore = 0_s32
            for i in count
            {
                let left      = i >= bytesPerPixel ? source[1 + i - bytesPerPixel] : 0_u8
                let upLeft    = i >= bytesPerPixel ? previous[2 + i - bytesPerPixel] : 0_u8
                let predictor = Png.paethScalar(left, previous[2 + i], upLeft)
                let value     = cast #bit(u8, (cast(s32, source[1 + i]) - predictor))
                expected[3 + i] = value
                expectedScore   += 128 - Math.abs(cast(s32, value) - 128)
            }

            Png.filterPaethRow(ref source[1], ref previous[2], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }

            Swag.require(Png.filterSumPaeth(ref source[1], ref previous[2], count, bytesPerPixel) == expectedScore)

            let adaptive = Png.filterAllScores(ref source[1], ref previous[2], count, bytesPerPixel)
            Swag.require(adaptive[0] == Png.filterSumIndependent(ref source[1], ref previous[2], count, false))
            Swag.require(adaptive[1] == Png.filterSumSub(ref source[1], count, bytesPerPixel))
            Swag.require(adaptive[2] == Png.filterSumIndependent(ref source[1], ref previous[2], count, true))
            Swag.require(adaptive[3] == Png.filterSumAverage(ref source[1], ref previous[2], count, bytesPerPixel))
            Swag.require(adaptive[4] == expectedScore)
        }
    }
}

// Byte-lane Paeth prediction agrees with scalar prediction at ties and near saturation.
#test
{
    const Neighbors = [0_u8, 1, 2, 63, 64, 127, 128, 191, 192, 253, 254, 255]
    const Lanes     = cast(Math.Simd.U8x16, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    for left in Neighbors
    {
        for up in Neighbors
        {
            for group in 16
            {
                let corners = Lanes + cast(u8, group * 16)
                let actual  = Png.paethPredictorBytes(Math.Simd.splat(left), Math.Simd.splat(up), corners)
                for lane in 16
                {
                    let expected = Png.paethScalar(left, up, corners[lane])
                    Swag.require(actual[lane] == cast(u8, expected))
                }
            }
        }
    }
}

#test
{
    // Every pixel stride, vector/tail boundary, unaligned pointer, odd average,
    // wrapping subtraction, and untouched sentinel matches the scalar form.
    const Capacity = 192
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, count) * 7 + 1) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            var expectedScore = 0_s32
            for i in count
            {
                let left    = i >= bytesPerPixel ? source[1 + i - bytesPerPixel] : 0_u8
                let average = (cast(s32, left) + previous[2 + i]) / 2
                let value   = cast #bit(u8, (cast(s32, source[1 + i]) - average))
                expected[3 + i] = value
                expectedScore   += 128 - Math.abs(cast(s32, value) - 128)
            }

            Png.filterAverageRow(ref source[1], ref previous[2], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }

            Swag.require(Png.filterSumAverage(ref source[1], ref previous[2], count, bytesPerPixel) == expectedScore)
        }
    }
}

#test
{
    // Every pixel stride, vector/tail boundary, unaligned pointer, wrapping
    // subtraction, and untouched destination sentinel matches the scalar form.
    const Capacity = 192
    var source:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for bytesPerPixelIndex in 8
    {
        let bytesPerPixel = bytesPerPixelIndex + 1
        for count in 162
        {
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11 + cast(u32, bytesPerPixel) * 17) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1] = 0
            source[1 + bytesPerPixel] = 255
            var expectedScore = 0_s32
            for i in count
            {
                let left  = i >= bytesPerPixel ? source[1 + i - bytesPerPixel] : 0_u8
                let value = cast #bit(u8, (cast(s32, source[1 + i]) - left))
                expected[3 + i] = value
                expectedScore   += 128 - Math.abs(cast(s32, value) - 128)
            }

            Png.filterSubRow(ref source[1], ref actual[3], count, bytesPerPixel)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }

            Swag.require(Png.filterSumSub(ref source[1], count, bytesPerPixel) == expectedScore)
        }
    }
}

#test
{
    // SIMD and scalar definitions agree at every vector/tail boundary, with
    // unaligned pointers and the full positive/negative byte-difference range.
    const Capacity = 192
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    for count in 162
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, count) * 11) & 0xFF))
            previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, count) * 7) & 0xFF))
        }

        source[1]   = 0
        previous[2] = 255
        source[2]   = 255
        previous[3] = 0

        var expectedNone, expectedUp: s32
        for i in count
        {
            let none = source[1 + i]
            let up   = cast #bit(u8, (none - #wrap previous[2 + i]))
            expectedNone += 128 - Math.abs(cast(s32, none) - 128)
            expectedUp   += 128 - Math.abs(cast(s32, up) - 128)
        }

        Swag.require(Png.filterSumIndependent(ref source[1], ref previous[2], count, false) == expectedNone)
        Swag.require(Png.filterSumIndependent(ref source[1], ref previous[2], count, true) == expectedUp)
    }
}

func assertPackedPngExpansion(bitDepth, multiplier: u8, sampleCount: u64)
{
    const Capacity = 160
    let samplesPerByte = 8 / bitDepth
    let packedCount    = (sampleCount + samplesPerByte - 1) / samplesPerByte
    let sampleMask     = cast(u8, ((1_u32 << bitDepth) - 1))
    var packed:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for i in Capacity
    {
        packed[i]   = cast(u8, ((cast(u32, i) * 41 + cast(u32, sampleCount) * 13 + bitDepth) & 0xFF))
        actual[i]   = 0xA5
        expected[i] = 0xA5
    }

    for i in sampleCount
    {
        let shift = 8 - bitDepth * cast(u8, (i % samplesPerByte + 1))
        let value = (packed[1 + i / samplesPerByte] >> shift) & sampleMask
        expected[3 + i] = value * multiplier
    }

    switch bitDepth
    {
    case 1:  Png.expand1Row(ref packed[1], ref actual[3], sampleCount, multiplier)
    case 2:  Png.expand2Row(ref packed[1], ref actual[3], sampleCount, multiplier)
    default: unreachable
    }

    for i in Capacity
    {
        Swag.require(actual[i] == expected[i])
    }

    for i in Capacity
    {
        actual[i]   = 0x5A
        expected[i] = 0x5A
    }

    let sourceOffset = 3 + sampleCount - packedCount
    for i in packedCount
    {
        actual[sourceOffset + i]   = packed[1 + i]
        expected[sourceOffset + i] = packed[1 + i]
    }

    for i in sampleCount
    {
        let shift = 8 - bitDepth * cast(u8, (i % samplesPerByte + 1))
        let value = (packed[1 + i / samplesPerByte] >> shift) & sampleMask
        expected[3 + i] = value * multiplier
    }

    switch bitDepth
    {
    case 1:  Png.expand1Row(ref actual[sourceOffset], ref actual[3], sampleCount, multiplier)
    case 2:  Png.expand2Row(ref actual[sourceOffset], ref actual[3], sampleCount, multiplier)
    default: unreachable
    }

    for i in Capacity
    {
        Swag.require(actual[i] == expected[i])
    }
}

#test
{
    // Palette and grayscale meanings, every vector/tail boundary, unaligned
    // pointers, sentinels, and the decoder's exact in-place expansion layout.
    let multipliers1: [2] u8 = [1, 255]
    let multipliers2: [2] u8 = [1, 85]
    for sampleCount in 130
    {
        for multiplier in multipliers1
        {
            assertPackedPngExpansion(1, multiplier, sampleCount)
        }

        for multiplier in multipliers2
        {
            assertPackedPngExpansion(2, multiplier, sampleCount)
        }
    }
}

#test
{
    // Every vector boundary, unaligned pointers, modulo-256 overflow, and the
    // untouched bytes around the destination agree with the scalar definition.
    const Capacity = 96
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for count in 81
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u32, i) * 17 + cast(u32, count) * 3) & 0xFF))
            previous[i] = cast(u8, ((cast(u32, i) * 29 + cast(u32, count) * 5) & 0xFF))
            actual[i]   = 0xA5
            expected[i] = 0xA5
        }

        source[1]   = 255
        previous[2] = 255

        for i in count
        {
            expected[3 + i] = cast(u8, ((cast(u16, source[1 + i]) + previous[2 + i]) & 0xFF))
        }

        Png.defilterUpRow(ref source[1], ref previous[2], ref actual[3], count)
        for i in Capacity
        {
            Swag.require(actual[i] == expected[i])
        }
    }
}

#test
{
    // Both PNG meanings of a nibble, every vector/tail boundary, and the real
    // in-place expansion layout agree with a non-overlapping scalar oracle.
    const Capacity = 80
    let multipliers: [2] u8 = [1, 17]
    for multiplier in multipliers
    {
        for sampleCount in 66
        {
            let packedCount = (sampleCount + 1) / 2
            var packed:   [Capacity] u8
            var actual:   [Capacity] u8
            var expected: [Capacity] u8
            for i in Capacity
            {
                packed[i]   = cast(u8, ((cast(u32, i) * 41 + cast(u32, sampleCount) * 13) & 0xFF))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            for i in sampleCount
            {
                let nibble = i % 2 ? packed[1 + i / 2] & 15 : packed[1 + i / 2] >> 4
                expected[3 + i] = nibble * multiplier
            }

            Png.expand4Row(ref packed[1], ref actual[3], sampleCount, multiplier)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }

            for i in Capacity
            {
                actual[i]   = 0x5A
                expected[i] = 0x5A
            }

            let sourceOffset = 3 + sampleCount - packedCount
            for i in packedCount
            {
                actual[sourceOffset + i]   = packed[1 + i]
                expected[sourceOffset + i] = packed[1 + i]
            }

            for i in sampleCount
            {
                let nibble = i % 2 ? packed[1 + i / 2] & 15 : packed[1 + i / 2] >> 4
                expected[3 + i] = nibble * multiplier
            }

            Png.expand4Row(ref actual[sourceOffset], ref actual[3], sampleCount, multiplier)
            for i in Capacity
            {
                Swag.require(actual[i] == expected[i])
            }
        }
    }
}

#test
{
    // Enumerate every 16-bit sample exactly once, then add an odd tail pixel.
    // Offsets and sentinels also exercise unaligned loads and the bounded store.
    const ValueCount = 65536
    const Pixels     = ValueCount / 4 + 1
    var source:   Array!{u8}
    var actual:   Array!{u8}
    var expected: Array!{u8}
    source.resize(1 + Pixels * 8)
    actual.resize(3 + Pixels * 4 + 1)
    expected.resize(actual.count)
    for i in actual.count
    {
        actual[i]   = 0xA5
        expected[i] = 0xA5
    }

    for channel in Pixels * 4
    {
        let value = cast(u16, (channel & 0xFFFF))
        source[1 + 2 * channel]     = cast(u8, (value >> 8))
        source[1 + 2 * channel + 1] = cast(u8, (value & 0xFF))
        expected[3 + channel]       = cast(u8, ((cast(u32, value) + 128) / 257))
    }

    Png.reduce16Samples(source.storage() + 1, actual.storage() + 3, Pixels * 4)
    for i in actual.count
    {
        Swag.require(actual[i] == expected[i])
    }
}

#test
{
    // The encoder's inverse operation has the same vector and tail boundaries,
    // but wraps subtraction in the other direction.
    const Capacity = 96
    var source:   [Capacity] u8
    var previous: [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for count in 81
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u32, i) * 31 + cast(u32, count) * 7) & 0xFF))
            previous[i] = cast(u8, ((cast(u32, i) * 19 + cast(u32, count) * 11) & 0xFF))
            actual[i]   = 0x5A
            expected[i] = 0x5A
        }

        source[1]   = 0
        previous[2] = 255

        for i in count
        {
            expected[3 + i] = cast #bit(u8, (source[1 + i] - #wrap previous[2 + i]))
        }

        Png.filterUpRow(ref source[1], ref previous[2], ref actual[3], count)
        for i in Capacity
        {
            Swag.require(actual[i] == expected[i])
        }
    }
}

#test
{
    // Byte order may permute residuals but cannot change a filter's score.
    // Test signed-byte extremes and low-byte wrap without a borrow into the high byte.
    const Capacity = 272
    var source, previous, encodedSource, encodedPrevious: [Capacity] u8
    var actual, expected: [Capacity] u8
    for channelIndex in 4
    {
        let pixelBytes = (channelIndex + 1) * 2
        for width in 33
        {
            let count = width * pixelBytes
            for i in Capacity
            {
                source[i]   = cast(u8, ((cast(u32, i) * 37 + cast(u32, width) * 11) & 255))
                previous[i] = cast(u8, ((cast(u32, i) * 53 + cast(u32, width) * 7) & 255))
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            source[1]   = 0
            source[2]   = 128
            previous[2] = 1
            previous[3] = 0
            for i in count
            {
                encodedSource[1 + (i ^ 1)]   = source[1 + i]
                encodedPrevious[2 + (i ^ 1)] = previous[2 + i]
            }

            let nativeScores  = Png.filterAllScores(ref source[1], ref previous[2], count, pixelBytes)
            let encodedScores = Png.filterAllScores(ref encodedSource[1], ref encodedPrevious[2], count, pixelBytes)
            Swag.require(nativeScores == encodedScores)

            Png.filterUpRow(ref encodedSource[1], ref encodedPrevious[2], ref expected[3], count)
            Png.filterUpRow!{true}(ref source[1], ref previous[2], ref actual[3], count)
            Swag.require(actual == expected)
            if count
            {
                Swag.require(actual[3] == 128 and actual[4] == 255)
            }

            Png.filterSubRow(ref encodedSource[1], ref expected[3], count, pixelBytes)
            Png.filterSubRow!{true}(ref source[1], ref actual[3], count, pixelBytes)
            Swag.require(actual == expected)
        }
    }
}

func addPngU16Be(result: *ConcatBuffer, value: u16)
{
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, (value & 0xFF)))
}

func addPngU32Be(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, ((value >> 24) & 0xFF)))
    result.addNative(cast(u8, ((value >> 16) & 0xFF)))
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, (value & 0xFF)))
}

func addPngChunk(result: *ConcatBuffer, chunkType: string, data: [..] const u8)
{
    Swag.require(chunkType.count == 4)
    addPngU32Be(result, cast(u32, data.count))
    result.addBytes(chunkType)
    result.addBytes(data)

    var crc: Hash.Crc32
    crc.update(chunkType)
    crc.update(data)
    addPngU32Be(result, crc.value())
}

func addPngSignature(result: *ConcatBuffer)
{
    const signature: [8] u8 = [137, 80, 78, 71, 13, 10, 26, 10]
    result.addBytes(signature)
}

func addPngHeader(result: *ConcatBuffer, width, height: u32, bitDepth, colorType: u8, interlaced = false)
{
    var ihdr: ConcatBuffer
    addPngU32Be(ref ihdr, width)
    addPngU32Be(ref ihdr, height)
    ihdr.addNative(bitDepth)
    ihdr.addNative(colorType)
    ihdr.addNative(0_u8)
    ihdr.addNative(0_u8)
    ihdr.addNative(interlaced ? 1_u8 : 0_u8)
    addPngChunk(result, "IHDR", nnBytes(ihdr.toSlice()))
}

func addPngImageData(result: *ConcatBuffer, raw: [..] const u8)
{
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(raw, .Default)
    addPngChunk(result, "IDAT", nnBytes(compressed.toSlice()))
}

func buildCgbiPng(width, height: u32, colorType: u8, scanlines: [..] const u8, duplicatePrefix = false)->Array!{u8}
{
    var deflate: Compress.Deflate
    deflate.init()
    var compressed: Array!{u8}
    expect deflate.compress(ref compressed, scanlines)

    const Prefix: [4] u8 = [0x50, 0, 0x20, 6]
    var png: ConcatBuffer
    addPngSignature(ref png)
    addPngChunk(ref png, "CgBI", Prefix)
    if duplicatePrefix
    {
        addPngChunk(ref png, "CgBI", Prefix)
    }

    addPngHeader(ref png, width, height, 8, colorType)
    let middle = compressed.count / 2
    addPngChunk(ref png, "IDAT", compressed.toSlice()[until middle])
    addPngChunk(ref png, "IDAT", compressed.toSlice()[middle to])
    addPngChunk(ref png, "IEND", "")
    return png.toArray()
}

// Native and reduced CgBI reads retain BGR(A) order and associated alpha.
#test
{
    const Width  = 64_u32
    const Height = 40_u32
    const Stride = 1 + Width * 4
    var scanlines: [Height * Stride] u8
    for y in Height
    {
        for x in Width
        {
            let pixel = scanlines.buffer + y * Stride + 1 + x * 4
            pixel[0] = cast(u8, 16 + x)
            pixel[1] = cast(u8, 32 + y)
            pixel[2] = 96
            pixel[3] = 128
        }
    }

    let fixture = buildCgbiPng(Width, Height, 6, scanlines)
    let bytes   = fixture.toSlice()
    let still   = expect Png.decode(bytes)
    var reader  = expect ImageReader.decode("apple.png", bytes)
    let image   = expect reader.read(0)
    assertImage(image, 64, 40, .BGRA8)
    Swag.require(image.alphaMode == .Premultiplied and still.alphaMode == .Premultiplied)
    Swag.require(Slice.equals(image.pixels.toSlice(), still.pixels.toSlice()))
    for y in Height
    {
        let begin  = y * Stride + 1
        let target = (Height - 1 - y) * Width * 4
        Swag.require(Slice.equals(image.pixels.toSlice()[target until target + Width * 4],
                                  scanlines[begin until begin + Width * 4]))
    }

    let reduced = expect reader.readPreview(0, 16)
    Swag.require(reduced.decodeKind == .NativeReduced and reduced.image.alphaMode == .Premultiplied)
    assertImage(reduced.image, 16, 10, .BGRA8)
    for y in reduced.image.height
    {
        for x in reduced.image.width
        {
            Swag.require(reduced.image.pixelColor(x, y) == image.pixelColor(x * 4 + 2, y * 4 + 2))
        }
    }
}

// CgBI with no alpha keeps BGR bytes. A duplicate marker or mismatched scanline size fails.
#test
{
    const Scanline: [7] u8 = [0, 1, 2, 3, 10, 20, 30]
    let fixture = buildCgbiPng(2, 1, 2, Scanline)
    let image   = expect Image.decode("apple.png", fixture.toSlice())
    assertImage(image, 2, 1, .BGR8)
    Swag.require(image.alphaMode == .Straight and Slice.equals(image.pixels.toSlice(), Scanline[1 to]))
    assertPixel(image, 1, 0, Color.fromRgb(30, 20, 10))

    let duplicate = buildCgbiPng(2, 1, 2, Scanline, duplicatePrefix: true)
    let oversize  = buildCgbiPng(1, 1, 2, Scanline)
    let undersize = buildCgbiPng(3, 1, 2, Scanline)
    for bytes in [duplicate.toSlice(), oversize.toSlice(), undersize.toSlice()]
    {
        var problem: Swag.Error
        discard catch Image.decode("apple.png", bytes) into problem
        Swag.require(problem.value() != null)
    }
}

func buildPalettedPng(width: u32, transparency = true)->Array!{u8}
{
    const palette: [9] u8 = [1, 2, 3, 10, 20, 30, 200, 150, 100]
    const alpha:   [2] u8 = [4, 40]

    var raw: ConcatBuffer
    raw.addNative(0_u8)
    for i in width
    {
        raw.addNative(cast(u8, (i % 3)))
    }

    var result: ConcatBuffer
    addPngSignature(ref result)
    addPngHeader(ref result, width, 1, 8, 3)
    addPngChunk(ref result, "PLTE", palette)
    if transparency
    {
        addPngChunk(ref result, "tRNS", alpha)
    }

    addPngImageData(ref result, nnBytes(raw.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

func buildGrayscalePng(width: u32)->Array!{u8}
{
    var raw: ConcatBuffer
    raw.addNative(0_u8)
    for i in width
    {
        raw.addNative(cast(u8, (i & 0xFF)))
    }

    raw.makeLinear()

    var result: ConcatBuffer
    addPngSignature(ref result)
    addPngHeader(ref result, width, 1, 8, 0)
    addPngImageData(ref result, nnBytes(raw.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

func buildGrayscaleTransparencyPng(width, height: u32, key: u8)->Array!{u8}
{
    var raw: ConcatBuffer
    for y in cast(u64, height)
    {
        raw.addNative(0_u8)
        for x in cast(u64, width)
        {
            raw.addNative(cast(u8, (x + 37 * y) & 0xFF))
        }
    }

    raw.makeLinear()

    let transparency: [2] u8 = [0, key]
    var result:       ConcatBuffer
    addPngSignature(ref result)
    addPngHeader(ref result, width, height, 8, 0)
    addPngChunk(ref result, "tRNS", transparency)
    addPngImageData(ref result, nnBytes(raw.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

func buildGrayscaleAlphaPng(width: u32)->Array!{u8}
{
    var raw: ConcatBuffer
    raw.addNative(0_u8)
    for i in width
    {
        raw.addNative(cast(u8, (i & 0xFF)))
        raw.addNative(cast(u8, (255 - (i & 0xFF))))
    }

    raw.makeLinear()

    var result: ConcatBuffer
    addPngSignature(ref result)
    addPngHeader(ref result, width, 1, 8, 4)
    addPngImageData(ref result, nnBytes(raw.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

func buildRgbTransparencyPng(width: u32)->Array!{u8}
{
    const KeyR = 37_u8
    const KeyG = 91_u8
    const KeyB = 173_u8
    var raw: ConcatBuffer
    raw.addNative(0_u8)
    for i in width
    {
        let matches = i == 17 or i + 1 == width
        raw.addNative(matches ? KeyR : 1_u8)
        raw.addNative(matches ? KeyG : 2_u8)
        raw.addNative(matches ? KeyB : 3_u8)
    }

    raw.makeLinear()

    const transparency: [6] u8 = [0, KeyR, 0, KeyG, 0, KeyB]
    var result: ConcatBuffer
    addPngSignature(ref result)
    addPngHeader(ref result, width, 1, 8, 2)
    addPngChunk(ref result, "tRNS", transparency)
    addPngImageData(ref result, nnBytes(raw.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

// Empty IDAT chunks leave the logical byte stream unchanged on either side of a split.
#test
{
    const row: [7] u8 = [0, 1, 2, 3, 9, 8, 7]
    var zlib: Compress.ZLib
    let packed = expect zlib.compress(row)
    let bytes  = nnBytes(packed.toSlice())
    let split  = bytes.count / 2

    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, 2, 1, 8, 2)
    addPngChunk(ref encoded, "IDAT", "")
    addPngChunk(ref encoded, "IDAT", bytes[until split])
    addPngChunk(ref encoded, "IDAT", "")
    addPngChunk(ref encoded, "IDAT", bytes[split to])
    addPngChunk(ref encoded, "IDAT", "")
    addPngChunk(ref encoded, "IEND", "")

    let image = expect Image.decode("split-idat.png", nnBytes(encoded.toSlice()))
    assertImage(image, 2, 1, .RGB8)
    let first  = image.pixelColor(0, 0)
    let second = image.pixelColor(1, 0)
    Swag.require(first.r == 1 and first.g == 2 and first.b == 3)
    Swag.require(second.r == 9 and second.g == 8 and second.b == 7)
}

// APNG control payloads begin at unaligned addresses after the 13-byte IHDR payload.
#test
{
    const animationControl: [8] u8 = [0, 0, 0, 1, 0, 0, 0, 0]

    var frameControl: ConcatBuffer
    addPngU32Be(ref frameControl, 0)      // sequence number
    addPngU32Be(ref frameControl, 1)      // width
    addPngU32Be(ref frameControl, 1)      // height
    addPngU32Be(ref frameControl, 0)      // x
    addPngU32Be(ref frameControl, 0)      // y
    addPngU16Be(ref frameControl, 1)      // delay numerator
    addPngU16Be(ref frameControl, 10)     // delay denominator
    frameControl.addNative(0_u8)          // dispose
    frameControl.addNative(0_u8)          // blend

    const rawRgbRow: [4] u8 = [0, 17, 34, 51]
    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, 1, 1, 8, 2)
    addPngChunk(ref encoded, "acTL", animationControl)
    addPngChunk(ref encoded, "fcTL", nnBytes(frameControl.toSlice()))
    addPngImageData(ref encoded, rawRgbRow)
    addPngChunk(ref encoded, "IEND", "")

    let image = expect Image.decode("unaligned-apng-controls.png", nnBytes(encoded.toSlice()), {})
    assertImage(image, 1, 1, .RGB8)
    let color = image.pixelColor(0, 0)
    Swag.require(color.r == 17 and color.g == 34 and color.b == 51)
}

// Indexed reads use validated frame ranges, including split fdAT data and global metadata.
#test
{
    const AnimationControl: [8] u8  = [0, 0, 0, 1, 0, 0, 0, 0]
    const FrameControl:     [26] u8 = [
        0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 1, 0, 10, 0, 0]
    const Palette:  [6] u8 = [17, 34, 51, 85, 102, 119]
    const Alpha:    [2] u8 = [0, 255]
    const Poster:   [2] u8 = [0, 0x40]
    const Frame:    [2] u8 = [0, 0x80]
    const Metadata: [9] u8 = ['T', 'i', 't', 'l', 'e', 0, 'P', 'N', 'G']

    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(Frame)
    let bytes      = nnBytes(compressed.toSlice())
    let split      = bytes.count / 2

    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, 2, 1, 1, 3)
    addPngChunk(ref encoded, "PLTE", Palette)
    addPngChunk(ref encoded, "tRNS", Alpha)
    addPngChunk(ref encoded, "acTL", AnimationControl)
    addPngImageData(ref encoded, Poster)
    addPngChunk(ref encoded, "fcTL", FrameControl)

    for part in 3
    {
        var data: ConcatBuffer
        addPngU32Be(ref data, cast(u32, part + 1))
        if part == 0
        {
            data.addBytes(bytes[until split])
        }
        else if part == 2
        {
            data.addBytes(bytes[split to])
        }

        addPngChunk(ref encoded, "fdAT", nnBytes(data.toSlice()))
        if part == 0
        {
            addPngChunk(ref encoded, "tEXt", Metadata)
        }
    }

    addPngChunk(ref encoded, "IEND", "")
    let fileBytes = nnBytes(encoded.toSlice())
    for enabled in [false, true]
    {
        var reader = expect ImageReader.decode("indexed.apng", fileBytes, {decodeMetadata: enabled})
        let image  = expect reader.read(0)
        Swag.require(image.pixelColor(0, 0).r == 85 and image.pixelColor(0, 0).a == 255)
        Swag.require(image.pixelColor(1, 0).a == 0)
        Swag.require(image.metadata.count == (enabled ? 1 : 0))
        if enabled
        {
            Swag.require(image.metadata[0].isTag("Title") and Slice.equals(image.metadata[0].toSlice(), "PNG"))
        }
    }
}

// A successful isolated read cannot hide a corrupt frame in an unvisited prefix.
#test
{
    const Animation: [8] u8  = [0, 0, 0, 2, 0, 0, 0, 0]
    const First:     [26] u8 = [
        0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 10, 0, 100, 0, 0]
    const GoodRow: [4] u8 = [0, 47, 68, 109]
    var second = First
    second[3] = 1

    var zlib:      Compress.ZLib
    let compressed = expect zlib.compress(GoodRow)
    var frameData: ConcatBuffer
    addPngU32Be(ref frameData, 2)
    frameData.addBytes(compressed.toSlice())

    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, 1, 1, 8, 2)
    addPngChunk(ref encoded, "acTL", Animation)
    addPngChunk(ref encoded, "fcTL", First)
    addPngChunk(ref encoded, "IDAT", "invalid zlib data")
    addPngChunk(ref encoded, "fcTL", second)
    addPngChunk(ref encoded, "fdAT", nnBytes(frameData.toSlice()))
    addPngChunk(ref encoded, "IEND", "")

    var reader = expect ImageReader.decode("corrupt-prefix.apng", nnBytes(encoded.toSlice()))
    let frame  = expect reader.readFrame(1, composeAnimation: false)
    Swag.require(frame.pixelColor(0, 0).r == 47)
    var rejected: Swag.Error
    discard catch reader.read(1) into rejected
    Swag.require(rejected.value() != null)
}

func assertPngDecodeFails(fileName: string, encoded: *ConcatBuffer)
{
    let bytes = encoded.toArray()
    var image: Image
    var decodeErrorOutcome: Swag.Error
    catch { image = try Image.decode(fileName, nnBytes(bytes.toSlice()), {}) } into decodeErrorOutcome
    let decodeError = decodeErrorOutcome.value()
    Swag.require(decodeError != null)
}

func buildPng16(width, height: s32, colorType: u8, interlace: bool, samples: [..] const u16, transparency: maybe [..] const u16 = null)->Array!{u8}
{
    var channels: s32
    switch colorType
    {
    case 0:  channels = 1
    case 2:  channels = 3
    case 4:  channels = 2
    case 6:  channels = 4
    default: unreachable
    }

    Swag.require(samples.count == cast(u64, width) * cast(u64, height) * cast(u64, channels))

    var raw: ConcatBuffer
    if not interlace
    {
        for y in height
        {
            raw.addNative(0_u8)
            for x in width
            {
                let pixel = cast(u64, (y * width + x)) * cast(u64, channels)
                for c in channels
                {
                    addPngU16Be(ref raw, samples[pixel + cast(u64, c)])
                }
            }
        }
    }
    else
    {
        let startX: [7] s32 = [0, 4, 0, 2, 0, 1, 0]
        let startY: [7] s32 = [0, 0, 4, 0, 2, 0, 1]
        let stepX:  [7] s32 = [8, 8, 4, 4, 2, 2, 1]
        let stepY:  [7] s32 = [8, 8, 8, 4, 4, 2, 2]

        for pass in 7
        {
            if startX[pass] >= width or startY[pass] >= height
            {
                continue
            }

            for var y = startY[pass]; y < height; y += stepY[pass]
            {
                raw.addNative(0_u8)
                for var x = startX[pass]; x < width; x += stepX[pass]
                {
                    let pixel = cast(u64, (y * width + x)) * cast(u64, channels)
                    for c in channels
                    {
                        addPngU16Be(ref raw, samples[pixel + cast(u64, c)])
                    }
                }
            }
        }
    }

    var zlib:   Compress.ZLib
    let compressed = expect zlib.compress(nnBytes(raw.toSlice()), .Default)
    var result: ConcatBuffer
    addPngSignature(ref result)

    var ihdr: ConcatBuffer
    addPngU32Be(ref ihdr, cast(u32, width))
    addPngU32Be(ref ihdr, cast(u32, height))
    ihdr.addNative(16_u8)
    ihdr.addNative(colorType)
    ihdr.addNative(0_u8)
    ihdr.addNative(0_u8)
    ihdr.addNative(interlace ? 1_u8 : 0_u8)
    addPngChunk(ref result, "IHDR", nnBytes(ihdr.toSlice()))

    if transparency != null
    {
        var trns: ConcatBuffer
        for value in transparency
        {
            addPngU16Be(ref trns, value)
        }

        addPngChunk(ref result, "tRNS", nnBytes(trns.toSlice()))
    }

    addPngChunk(ref result, "IDAT", nnBytes(compressed.toSlice()))
    addPngChunk(ref result, "IEND", "")
    return result.toArray()
}

#test
{
    const Transparency: [6] u8 = [0, 1, 0, 2, 0, 3]
    const RawRow:       [7] u8 = [0, 0, 0, 0, 0, 0, 0]

    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, 300_000_000, 1, 16, 2)
    addPngChunk(ref encoded, "tRNS", Transparency)
    addPngImageData(ref encoded, RawRow)
    addPngChunk(ref encoded, "IEND", "")
    let bytes = encoded.toArray()

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("wide-transparent.png", nnBytes(bytes.toSlice())) } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    var options: DecodeOptions
    options.maxPixels       = 0
    options.maxDecodedBytes = 0
    errorOutcome            = {}
    catch { image = try Image.decode("wide-transparent.png", nnBytes(bytes.toSlice()), options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// A missing palette entry must fail in both the packed validation block and the scalar tail.
#test
{
    const Palette: [3] u8 = [10, 20, 30]
    for width in [1_u32, 16, 17]
    {
        var row: Array!{u8}
        row.resize(width + 1)
        row[width] = 3

        var encoded: ConcatBuffer
        addPngSignature(ref encoded)
        addPngHeader(ref encoded, width, 1, 8, 3)
        addPngChunk(ref encoded, "PLTE", Palette)
        addPngImageData(ref encoded, row.toSlice())
        addPngChunk(ref encoded, "IEND", "")
        assertPngDecodeFails("palette-index-out-of-range.png", ref encoded)
    }
}

// Reject structural errors before reading pixels or indexing palette data.
#test
{
    const trueColorRow: [4] u8 = [0, 10, 20, 30]
    const indexedRow:   [2] u8 = [0, 0]
    const palette:      [3] u8 = [10, 20, 30]
    const alpha:        [1] u8 = [127]

    var shortHeader: ConcatBuffer
    addPngSignature(ref shortHeader)
    var shortIHDR: [12] u8
    addPngChunk(ref shortHeader, "IHDR", shortIHDR)
    addPngChunk(ref shortHeader, "IEND", "")
    assertPngDecodeFails("short-ihdr.png", ref shortHeader)

    var truncatedChecksum: ConcatBuffer
    addPngSignature(ref truncatedChecksum)
    addPngHeader(ref truncatedChecksum, 1, 1, 8, 2)
    addPngU32Be(ref truncatedChecksum, 1)
    truncatedChecksum.addBytes("IDAT")
    truncatedChecksum.addNative(0_u8)
    assertPngDecodeFails("truncated-checksum.png", ref truncatedChecksum)

    var shortScanline: ConcatBuffer
    addPngSignature(ref shortScanline)
    addPngHeader(ref shortScanline, 1, 1, 8, 2)
    const shortRgbRow: [1] u8 = [0]
    addPngImageData(ref shortScanline, shortRgbRow)
    addPngChunk(ref shortScanline, "IEND", "")
    assertPngDecodeFails("short-scanline.png", ref shortScanline)

    var shortAdam7: ConcatBuffer
    addPngSignature(ref shortAdam7)
    addPngHeader(ref shortAdam7, 1, 1, 8, 2, true)
    addPngImageData(ref shortAdam7, shortRgbRow)
    addPngChunk(ref shortAdam7, "IEND", "")
    assertPngDecodeFails("short-adam7.png", ref shortAdam7)

    var hugeImage: ConcatBuffer
    addPngSignature(ref hugeImage)
    addPngHeader(ref hugeImage, 0xFFFFFFFF, 1, 8, 2)
    addPngImageData(ref hugeImage, trueColorRow)
    addPngChunk(ref hugeImage, "IEND", "")
    assertPngDecodeFails("huge.png", ref hugeImage)

    var unknownCritical: ConcatBuffer
    addPngSignature(ref unknownCritical)
    addPngHeader(ref unknownCritical, 1, 1, 8, 2)
    addPngChunk(ref unknownCritical, "ABCD", "")
    addPngImageData(ref unknownCritical, trueColorRow)
    addPngChunk(ref unknownCritical, "IEND", "")
    assertPngDecodeFails("unknown-critical.png", ref unknownCritical)

    var transparencyBeforePalette: ConcatBuffer
    addPngSignature(ref transparencyBeforePalette)
    addPngHeader(ref transparencyBeforePalette, 1, 1, 1, 3)
    addPngChunk(ref transparencyBeforePalette, "tRNS", alpha)
    addPngChunk(ref transparencyBeforePalette, "PLTE", palette)
    addPngImageData(ref transparencyBeforePalette, indexedRow)
    addPngChunk(ref transparencyBeforePalette, "IEND", "")
    assertPngDecodeFails("trns-before-plte.png", ref transparencyBeforePalette)

    var duplicateTransparency: ConcatBuffer
    addPngSignature(ref duplicateTransparency)
    addPngHeader(ref duplicateTransparency, 1, 1, 1, 3)
    addPngChunk(ref duplicateTransparency, "PLTE", palette)
    addPngChunk(ref duplicateTransparency, "tRNS", alpha)
    addPngChunk(ref duplicateTransparency, "tRNS", alpha)
    addPngImageData(ref duplicateTransparency, indexedRow)
    addPngChunk(ref duplicateTransparency, "IEND", "")
    assertPngDecodeFails("duplicate-trns.png", ref duplicateTransparency)

    var emptyPalette: ConcatBuffer
    addPngSignature(ref emptyPalette)
    addPngHeader(ref emptyPalette, 1, 1, 1, 3)
    addPngChunk(ref emptyPalette, "PLTE", "")
    addPngImageData(ref emptyPalette, indexedRow)
    addPngChunk(ref emptyPalette, "IEND", "")
    assertPngDecodeFails("empty-plte.png", ref emptyPalette)

    var nonEmptyEnd: ConcatBuffer
    addPngSignature(ref nonEmptyEnd)
    addPngHeader(ref nonEmptyEnd, 1, 1, 8, 2)
    addPngImageData(ref nonEmptyEnd, trueColorRow)
    addPngChunk(ref nonEmptyEnd, "IEND", alpha)
    assertPngDecodeFails("non-empty-iend.png", ref nonEmptyEnd)
}

// bKGD must be unique, precede IDAT, have the color type's sample layout, and follow PLTE for indexed images.
#test
{
    const grayRow:      [2] u8 = [0, 10]
    const trueColorRow: [4] u8 = [0, 10, 20, 30]
    const indexedRow:   [2] u8 = [0, 0]
    const palette:      [3] u8 = [10, 20, 30]
    const grayBg:       [2] u8 = [0, 12]
    const trueColorBg:  [6] u8 = [0, 10, 0, 20, 0, 30]
    const indexedBg:    [1] u8 = [0]
    const badGrayBg:    [1] u8 = [0]
    const badColorBg:   [2] u8 = [0, 1]
    const invalidIndex: [1] u8 = [1]

    var validGray: ConcatBuffer
    addPngSignature(ref validGray)
    addPngHeader(ref validGray, 1, 1, 8, 0)
    addPngChunk(ref validGray, "bKGD", grayBg)
    addPngImageData(ref validGray, grayRow)
    addPngChunk(ref validGray, "IEND", "")
    let grayImage = expect Image.decode("valid-gray-bkgd.png", nnBytes(validGray.toSlice()))
    Swag.require(grayImage.isValid())

    var validTrueColor: ConcatBuffer
    addPngSignature(ref validTrueColor)
    addPngHeader(ref validTrueColor, 1, 1, 8, 2)
    addPngChunk(ref validTrueColor, "bKGD", trueColorBg)
    addPngImageData(ref validTrueColor, trueColorRow)
    addPngChunk(ref validTrueColor, "IEND", "")
    let trueColorImage = expect Image.decode("valid-truecolor-bkgd.png", nnBytes(validTrueColor.toSlice()))
    Swag.require(trueColorImage.isValid())

    var validIndexed: ConcatBuffer
    addPngSignature(ref validIndexed)
    addPngHeader(ref validIndexed, 1, 1, 1, 3)
    addPngChunk(ref validIndexed, "PLTE", palette)
    addPngChunk(ref validIndexed, "bKGD", indexedBg)
    addPngImageData(ref validIndexed, indexedRow)
    addPngChunk(ref validIndexed, "IEND", "")
    let indexedImage = expect Image.decode("valid-indexed-bkgd.png", nnBytes(validIndexed.toSlice()))
    Swag.require(indexedImage.isValid())

    var duplicate: ConcatBuffer
    addPngSignature(ref duplicate)
    addPngHeader(ref duplicate, 1, 1, 8, 0)
    addPngChunk(ref duplicate, "bKGD", grayBg)
    addPngChunk(ref duplicate, "bKGD", grayBg)
    addPngImageData(ref duplicate, grayRow)
    addPngChunk(ref duplicate, "IEND", "")
    assertPngDecodeFails("duplicate-bkgd.png", ref duplicate)

    var afterData: ConcatBuffer
    addPngSignature(ref afterData)
    addPngHeader(ref afterData, 1, 1, 8, 0)
    addPngImageData(ref afterData, grayRow)
    addPngChunk(ref afterData, "bKGD", grayBg)
    addPngChunk(ref afterData, "IEND", "")
    assertPngDecodeFails("late-bkgd.png", ref afterData)

    var wrongGraySize: ConcatBuffer
    addPngSignature(ref wrongGraySize)
    addPngHeader(ref wrongGraySize, 1, 1, 8, 0)
    addPngChunk(ref wrongGraySize, "bKGD", badGrayBg)
    addPngImageData(ref wrongGraySize, grayRow)
    addPngChunk(ref wrongGraySize, "IEND", "")
    assertPngDecodeFails("bad-gray-bkgd-size.png", ref wrongGraySize)

    var wrongColorSize: ConcatBuffer
    addPngSignature(ref wrongColorSize)
    addPngHeader(ref wrongColorSize, 1, 1, 8, 2)
    addPngChunk(ref wrongColorSize, "bKGD", badColorBg)
    addPngImageData(ref wrongColorSize, trueColorRow)
    addPngChunk(ref wrongColorSize, "IEND", "")
    assertPngDecodeFails("bad-color-bkgd-size.png", ref wrongColorSize)

    var beforePalette: ConcatBuffer
    addPngSignature(ref beforePalette)
    addPngHeader(ref beforePalette, 1, 1, 1, 3)
    addPngChunk(ref beforePalette, "bKGD", indexedBg)
    addPngChunk(ref beforePalette, "PLTE", palette)
    addPngImageData(ref beforePalette, indexedRow)
    addPngChunk(ref beforePalette, "IEND", "")
    assertPngDecodeFails("bkgd-before-plte.png", ref beforePalette)

    var badPaletteIndex: ConcatBuffer
    addPngSignature(ref badPaletteIndex)
    addPngHeader(ref badPaletteIndex, 1, 1, 1, 3)
    addPngChunk(ref badPaletteIndex, "PLTE", palette)
    addPngChunk(ref badPaletteIndex, "bKGD", invalidIndex)
    addPngImageData(ref badPaletteIndex, indexedRow)
    addPngChunk(ref badPaletteIndex, "IEND", "")
    assertPngDecodeFails("bkgd-index-out-of-palette.png", ref badPaletteIndex)
}

// Decoder and encoder registries recognise PNG files.
#test
{
    Swag.require(Image.canLoad("in.png"))
    Swag.require(not Image.canLoad("in.unknown"))
    Swag.require(Image.canSave("out.png"))
}

// Load real 24-bit and 32-bit PNG fixtures.
#test
{
    assertLoadedPng("rgb.png", 660, 441, .RGB8, 194_u8, 205_u8, 201_u8, 255_u8)
    assertLoadedPng("rgba.png", 660, 441, .RGBA8, 194_u8, 205_u8, 201_u8, 255_u8)
}

// Decode non-interlaced grayscale PNGs with packed bit depths.
#test
{
    assertLoadedPng("basn0g01.png", 32, 32, .Gray8, 0_u8, 0_u8, 0_u8, 255_u8)
    assertLoadedPng("basn0g02.png", 32, 32, .Gray8, 255_u8, 255_u8, 255_u8, 255_u8)
    assertLoadedPng("basn0g04.png", 32, 32, .Gray8, 119_u8, 119_u8, 119_u8, 255_u8)
    assertLoadedPng("basn4a08.png", 32, 32, .GrayAlpha8, 0_u8, 0_u8, 0_u8, 0_u8)
}

// Grayscale RGB expansion preserves the final pixel on both sides of its packed-store threshold.
#test
{
    let scalarBytes = buildGrayscalePng(4095)
    let scalarImage = expect Image.decode("gray-rgb-scalar.png", nnBytes(scalarBytes.toSlice()), {})
    assertPngPixelAt(scalarImage, 0, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(scalarImage, 4094, 0, 254_u8, 254_u8, 254_u8, 255_u8)

    let packedBytes = buildGrayscalePng(4096)
    let packedImage = expect Image.decode("gray-rgb-packed.png", nnBytes(packedBytes.toSlice()), {})
    assertPngPixelAt(packedImage, 0, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(packedImage, 255, 0, 255_u8, 255_u8, 255_u8, 255_u8)
    assertPngPixelAt(packedImage, 256, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(packedImage, 4095, 0, 255_u8, 255_u8, 255_u8, 255_u8)
}

// Grayscale transparency preserves both channels across vector and row boundaries.
#test
{
    const Height = 3_u32
    for width in [1, 5, 6, 11, 15, 16, 17, 33, 183]
    {
        for value in [0, 7, 8, 15, 16, 74, 255]
        {
            let key   = cast(u8, value)
            let bytes = buildGrayscaleTransparencyPng(cast(u32, width), Height, key)
            let image = expect Image.decode("gray-transparency.png", nnBytes(bytes.toSlice()), {})
            Swag.require(image.pixelFormat == .GrayAlpha8)
            let rowBytes = cast(u64, width) * 2
            let rowCount = cast(u64, Height)
            for y in rowCount
            {
                let row = (rowCount - y - 1) * rowBytes
                for x in cast(u64, width)
                {
                    let gray  = cast(u8, (x + 37 * y) & 0xFF)
                    let alpha = gray == key ? 0_u8 : 255_u8
                    Swag.require(image.pixels[row + x * 2] == gray)
                    Swag.require(image.pixels[row + x * 2 + 1] == alpha)
                }
            }
        }
    }
}

// Grayscale-plus-alpha packing preserves both channels around its direct-store threshold.
#test
{
    let scalarBytes = buildGrayscaleAlphaPng(255)
    let scalarImage = expect Image.decode("gray-alpha-scalar.png", nnBytes(scalarBytes.toSlice()), {})
    assertPngPixelAt(scalarImage, 0, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(scalarImage, 254, 0, 254_u8, 254_u8, 254_u8, 1_u8)

    let packedBytes = buildGrayscaleAlphaPng(256)
    let packedImage = expect Image.decode("gray-alpha-packed.png", nnBytes(packedBytes.toSlice()), {})
    assertPngPixelAt(packedImage, 0, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(packedImage, 119, 0, 119_u8, 119_u8, 119_u8, 136_u8)
    assertPngPixelAt(packedImage, 255, 0, 255_u8, 255_u8, 255_u8, 0_u8)
}

// RGB transparency expansion preserves scalar and SIMD boundary pixels, including the tail.
#test
{
    let scalarBytes = buildRgbTransparencyPng(4095)
    let scalarImage = expect Image.decode("rgb-trns-scalar.png", nnBytes(scalarBytes.toSlice()), {})
    assertPngPixelAt(scalarImage, 0, 0, 1_u8, 2_u8, 3_u8, 255_u8)
    assertPngPixelAt(scalarImage, 17, 0, 37_u8, 91_u8, 173_u8, 0_u8)
    assertPngPixelAt(scalarImage, 4094, 0, 37_u8, 91_u8, 173_u8, 0_u8)

    let simdBytes = buildRgbTransparencyPng(4096)
    let simdImage = expect Image.decode("rgb-trns-simd.png", nnBytes(simdBytes.toSlice()), {})
    assertPngPixelAt(simdImage, 0, 0, 1_u8, 2_u8, 3_u8, 255_u8)
    assertPngPixelAt(simdImage, 17, 0, 37_u8, 91_u8, 173_u8, 0_u8)
    assertPngPixelAt(simdImage, 4095, 0, 37_u8, 91_u8, 173_u8, 0_u8)
}

// Consecutive Paeth rows preserve all bytes across four- and two-row batches,
// a row copied from above, and the final row restored on its own.
#test
{
    func checkRows(colorType: u8, bytesPerPixel: u64, format: PixelFormat)
    {
        const Width  = 25_u32
        const Height = 10_u32
        let rowBytes = cast(u64, Width) * bytesPerPixel
        let rowCount = cast(u64, Height)
        var original: Array!{u8}
        original.resize(rowCount * rowBytes)
        for i in original.count
        {
            original[i] = cast #bit(u8, (i * 91 + i / 7 * 39))
        }

        for x in rowBytes
        {
            original[2 * rowBytes + x] = original[rowBytes + x]
        }

        var raw: Array!{u8}
        for y in rowCount
        {
            raw.add(4)
            for x in rowBytes
            {
                let i       = y * rowBytes + x
                let hasLeft = x >= bytesPerPixel
                let left    = hasLeft ? original[i - bytesPerPixel] : 0_u8
                let up      = y ? original[i - rowBytes] : 0_u8
                let upLeft  = y and hasLeft ? original[i - rowBytes - bytesPerPixel] : 0_u8
                raw.add(original[i] - #wrap Png.filterPaeth(left, up, upLeft))
            }
        }

        var encoded: ConcatBuffer
        addPngSignature(ref encoded)
        addPngHeader(ref encoded, Width, Height, 8, colorType)
        addPngImageData(ref encoded, nnBytes(raw.toSlice()))
        addPngChunk(ref encoded, "IEND", "")
        let image = expect Image.decode("paeth-batches.png", nnBytes(encoded.toSlice()), {})
        Swag.require(image.pixelFormat == format)
        Swag.require(image.width == 25 and image.height == 10)
        for y in rowCount
        {
            let row = (rowCount - y - 1) * rowBytes
            for x in rowBytes
            {
                Swag.require(image.pixels[row + x] == original[y * rowBytes + x])
            }
        }
    }

    checkRows(0, 1, .Gray8)
    checkRows(4, 2, .GrayAlpha8)
    checkRows(2, 3, .RGB8)
}

// Decode Adam7-interlaced grayscale, true-color, and alpha PNGs.
#test
{
    assertLoadedPng("basi0g08.png", 32, 32, .Gray8, 28_u8, 28_u8, 28_u8, 255_u8)
    assertLoadedPng("basi2c08.png", 32, 32, .RGB8, 31_u8, 31_u8, 31_u8, 255_u8)
    assertLoadedPng("basi4a08.png", 32, 32, .GrayAlpha8, 0_u8, 0_u8, 0_u8, 0_u8)
    assertLoadedPng("basi6a08.png", 32, 32, .RGBA8, 0_u8, 32_u8, 255_u8, 0_u8)
}

// The last Adam7 pass reconstructs packed rows against the previous row in that pass.
#test
{
    const Width  = 5
    const Height = 5
    const Rows   = [
        0x00_u8, 0x00,                          // Pass 1
        0x00, 0x00,                             // Pass 2
        0x00, 0xA0,                             // Pass 3
        0x00, 0x80, 0x00, 0x00,                 // Pass 4
        0x00, 0x74,                             // Pass 5
        0x00, 0x70, 0x00, 0x80, 0x00, 0xD0,     // Pass 6
        0x00, 0xB1, 0x80, 0x02, 0x15, 0x40      // Pass 7 (None, Up)
        ]
    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, Width, Height, 2, 0, true)
    addPngImageData(ref encoded, Rows)
    addPngChunk(ref encoded, "IEND", "")

    let image = expect Image.decode("gray2-adam7.png", nnBytes(encoded.toSlice()), {})
    Swag.require(image.pixelFormat == .Gray8)
    for y in Height
    {
        for x in Width
        {
            let sample = cast(u8, (((x + 2 * y + y / 2) % 4) * 85))
            assertPngPixelAt(image, x, Height - y - 1, sample, sample, sample, 255_u8)
        }
    }
}

// Native 16-bit conversion handles unaligned vectors and every short tail
// without touching the surrounding bytes.
#test
{
    const Capacity = 160
    var source:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for count in 65_u64
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u64, i) * 53 + count * 7) & 255))
            actual[i]   = 0xA5
            expected[i] = 0xA5
        }

        for i in count
        {
            expected[3 + 2 * i] = source[2 + 2 * i]
            expected[4 + 2 * i] = source[1 + 2 * i]
        }

        Png.convert16Samples(ref source[1], ref actual[3], count)
        Swag.require(actual == expected)
    }
}

// Preserve high-depth color samples, while grayscale remains in its compact native channel count.
#test
{
    var gray: Array!{u16}
    gray.add(0x0000)
    gray.add(0x8080)
    gray.add(0xFFFF)

    let grayPng = buildPng16(3, 1, 0, false, gray.toSlice())
    let grayImg = expect Image.decode("gray16.png", nnBytes(grayPng.toSlice()), {})
    Swag.require(grayImg.pixelFormat == .Gray16)
    assertPngPixelAt(grayImg, 0, 0, 0_u8, 0_u8, 0_u8, 255_u8)
    assertPngPixelAt(grayImg, 1, 0, 128_u8, 128_u8, 128_u8, 255_u8)
    assertPngPixelAt(grayImg, 2, 0, 255_u8, 255_u8, 255_u8, 255_u8)

    var rgba: Array!{u16}
    rgba.add(0x1234)
    rgba.add(0x8080)
    rgba.add(0xFFFF)
    rgba.add(0x0101)

    let rgbaPng = buildPng16(1, 1, 6, false, rgba.toSlice())
    let rgbaImg = expect Image.decode("rgba16.png", nnBytes(rgbaPng.toSlice()), {})
    Swag.require(rgbaImg.pixelFormat == .RGBA16)
    assertPngPixelAt(rgbaImg, 0, 0, 18_u8, 128_u8, 255_u8, 1_u8)
    let rgbaRaw = cast([*] const u16, rgbaImg.pixels.storage())
    Swag.require(rgbaRaw[0] == 0x1234 and rgbaRaw[1] == 0x8080 and rgbaRaw[2] == 0xFFFF and rgbaRaw[3] == 0x0101)
}

// Gray transparency compares both bytes with disjoint and overlapping storage.
#test
{
    const Capacity = 300
    var source:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for count in 65_u64
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u64, i) * 31 + count * 7) & 255))
            actual[i]   = 0xA5
            expected[i] = 0xA5
        }

        for i in count
        {
            if (i % 3) == 0
            {
                source[1 + 2 * i] = 0x12
                source[2 + 2 * i] = 0x34
            }

            let equal = source[1 + 2 * i] == 0x12 and source[2 + 2 * i] == 0x34
            expected[3 + 4 * i] = source[2 + 2 * i]
            expected[4 + 4 * i] = source[1 + 2 * i]
            expected[5 + 4 * i] = equal ? 0 : 255
            expected[6 + 4 * i] = equal ? 0 : 255
        }

        Png.convertGray16Transparency(ref source[1], ref actual[3], count, 0x1234)
        Swag.require(actual == expected)

        for i in Capacity
        {
            actual[i] = 0xA5
        }

        let overlapping = ref actual[3 + 2 * count]
        Memory.copy(overlapping, ref source[1], 2 * count)
        Png.convertGray16Transparency(overlapping, ref actual[3], count, 0x1234)
        Swag.require(actual == expected)
    }
}

// Gray16 reconstruction and expansion share the output across odd Adam7 passes.
#test
{
    const Width  = 17_s32
    const Height = 9_s32
    const Key    = 0x1234_u16
    var samples: [Width * Height] u16
    for i in samples.count
    {
        samples[i] = cast(u16, (0x1200 | ((i * 13) & 255)))
    }

    samples[0] = Key
    samples[samples.count - 1] = Key
    let transparent: [1] u16 = [Key]
    let source = Swag.makeSlice(ref samples[0], samples.count)
    let key    = Swag.makeSlice(ref transparent[0], transparent.count)
    for interlace in [false, true]
    {
        let png   = buildPng16(Width, Height, 0, interlace, source, key)
        let image = expect Image.decode("gray16-alpha.png", nnBytes(png.toSlice()))
        Swag.require(image.pixelFormat == .GrayAlpha16 and image.width == Width and image.height == Height)
        let pixels = cast([*] const u16, image.pixels.storage())
        let width  = cast(u64, Width)
        let height = cast(u64, Height)
        for y in height
        {
            for x in width
            {
                let gray  = samples[y * width + x]
                let index = 2 * ((height - y - 1) * width + x)
                Swag.require(pixels[index] == gray)
                Swag.require(pixels[index + 1] == (gray == Key ? 0_u16 : 0xFFFF_u16))
            }
        }
    }
}

// RGB transparency tests whole 16-bit channels, including neighboring pixels
// that differ from the key in only one byte and every vector/tail boundary.
#test
{
    const Capacity = 320
    var source:   [Capacity] u8
    var actual:   [Capacity] u8
    var expected: [Capacity] u8
    for count in 35_u64
    {
        for i in Capacity
        {
            source[i]   = cast(u8, ((cast(u64, i) * 43 + count * 13) & 255))
            actual[i]   = 0xA5
            expected[i] = 0xA5
        }

        for i in count
        {
            if (i % 3) != 2
            {
                source[1 + 6 * i] = 0x12
                source[2 + 6 * i] = 0x34
                source[3 + 6 * i] = 0x80
                source[4 + 6 * i] = 0x01
                source[5 + 6 * i] = 0xFF
                source[6 + 6 * i] = (i % 3) == 0 ? 0xFF : 0xFE
            }

            let equal = source[1 + 6 * i] == 0x12 and
                        source[2 + 6 * i] == 0x34 and
                        source[3 + 6 * i] == 0x80 and
                        source[4 + 6 * i] == 0x01 and
                        source[5 + 6 * i] == 0xFF and
                        source[6 + 6 * i] == 0xFF
            for component in 3_u64
            {
                expected[3 + 8 * i + 2 * component] = source[2 + 6 * i + 2 * component]
                expected[4 + 8 * i + 2 * component] = source[1 + 6 * i + 2 * component]
            }

            expected[9 + 8 * i]  = equal ? 0 : 255
            expected[10 + 8 * i] = equal ? 0 : 255
        }

        Png.convertRgb16Transparency(ref source[1], ref actual[3], count, 0x1234, 0x8001, 0xFFFF)
        Swag.require(actual == expected)
    }
}

// The packed conversion handles native alpha, while grayscale transparency
// compares the complete 16-bit value before creating the alpha channel.
#test
{
    var alphaSamples: Array!{u16}
    for i in 18
    {
        alphaSamples.add(cast(u16, (0x1000 + i * 257)))
    }

    let alphaPng   = buildPng16(9, 1, 4, false, alphaSamples.toSlice())
    let alphaImage = expect Image.decode("gray-alpha16.png", nnBytes(alphaPng.toSlice()), {})
    Swag.require(alphaImage.pixelFormat == .GrayAlpha16)
    let alphaRaw = cast([*] const u16, alphaImage.pixels.storage())
    for i in 18
    {
        Swag.require(alphaRaw[i] == alphaSamples[i])
    }

    var graySamples: Array!{u16}
    graySamples.add(0x1234)
    graySamples.add(0x1235)
    var key: Array!{u16}
    key.add(0x1234)
    let grayPng   = buildPng16(2, 1, 0, false, graySamples.toSlice(), key.toSlice())
    let grayImage = expect Image.decode("gray16-trns.png", nnBytes(grayPng.toSlice()), {})
    Swag.require(grayImage.pixelFormat == .GrayAlpha16)
    let grayRaw = cast([*] const u16, grayImage.pixels.storage())
    Swag.require(grayRaw[0] == 0x1234 and grayRaw[1] == 0)
    Swag.require(grayRaw[2] == 0x1235 and grayRaw[3] == 0xFFFF)
}

// A 16-bit tRNS key compares the original samples before reduction to 8 bits.
#test
{
    var samples: Array!{u16}
    samples.add(0x1234)
    samples.add(0x5678)
    samples.add(0x9ABC)
    samples.add(0x1235)
    samples.add(0x5678)
    samples.add(0x9ABC)

    var key: Array!{u16}
    key.add(0x1234)
    key.add(0x5678)
    key.add(0x9ABC)

    let png = buildPng16(2, 1, 2, false, samples.toSlice(), key.toSlice())
    let img = expect Image.decode("rgb16-trns.png", nnBytes(png.toSlice()), {})
    Swag.require(img.pixelFormat == .RGBA16)
    Swag.require(img.pixels.buffer != null)
    let raw = cast([*] const u16, img.pixels.storage())
    Swag.require(raw[3] == 0_u16)
    Swag.require(raw[7] == 0xFFFF_u16)
}

// Gray8 expansion uses the same keyed sample for both its vector and scalar output.
#test
{
    const Width       = 17_u32
    const Key: [2] u8 = [0, 0x37]
    var row: ConcatBuffer
    row.addNative(0_u8)
    for i in Width
    {
        row.addNative((i & 1) != 0 ? 0x38_u8 : 0x37_u8)
    }

    var encoded: ConcatBuffer
    addPngSignature(ref encoded)
    addPngHeader(ref encoded, Width, 1, 8, 0)
    addPngChunk(ref encoded, "tRNS", Key)
    addPngImageData(ref encoded, nnBytes(row.toSlice()))
    addPngChunk(ref encoded, "IEND", "")

    let image = expect Image.decode("gray8-key.png", nnBytes(encoded.toSlice()))
    Swag.require(image.pixelFormat == .GrayAlpha8)
    for i in Width
    {
        Swag.require(image.pixels[2 * i] == ((i & 1) != 0 ? 0x38_u8 : 0x37_u8))
        Swag.require(image.pixels[2 * i + 1] == ((i & 1) != 0 ? 255_u8 : 0_u8))
    }
}

// RGB8 uses a scalar path on small images and a scalar tail after vectors. At the end
// of an overlapping conversion, all three bytes must still be read before writing.
#test
{
    const Key: [6] u8 = [0, 0x12, 0, 0x56, 0, 0x9A]
    for width in [5_u32, 4101]
    {
        var row: ConcatBuffer
        row.addNative(0_u8)
        for i in width
        {
            row.addNative(0x12_u8)
            row.addNative(0x56_u8)
            row.addNative((i & 1) != 0 ? 0x9B_u8 : 0x9A_u8)
        }

        var encoded: ConcatBuffer
        addPngSignature(ref encoded)
        addPngHeader(ref encoded, width, 1, 8, 2)
        addPngChunk(ref encoded, "tRNS", Key)
        let bytes = row.toArray()
        addPngImageData(ref encoded, bytes.toSlice())
        addPngChunk(ref encoded, "IEND", "")

        let image = expect Image.decode("rgb8-key.png", nnBytes(encoded.toSlice()))
        Swag.require(image.pixelFormat == .RGBA8)
        for i in width
        {
            Swag.require(image.pixels[4 * i] == 0x12 and image.pixels[4 * i + 1] == 0x56)
            Swag.require(image.pixels[4 * i + 2] == ((i & 1) != 0 ? 0x9B_u8 : 0x9A_u8))
            Swag.require(image.pixels[4 * i + 3] == ((i & 1) != 0 ? 255_u8 : 0_u8))
        }
    }
}

// RGB16 transparency compares complete colors across vectors, tails, and Adam7 passes.
#test
{
    const Width  = 17_s32
    const Height = 9_s32
    let width  = cast(u64, Width)
    let height = cast(u64, Height)

    var samples: Array!{u16}
    for i in width * height
    {
        samples.add(0x1234)
        samples.add(0x8001)
        samples.add((i & 1) != 0 ? 0xFFFE_u16 : 0xFFFF_u16)
    }

    var key: Array!{u16}
    key.add(0x1234)
    key.add(0x8001)
    key.add(0xFFFF)
    for interlace in [false, true]
    {
        let png   = buildPng16(Width, Height, 2, interlace, samples.toSlice(), key.toSlice())
        let image = expect Image.decode("rgb16-trns-vector.png", nnBytes(png.toSlice()))
        Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .RGBA16)
        let raw = cast([*] const u16, image.pixels.storage())
        for y in height
        {
            for x in width
            {
                let source = y * width + x
                let target = (height - y - 1) * width + x
                for channel in 3_u64
                {
                    Swag.require(raw[4 * target + channel] == samples[3 * source + channel])
                }

                Swag.require(raw[4 * target + 3] == ((source & 1) != 0 ? 0xFFFF_u16 : 0_u16))
            }
        }
    }
}

// Decode every Adam7 pass for a 16-bit RGB image and preserve pixel placement.
#test
{
    const Width  = 5
    const Height = 5

    var samples: Array!{u16}
    for y in Height
    {
        for x in Width
        {
            samples.add(cast(u16, (10 + x + y * Width)) * 257)
            samples.add(cast(u16, (50 + x * 2 + y)) * 257)
            samples.add(cast(u16, (100 + x + y * 3)) * 257)
        }
    }

    let png = buildPng16(Width, Height, 2, true, samples.toSlice())
    let img = expect Image.decode("rgb16-adam7.png", nnBytes(png.toSlice()), {})
    Swag.require(img.pixelFormat == .RGB16)

    for y in Height
    {
        for x in Width
        {
            assertPngPixelAt(img, x, Height - y - 1, cast(u8, (10 + x + y * Width)), cast(u8, (50 + x * 2 + y)), cast(u8, (100 + x + y * 3)), 255_u8)
        }
    }
}

// Sub-16-bit grayscale and true-color tRNS keys must fit the source sample range.
#test
{
    const GrayRaw: [2] u8 = [0, 10]
    const GrayKey: [2] u8 = [1, 10]
    var badGray: ConcatBuffer
    addPngSignature(ref badGray)
    addPngHeader(ref badGray, 1, 1, 8, 0)
    addPngChunk(ref badGray, "tRNS", GrayKey)
    addPngImageData(ref badGray, GrayRaw)
    addPngChunk(ref badGray, "IEND", "")
    assertPngDecodeFails("bad-gray-key.png", ref badGray)

    const RgbRaw: [4] u8 = [0, 10, 0, 0]
    const RgbKey: [6] u8 = [1, 10, 0, 0, 0, 0]
    var badRgb: ConcatBuffer
    addPngSignature(ref badRgb)
    addPngHeader(ref badRgb, 1, 1, 8, 2)
    addPngChunk(ref badRgb, "tRNS", RgbKey)
    addPngImageData(ref badRgb, RgbRaw)
    addPngChunk(ref badRgb, "IEND", "")
    assertPngDecodeFails("bad-rgb-key.png", ref badRgb)

    const ValidRaw: [2] u8 = [0, 255]
    const ValidKey: [2] u8 = [0, 255]
    var validGray: ConcatBuffer
    addPngSignature(ref validGray)
    addPngHeader(ref validGray, 1, 1, 8, 0)
    addPngChunk(ref validGray, "tRNS", ValidKey)
    addPngImageData(ref validGray, ValidRaw)
    addPngChunk(ref validGray, "IEND", "")
    let image = expect Image.decode("gray-key-limit.png", nnBytes(validGray.toSlice()), {})
    Swag.require(image.pixelFormat == .GrayAlpha8)
    let pixel = cast([*] const u8, image.pixels.storage())
    Swag.require(pixel[0] == 255 and pixel[1] == 0)
}

// Full one-bit palettes expand directly from packed rows, including the partial last byte.
#test
{
    const Width           = 515
    const Height          = 131
    const Palette: [6] u8 = [17, 59, 143, 237, 178, 71]
    const Alpha:   [1] u8 = [42]
    const RowBytes        = (Width + 7) / 8

    var rows: ConcatBuffer
    for y in Height
    {
        rows.addNative(0_u8)
        for byte in RowBytes
        {
            rows.addNative(((y + byte) & 1) ? 0x55_u8 : 0xAA_u8)
        }
    }

    rows.makeLinear()

    for hasAlpha in [false, true]
    {
        var encoded: ConcatBuffer
        addPngSignature(ref encoded)
        addPngHeader(ref encoded, Width, Height, 1, 3)
        addPngChunk(ref encoded, "PLTE", Palette)
        if hasAlpha
        {
            addPngChunk(ref encoded, "tRNS", Alpha)
        }

        addPngImageData(ref encoded, nnBytes(rows.toSlice()))
        addPngChunk(ref encoded, "IEND", "")
        let image = expect Image.decode("one-bit-table.png", nnBytes(encoded.toSlice()))
        assertImage(image, Width, Height, hasAlpha ? .RGBA8 : .RGB8)
        for y in Height
        {
            for x in Width
            {
                let sample = 1 - ((x + (x / 8) + y) & 1)
                let color  = image.pixelColor(x, y)
                Swag.require(color.r == Palette[3 * sample] and
                             color.g == Palette[3 * sample + 1] and
                             color.b == Palette[3 * sample + 2] and
                             color.a == (hasAlpha and not sample ? 42 : 255))
            }
        }
    }
}

// Decode palette and tRNS transparency chunks.
#test
{
    let pal = expect Image.load(getTestFixturePath("paletted.png"))
    Swag.require(pal.width == 34)
    Swag.require(pal.height == 24)
    Swag.require(pal.pixelFormat == .RGBA8)
    assertPngPixelAt(pal, 10, 0, 83_u8, 56_u8, 70_u8, 255_u8)

    let grayKey = expect Image.load(getTestFixturePath("tbbn0g04.png"))
    Swag.require(grayKey.pixelFormat == .GrayAlpha8)
    assertPngPixelAt(grayKey, 15, 1, 238_u8, 238_u8, 238_u8, 255_u8)

    let rgbKey = expect Image.load(getTestFixturePath("tbrn2c08.png"))
    Swag.require(rgbKey.pixelFormat == .RGBA8)
    assertPngPixelAt(rgbKey, 0, 0, 255_u8, 255_u8, 255_u8, 0_u8)
}

// Palette RGBA expansion preserves byte order and implicit opaque alpha on both sides of its packed-table threshold.
#test
{
    let scalarBytes = buildPalettedPng(511)
    let scalarImage = expect Image.decode("palette-scalar.png", nnBytes(scalarBytes.toSlice()), {})
    assertPngPixelAt(scalarImage, 0, 0, 1_u8, 2_u8, 3_u8, 4_u8)
    assertPngPixelAt(scalarImage, 1, 0, 10_u8, 20_u8, 30_u8, 40_u8)
    assertPngPixelAt(scalarImage, 2, 0, 200_u8, 150_u8, 100_u8, 255_u8)

    let packedBytes = buildPalettedPng(512)
    let packedImage = expect Image.decode("palette-packed.png", nnBytes(packedBytes.toSlice()), {})
    assertPngPixelAt(packedImage, 0, 0, 1_u8, 2_u8, 3_u8, 4_u8)
    assertPngPixelAt(packedImage, 1, 0, 10_u8, 20_u8, 30_u8, 40_u8)
    assertPngPixelAt(packedImage, 2, 0, 200_u8, 150_u8, 100_u8, 255_u8)
    assertPngPixelAt(packedImage, 511, 0, 10_u8, 20_u8, 30_u8, 40_u8)
}

// Opaque RGB palette expansion preserves three-byte packing around the overlapping-store threshold.
#test
{
    let scalarBytes = buildPalettedPng(511, false)
    let scalarImage = expect Image.decode("palette-rgb-scalar.png", nnBytes(scalarBytes.toSlice()), {})
    Swag.require(scalarImage.pixelFormat == .RGB8)
    assertPngPixelAt(scalarImage, 0, 0, 1_u8, 2_u8, 3_u8, 255_u8)
    assertPngPixelAt(scalarImage, 1, 0, 10_u8, 20_u8, 30_u8, 255_u8)
    assertPngPixelAt(scalarImage, 2, 0, 200_u8, 150_u8, 100_u8, 255_u8)

    let packedBytes = buildPalettedPng(512, false)
    let packedImage = expect Image.decode("palette-rgb-packed.png", nnBytes(packedBytes.toSlice()), {})
    Swag.require(packedImage.pixelFormat == .RGB8)
    assertPngPixelAt(packedImage, 0, 0, 1_u8, 2_u8, 3_u8, 255_u8)
    assertPngPixelAt(packedImage, 1, 0, 10_u8, 20_u8, 30_u8, 255_u8)
    assertPngPixelAt(packedImage, 2, 0, 200_u8, 150_u8, 100_u8, 255_u8)
    assertPngPixelAt(packedImage, 511, 0, 10_u8, 20_u8, 30_u8, 255_u8)
}

// Decode with decodePixels=false: metadata fields are populated but no pixel buffer is allocated.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("rgb.png"))
    var opts: DecodeOptions
    opts.decodePixels = false

    let img = expect Image.decode("meta.png", bytes.toSlice(), opts)
    Swag.require(img.width == 660)
    Swag.require(img.height == 441)
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(not img.isValid())
}

// PNG text metadata must survive a normal decode with pixels enabled.
#test
{
    let path = makeTempPngPath()
    defer discard catch File.delete(path.toString())
    var src = Image.create(2, 1, .RGB8)
    fillSolidPngImage(ref src, 1_u8, 2_u8, 3_u8, 255_u8)

    var md: ImageMetadata
    md.tag   = "Editor.SourceFile"
    md.value = "drawing.editor"
    src.metadata.add(md)

    expect src.save(path.toString())
    let img = expect Image.load(path.toString())
    Swag.require(img.isValid())
    Swag.require(img.metadata.count == 1)
    Swag.require(img.metadata[0].isTag("Editor.SourceFile"))
    Swag.require(cast(string, img.metadata[0].toSlice()) == "drawing.editor")
}

// PNG tEXt keywords outside the format's byte and spacing rules are rejected, while valid text
// metadata still round-trips.
#test
{
    var image = Image.create(1, 1, .RGB8)
    var longTag: ImageMetadata
    longTag.tag.resize(80)
    for index in longTag.tag.count
    {
        longTag.tag[index] = 'a'
    }

    longTag.value = "value"
    image.metadata.add(longTag)
    var encoded:      ConcatBuffer
    var errorOutcome: Swag.Error
    catch { encoded = try image.encode("long-keyword.png") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    var nulTag: ImageMetadata
    const TagWithNul: [3] u8 = ['A', 0, 'B']
    nulTag.tag   = cast(string, Swag.makeSlice(ref TagWithNul[0], TagWithNul.count))
    nulTag.value = "value"
    image.metadata.clear()
    image.metadata.add(nulTag)
    errorOutcome = {}
    catch { encoded = try image.encode("nul-keyword.png") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    var controlTag: ImageMetadata
    const TagWithControl: [3] u8 = ['A', 1, 'B']
    controlTag.tag   = cast(string, Swag.makeSlice(ref TagWithControl[0], TagWithControl.count))
    controlTag.value = "value"
    image.metadata.clear()
    image.metadata.add(controlTag)
    errorOutcome = {}
    catch { encoded = try image.encode("control-keyword.png") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    var validTag: ImageMetadata
    validTag.tag   = "Editor.SourceFile"
    validTag.value = "drawing.editor"
    image.metadata.clear()
    image.metadata.add(validTag)
    encoded = expect image.encode("valid-keyword.png")
    let decoded = expect Image.decode("valid-keyword.png", encoded.toSlice())
    Swag.require(decoded.metadata.count == 1 and decoded.metadata[0].isTag("Editor.SourceFile"))
    Swag.require(cast(string, decoded.metadata[0].toSlice()) == "drawing.editor")

    var boundaryTag: ImageMetadata
    boundaryTag.tag.resize(79)
    for index in boundaryTag.tag.count
    {
        boundaryTag.tag[index] = 'a'
    }

    boundaryTag.value = "boundary"
    image.metadata.clear()
    image.metadata.add(boundaryTag)
    encoded = expect image.encode("boundary-keyword.png")
    let boundaryDecoded = expect Image.decode("boundary-keyword.png", encoded.toSlice())
    Swag.require(boundaryDecoded.metadata.count == 1 and boundaryDecoded.metadata[0].tag.count == 79)
    Swag.require(cast(string, boundaryDecoded.metadata[0].toSlice()) == "boundary")
}

#test
{
    var image = Image.create(1, 1, .RGB8)
    var metadata: ImageMetadata
    metadata.tag = "EmptyText"
    image.metadata.add(metadata)

    let encoded = expect image.encode("empty-text.png")
    let decoded = expect Image.decode("empty-text.png", encoded.toSlice())
    Swag.require(decoded.metadata.count == 1)
    Swag.require(decoded.metadata[0].isTag("EmptyText"))
    Swag.require(decoded.metadata[0].value.isEmpty())
}

// Invalid and truncated buffers should fail without producing an image.
#test
{
    let bad: [8] u8 = [0, 1, 2, 3, 4, 5, 6, 7]
    var img: Image
    var err11Outcome: Swag.Error
    catch { img = try Image.decode("bad.png", Swag.makeSlice(ref bad[0], bad.count), {}) } into err11Outcome
    let err11 = err11Outcome.value()
    Swag.require(err11 != null)

    let bytes = expect File.readAllBytes(getTestFixturePath("rgb.png"))
    var err13Outcome: Swag.Error
    catch { img = try Image.decode("truncated.png", Swag.makeSlice(bytes.buffer, 32), {}) } into err13Outcome
    let err13 = err13Outcome.value()
    Swag.require(err13 != null)
}

// Encode native grayscale, 8-bit color, and 16-bit color without widening or reducing samples.
#test
{
    var gray = Image.create(3, 2, .Gray8)
    for i in gray.byteCount
    {
        gray.pixels.storage()[i] = cast(u8, (i * 41))
    }

    assertEncodedPngRoundtrip(gray, .Gray8)

    var grayAlpha = Image.create(3, 2, .GrayAlpha8)
    for i in grayAlpha.byteCount
    {
        grayAlpha.pixels.storage()[i] = cast(u8, (i * 19))
    }

    assertEncodedPngRoundtrip(grayAlpha, .GrayAlpha8)

    var gray16 = Image.create(3, 2, .Gray16)
    for i in gray16.byteCount
    {
        gray16.pixels.storage()[i] = cast(u8, (i * 23))
    }

    assertEncodedPngRoundtrip(gray16, .Gray16)

    var grayAlpha16 = Image.create(3, 2, .GrayAlpha16)
    for i in grayAlpha16.byteCount
    {
        grayAlpha16.pixels.storage()[i] = cast(u8, (i * 11))
    }

    assertEncodedPngRoundtrip(grayAlpha16, .GrayAlpha16)

    var rgb = Image.create(2, 2, .RGB8)
    rgb.clear()
    let rgbBuf = rgb.pixels.storage()
    rgbBuf[0]  = 10_u8
    rgbBuf[1]  = 20_u8
    rgbBuf[2]  = 30_u8
    rgbBuf[9]  = 100_u8
    rgbBuf[10] = 110_u8
    rgbBuf[11] = 120_u8
    assertEncodedPngRoundtrip(rgb, .RGB8)

    var rgba = Image.create(2, 2, .RGBA8)
    rgba.clear()
    let rgbaBuf = rgba.pixels.storage()
    rgbaBuf[0]  = 1_u8
    rgbaBuf[1]  = 2_u8
    rgbaBuf[2]  = 3_u8
    rgbaBuf[3]  = 4_u8
    rgbaBuf[12] = 200_u8
    rgbaBuf[13] = 201_u8
    rgbaBuf[14] = 202_u8
    rgbaBuf[15] = 203_u8
    assertEncodedPngRoundtrip(rgba, .RGBA8)

    var rgb16    = Image.create(2, 2, .RGB16)
    let rgb16Buf = cast([*] u16, rgb16.pixels.storage())
    for i in 12
    {
        rgb16Buf[i] = cast(u16, (i * 5003))
    }

    assertEncodedPngRoundtrip(rgb16, .RGB16)

    var rgba16    = Image.create(2, 2, .RGBA16)
    let rgba16Buf = cast([*] u16, rgba16.pixels.storage())
    for i in 16
    {
        rgba16Buf[i] = cast(u16, (i * 4001))
    }

    assertEncodedPngRoundtrip(rgba16, .RGBA16)
}

// Encode BGR/BGRA source images by swapping R/B into PNG's RGB component order.
#test
{
    var bgr    = Image.create(1, 1, .BGR8)
    let bgrBuf = bgr.pixels.storage()
    bgrBuf[0] = 30_u8
    bgrBuf[1] = 20_u8
    bgrBuf[2] = 10_u8

    let bgrEncoded = expect bgr.encode("memory.png")
    let bgrDecoded = expect Image.decode("bgr.png", nnBytes(bgrEncoded.toSlice()), {})
    Swag.require(bgrDecoded.pixelFormat == .RGB8)
    assertPngPixelAt(bgrDecoded, 0, 0, 10_u8, 20_u8, 30_u8, 255_u8)

    var bgra    = Image.create(1, 1, .BGRA8)
    let bgraBuf = bgra.pixels.storage()
    bgraBuf[0] = 7_u8
    bgraBuf[1] = 8_u8
    bgraBuf[2] = 9_u8
    bgraBuf[3] = 10_u8

    let bgraEncoded = expect bgra.encode("memory.png")
    let bgraDecoded = expect Image.decode("bgra.png", nnBytes(bgraEncoded.toSlice()), {})
    Swag.require(bgraDecoded.pixelFormat == .RGBA8)
    assertPngPixelAt(bgraDecoded, 0, 0, 9_u8, 8_u8, 7_u8, 10_u8)
}

// Encode with explicit PNG options and round-trip the written bytes through the decoder.
#test
{
    let path = makeTempPngPath()
    defer discard catch File.delete(path.toString())
    var src = Image.create(3, 2, .RGB8)
    fillSolidPngImage(ref src, 24_u8, 48_u8, 96_u8, 255_u8)

    var opts: Png.EncodeOptions
    opts.filtering        = false
    opts.compressionLevel = .NoCompression

    let sourceChecksum = Hash.Crc64.compute(src.pixels.toSlice())
    let cb = expect src.encode("memory.png", opts)
    Swag.require(Hash.Crc64.compute(src.pixels.toSlice()) == sourceChecksum)
    discard expect File.writeAllBytes(path.toString(), cb)
    let img = expect Image.load(path.toString())
    Swag.require(img.pixelFormat == .RGB8)
    Swag.require(Memory.compare(src.pixels.storage(), img.pixels.storage(), src.pixels.count) == 0)
}

// Default options enable filtering and Deflate compression, unlike an explicit
// stored stream.
#test
{
    var src = Image.create(64, 64, .RGB8)
    fillSolidPngImage(ref src, 24_u8, 48_u8, 96_u8, 255_u8)

    let sourceChecksum = Hash.Crc64.compute(src.pixels.toSlice())
    let compressed     = expect src.encode("memory.png")
    Swag.require(Hash.Crc64.compute(src.pixels.toSlice()) == sourceChecksum)
    var options: Png.EncodeOptions
    options.filtering        = false
    options.compressionLevel = .NoCompression

    let stored = expect src.encode("memory.png", options)
    Swag.require(compressed.count() < stored.count())

    compressed.makeLinear()
    let decoded = expect Image.decode("default-options.png", nnBytes(compressed.toSlice()), {})
    Swag.require(Memory.compare(src.pixels.storage(), decoded.pixels.storage(), src.pixels.count) == 0)
}

// Encode Adam7-interlaced RGB and BGRA images, including odd dimensions that
// exercise every pass, and round-trip them through the decoder.
#test
{
    var options: Png.EncodeOptions
    options.interlace = true

    var rgb    = Image.create(9, 7, .RGB8)
    let rgbBuf = rgb.pixels.storage()
    for y in rgb.height
    {
        for x in rgb.width
        {
            let offset = cast(u64, (y * rgb.width + x)) * 3
            rgbBuf[offset]     = cast(u8, (x * 17 + y))
            rgbBuf[offset + 1] = cast(u8, (x + y * 19))
            rgbBuf[offset + 2] = cast(u8, (x * 7 + y * 11))
        }
    }

    let cb       = expect rgb.encode("memory.png", options)
    let rgbBytes = nnBytes(cb.toSlice())
    Swag.require(rgbBytes[28] == 1_u8)

    let decoded = expect Image.decode("adam7-rgb.png", rgbBytes, {})
    Swag.require(decoded.pixelFormat == .RGB8)
    Swag.require(Memory.compare(rgb.pixels.storage(), decoded.pixels.storage(), rgb.pixels.count) == 0)

    var bgra    = Image.create(9, 7, .BGRA8)
    let bgraBuf = bgra.pixels.storage()
    for y in bgra.height
    {
        for x in bgra.width
        {
            let offset = cast(u64, (y * bgra.width + x)) * 4
            bgraBuf[offset]     = cast(u8, (10 + x))
            bgraBuf[offset + 1] = cast(u8, (20 + y))
            bgraBuf[offset + 2] = cast(u8, (30 + x + y))
            bgraBuf[offset + 3] = cast(u8, (40 + x * 3 + y * 5))
        }
    }

    let bgraEncoded = expect bgra.encode("memory.png", options)
    let bgraBytes   = nnBytes(bgraEncoded.toSlice())
    Swag.require(bgraBytes[28] == 1_u8)

    let bgraDecoded = expect Image.decode("adam7-bgra.png", bgraBytes, {})
    Swag.require(bgraDecoded.pixelFormat == .RGBA8)
    let decodedBuf = bgraDecoded.pixels.storage()
    for i in cast(u64, bgra.width) * cast(u64, bgra.height)
    {
        let offset = i * 4
        Swag.require(decodedBuf[offset] == bgraBuf[offset + 2])
        Swag.require(decodedBuf[offset + 1] == bgraBuf[offset + 1])
        Swag.require(decodedBuf[offset + 2] == bgraBuf[offset])
        Swag.require(decodedBuf[offset + 3] == bgraBuf[offset + 3])
    }
}
