#global private

using Core, Core.Errors, Pixel

// Compares a decode against FFmpeg's, with the tolerance the format itself allows.
//
// Part 2 does not state a bit-exact inverse transform: clause A.1 requires only that a decoder
// stay within a stated accuracy, so two conforming decoders differ in the last level and the
// difference accumulates along a chain of predicted pictures. What a defect produces is not that:
// it is a block, a row, or a whole picture that is wrong. The measure is therefore the mean
// absolute difference over the sequence, plus a ceiling on any single sample.
func mpeg4AssertStream(name: string, container: string, width, height: s32, frameCount: u64, meanLimit: f64, worstLimit: s32)
{
    var reader = expect Reader.open(videoFixturePath(Format.toString("%.%", name, container).toString()))
    Swag.require(reader.width() == width and reader.height() == height)

    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", name).toString()).toString())
    let bytes     = reference.toSlice()
    let lumaSize  = cast(u64, width) * cast(u64, height)
    let chromaW   = cast(u64, ((width + 1) / 2))
    let chromaH   = cast(u64, ((height + 1) / 2))
    let frameSize = lumaSize + chromaW * chromaH * 2
    Swag.require(bytes.count >= frameSize * frameCount)

    var total        = 0.0_f64
    var count        = 0_u64
    var worst        = 0_s32
    var totalChromaB = 0.0_f64
    var totalChromaR = 0.0_f64
    var chromaCount  = 0_u64
    var worstChromaB = 0_s32
    var worstChromaR = 0_s32
    var frame: PlanarFrame
    for index in frameCount
    {
        expect reader.decodeFramePlanesInto(ref frame, index)
        Swag.require(frame.width == width and frame.height == height)
        Swag.require(frame.strideLuma == width and frame.strideChroma == cast(s32, chromaW))

        let base = index * frameSize
        for y in cast(u64, height)
        {
            for x in cast(u64, width)
            {
                let got        = cast(s32, frame.luma[y * cast(u64, frame.strideLuma) + x])
                let want       = cast(s32, bytes[base + y * cast(u64, width) + x])
                let difference = Math.abs(got - want)
                total += cast(f64, difference)
                worst = Math.max(worst, difference)
                count += 1
            }
        }

        let chromaBaseB = base + lumaSize
        let chromaBaseR = chromaBaseB + chromaW * chromaH
        for y in chromaH
        {
            for x in chromaW
            {
                let chromaIndex = y * cast(u64, frame.strideChroma) + x
                let expectedB   = cast(s32, bytes[chromaBaseB + y * chromaW + x])
                let expectedR   = cast(s32, bytes[chromaBaseR + y * chromaW + x])
                let differenceB = Math.abs(cast(s32, frame.chromaB[chromaIndex]) - expectedB)
                let differenceR = Math.abs(cast(s32, frame.chromaR[chromaIndex]) - expectedR)
                totalChromaB += cast(f64, differenceB)
                totalChromaR += cast(f64, differenceR)
                worstChromaB = Math.max(worstChromaB, differenceB)
                worstChromaR = Math.max(worstChromaR, differenceR)
                chromaCount  += 1
            }
        }
    }

    let mean        = total / cast(f64, count)
    let meanChromaB = totalChromaB / cast(f64, chromaCount)
    let meanChromaR = totalChromaR / cast(f64, chromaCount)
    if mean > meanLimit or
       worst > worstLimit or
       meanChromaB > meanLimit or
       worstChromaB > worstLimit or
       meanChromaR > meanLimit or
       worstChromaR > worstLimit
    {
        Swag.print("mpeg4 ", name, ": Y mean ", mean, " worst ", worst, "; Cb mean ", meanChromaB, " worst ", worstChromaB, "; Cr mean ", meanChromaR, " worst ", worstChromaR, " over ", count, " luma and ", chromaCount, " chroma samples per plane\n")
    }

    Swag.require(mean <= meanLimit)
    Swag.require(worst <= worstLimit)
    Swag.require(meanChromaB <= meanLimit)
    Swag.require(worstChromaB <= worstLimit)
    Swag.require(meanChromaR <= meanLimit)
    Swag.require(worstChromaR <= worstLimit)
}

// Finds the VOL marker bit after its shape field, following the optional header fields first.
func mpeg4VolMarkerBit(bytes: [..] const u8, bodyOffset: u64)->u64
{
    var reader = Mpeg4.BitReader.create(bytes[bodyOffset until bytes.count])
    discard reader.bit()
    discard reader.read(8)
    if reader.bit() != 0
    {
        discard reader.read(4)
        discard reader.read(3)
    }

    if reader.read(4) == 15
    {
        discard reader.read(16)
    }

    if reader.bit() != 0
    {
        discard reader.read(2)
        discard reader.bit()
        if reader.bit() != 0
        {
            for 3
            {
                discard reader.read(15)
                discard reader.bit()
            }

            discard reader.read(3)
            discard reader.read(11)
            discard reader.bit()
            discard reader.read(15)
            discard reader.bit()
        }
    }

    discard reader.read(2)
    return bodyOffset * 8 + reader.bitPos
}

// Finds the first chroma_format bit of the optional VOL control parameters.
func mpeg4VolChromaFormatBit(bytes: [..] const u8, bodyOffset: u64)->u64
{
    var reader = Mpeg4.BitReader.create(bytes[bodyOffset until bytes.count])
    discard reader.bit()
    discard reader.read(8)
    if reader.bit() != 0
    {
        discard reader.read(4)
        discard reader.read(3)
    }

    if reader.read(4) == 15
    {
        discard reader.read(16)
    }

    if reader.bit() == 0
    {
        return Swag.U64.Max
    }

    return bodyOffset * 8 + reader.bitPos
}

// Start code lookahead must accept a full code across a vector boundary and ignore a partial tail.
#test
{
    const Length = 80_u64
    var bytes: [Length] u8
    for prefix in [0_u64, 1, 15, 16, 17, 31, 32, 60, 63, 64, 76]
    {
        Memory.set(ref bytes[0], 0x55, Length)
        bytes[prefix]     = 0
        bytes[prefix + 1] = 0
        bytes[prefix + 2] = 1
        bytes[prefix + 3] = 0xB6

        for at in prefix + 1
        {
            Swag.require(Mpeg4.nextStartCode(bytes, at) == prefix)
        }

        Swag.require(Mpeg4.nextStartCode(bytes, prefix + 1) == Length)
        Swag.require(Mpeg4.nextStartCode(bytes[until prefix + 3], 0) == prefix + 3)
    }
}

// Word reads match the bit reader at every alignment, including reads past the payload.
#test
{
    const Bytes: [7] u8 = [0xA6, 0x30, 0xFC, 0x49, 0x01, 0x87, 0xBE]
    for size in 0_u64 to Bytes.count
    {
        for offset in 0_u64 to size * 8 + 1
        {
            for width in 0_u32 to 32_u32
            {
                var reader = Mpeg4.BitReader.create(Bytes[until size])
                reader.bitPos = offset
                var scalar   = reader
                var expected = 0_u32
                for width
                {
                    expected = (expected << 1) | scalar.bit()
                }

                Swag.require(reader.read(width) == expected)
                Swag.require(reader.bitPos == offset + width)
                Swag.require(reader.overran() == scalar.overran())
            }
        }
    }
}

// A constant intra block must match both passes of the transform and the final byte clamp.
#test
{
    func check(dc: s32)
    {
        var block:   [64] s32
        var samples: [64] s16
        block[0] = dc
        Mpeg4.inverseTransform(ref block, ref samples)
        let actual = Mpeg4.dcSample(dc)
        for value in samples
        {
            Swag.require(actual == cast(u8, Math.clamp(cast(s32, value), 0_s32, 255_s32)))
        }
    }

    for coefficient in Mpeg4.CoefficientFloor to Mpeg4.CoefficientCeil
    {
        check(coefficient)
    }

    check(-94_208)
    check(94_162)
}

// One pass of the reference transform over eight values `stride` apart. The row pass rounds by
// half its shift; the column pass carries its rounding as a bias on the first value.
func mpeg4ReferencePass(values: [*] s32, stride: u64, shift: u32, rounding, bias: s32)
{
    const W1 = 22725
    const W2 = 21407
    const W3 = 19266
    const W4 = 16383
    const W5 = 12873
    const W6 = 8867
    const W7 = 4520

    var v: [8] s32
    for index in 8_u64
    {
        v[index] = values[index * stride]
    }

    let base = W4 * (v[0] + bias) + rounding
    let a0   = base + W2 * v[2] + W4 * v[4] + W6 * v[6]
    let a1   = base + W6 * v[2] - W4 * v[4] - W2 * v[6]
    let a2   = base - W6 * v[2] - W4 * v[4] + W2 * v[6]
    let a3   = base - W2 * v[2] + W4 * v[4] - W6 * v[6]
    let b0   = W1 * v[1] + W3 * v[3] + W5 * v[5] + W7 * v[7]
    let b1   = W3 * v[1] - W7 * v[3] - W1 * v[5] - W5 * v[7]
    let b2   = W5 * v[1] - W1 * v[3] + W7 * v[5] + W3 * v[7]
    let b3   = W7 * v[1] - W5 * v[3] + W3 * v[5] - W1 * v[7]

    values[0 * stride] = (a0 + b0) >> shift
    values[1 * stride] = (a1 + b1) >> shift
    values[2 * stride] = (a2 + b2) >> shift
    values[3 * stride] = (a3 + b3) >> shift
    values[4 * stride] = (a3 - b3) >> shift
    values[5 * stride] = (a2 - b2) >> shift
    values[6 * stride] = (a1 - b1) >> shift
    values[7 * stride] = (a0 - b0) >> shift
}

// The packed transform must equal the scalar `simple_idct` FFmpeg decodes this format with, term
// for term: sparse rows, rows that hold only their first value, and dense blocks.
#test
{
    func check(block: *[64] s32)
    {
        var expected: [64] s32 = deref block
        for y in 8_u64
        {
            let row  = cast([*] s32, ref expected[y * 8])
            var rest = 0_s32
            for x in 1_u64 until 8_u64
            {
                rest |= row[x]
            }

            // A row of one value is scaled outright, which is not what the full sum rounds to.
            if not rest
            {
                let value = row[0] << 3
                for x in 8_u64
                {
                    row[x] = value
                }
            }
            else
            {
                mpeg4ReferencePass(row, 1, 11, 1 << 10, 0)
            }
        }

        for x in 8_u64
        {
            mpeg4ReferencePass(cast([*] s32, ref expected[x]), 8, 20, 0, (1 << 19) / 16383)
        }

        var samples: [64] s16
        Mpeg4.inverseTransform(block, ref samples)
        for index in 64_u64
        {
            Swag.require(cast(s32, samples[index]) == expected[index])
        }

        // The same block stored in pairs must give the same samples.
        var paired: [64] s16
        for index in 64_u64
        {
            paired[Mpeg4.pairedPosition(index & 7, index / 8)] = cast(s16, (deref block)[index])
        }

        var fromPairs: [64] s16
        Mpeg4.inverseTransformPaired(ref paired, ref fromPairs)
        for index in 64_u64
        {
            Swag.require(fromPairs[index] == samples[index])
        }
    }

    // A coefficient alone may take the whole coded range.
    for index in 64_u64
    {
        for level in [-2048_s32, -1025, -1, 1, 1024, 1025, 2047]
        {
            var block: [64] s32
            block[index] = level
            check(ref block)
        }
    }

    // Each block keeps `kept` in 64 of its positions on average. The magnitude leaves every
    // intermediate of a full block inside its type, where the two transforms agree by
    // construction: past it the reference wraps a row to sixteen bits and this one saturates.
    func next(state: *u32)->u32
    {
        deref state = ((deref state) * #wrap 1_664_525_u32) + #wrap 1_013_904_223_u32
        return (deref state) >> 8
    }

    const Magnitude = 120_u32
    var seed = 0x1234_5678_u32
    for kept in [1_u32, 2, 4, 8, 16, 32, 64]
    {
        for 200
        {
            var block: [64] s32
            for index in 64_u64 where next(ref seed) % 64 < kept
            {
                block[index] = cast(s32, (next(ref seed) % (2 * Magnitude + 1))) - cast(s32, Magnitude)
            }

            check(ref block)
        }
    }
}

// Vectors that agree must give the chrominance vector the general division gives their sum.
#test
{
    func expected(sum, span: s32, table: [..] const u8)->s32
    {
        let residue = ((sum % span) + span) % span
        return 2 * ((sum - residue) / span) + cast(s32, table[cast(u64, residue)])
    }

    for count in 1_u64 to 4_u64
    {
        let table: [..] const u8 = count == 4 ? Mpeg4.ChromaRoundFourBlocks
                                   : (count == 3 ? Mpeg4.ChromaRoundThreeBlocks
                                      : (count == 2 ? Mpeg4.ChromaRoundTwoBlocks : Mpeg4.ChromaRoundOneBlock))
        let span = 4 * cast(s32, count)
        for value in -140_s32 to 140_s32
        {
            var vectors: [4] Mpeg4.Vector
            for index in count
            {
                vectors[index].x = value
                vectors[index].y = -value
            }

            let chroma = Mpeg4.chromaVector(vectors[until count])
            Swag.require(chroma.x == expected(value * cast(s32, count), span, table))
            Swag.require(chroma.y == expected(-value * cast(s32, count), span, table))
        }
    }
}

// The paired H.263 inverse quantiser must agree with the 32-bit one on every level and every
// quantiser, and a paired block must spread back into the rows it was made from.
#test
{
    var layer: Mpeg4.Layer
    for quant in 1_u32 to 31_u32
    {
        var first = Mpeg4.CoefficientFloor
        while first <= Mpeg4.CoefficientCeil
        {
            var wide:   [64] s32
            var paired: [64] s16
            for index in 64_u64
            {
                let level = Math.min(first + cast(s32, index), Mpeg4.CoefficientCeil)
                wide[index] = level
                paired[Mpeg4.pairedPosition(index & 7, index / 8)] = cast(s16, level)
            }

            var spread: [64] s32
            Mpeg4.unpair(ref paired, ref spread)
            for index in 64_u64
            {
                Swag.require(spread[index] == wide[index])
            }

            Mpeg4.dequantise(ref wide, ref layer, quant, true)
            Mpeg4.dequantisePaired(ref paired, quant)
            for index in 64_u64
            {
                Swag.require(cast(s32, paired[Mpeg4.pairedPosition(index & 7, index / 8)]) == wide[index])
            }

            first += 64
        }
    }
}

// Packed inverse quantization must preserve intra DC, signed truncation, clipping and mismatch.
#test
{
    var layer: Mpeg4.Layer
    for index in 64_u64
    {
        layer.intraMatrix[index] = cast(u8, (1 + index * 4))
        layer.interMatrix[index] = cast(u8, (255 - index * 4))
    }

    let inputs = [-2048_s32, -201, -5, -1, 0, 1, 5, 201, 2047]
    for quantType in 2_u32
    {
        layer.quantType = quantType
        for intra in [false, true]
        {
            for quant in [1_u32, 2, 17, 31, 32]
            {
                for first in inputs.count
                {
                    var actual, expected: [64] s32
                    var sum = 0_s32
                    for index in 64_u64
                    {
                        let level = inputs[(first + index) % inputs.count]
                        actual[index] = level
                        var value = 0_s32
                        if intra and not index
                        {
                            value = level
                        }
                        else if level
                        {
                            let sign = level < 0 ? -1 : 1
                            let step = cast(s32, quant)
                            if quantType
                            {
                                let weight = intra ? layer.intraMatrix[index] : layer.interMatrix[index]
                                value = ((2 * level + (intra ? 0 : sign)) * step * cast(s32, weight)) / 16
                            }
                            else
                            {
                                value = sign * (step * (2 * Math.abs(level) + 1) - (quant & 1 ? 0 : 1))
                            }
                        }

                        expected[index] = Math.clamp(value, Mpeg4.CoefficientFloor, Mpeg4.CoefficientCeil)
                        sum += expected[index]
                    }

                    if quantType and not intra and not (sum & 1)
                    {
                        expected[63] ^= 1
                    }

                    Mpeg4.dequantise(ref actual, ref layer, quant, intra)
                    for index in 64_u64
                    {
                        Swag.require(actual[index] == expected[index])
                    }
                }
            }
        }
    }
}

// Simple Profile: intra and predicted planes, the H.263 quantiser, half-sample motion, and four
// motion vectors where the encoder chose them.
#test
{
    mpeg4AssertStream("ffmpeg-mpeg4-simple", "mkv", 96, 64, 60, 0.2, 4)
}

// Bidirectional planes: the shape every DivX and Xvid file of that era has, with the MPEG
// quantiser and a display order that is not the decoding order.
#test
{
    mpeg4AssertStream("ffmpeg-mpeg4-bvop", "mkv", 96, 64, 60, 0.1, 4)
}

// Both custom quantization matrices are signalled in the VOL before B-VOP reconstruction.
#test
{
    mpeg4AssertStream("ffmpeg-mpeg4-custom-matrix", "mkv", 96, 64, 8, 0.2, 4)
}

// The same content in AVI, which is where this codec mostly lived. That container states no
// decoding order, so the setup headers ride in the stream, a bidirectional plane is stored behind
// the plane it refers forward to, and a plane that codes nothing pads the sample it would have
// taken. Display order therefore comes from the clock the stream states.
#test
{
    mpeg4AssertStream("ffmpeg-mpeg4-packed", "avi", 96, 64, 60, 0.1, 4)
}

// A player behind its clock jumps forward to the next clean picture, never back to the last one.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mpeg4-bvop.mkv"))
    Swag.require(reader.syncFrameAt(0) == 0)
    Swag.require(reader.syncFrameAt(1) == 30)
    Swag.require(reader.syncFrameAt(30) == 30)
    Swag.require(reader.syncFrameAt(31) == 59)
    Swag.require(reader.syncFrameAt(60) == 60)
}

// The reader states the geometry from the setup headers, before any plane is read.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mpeg4-simple.mkv"))
    Swag.require(reader.width() == 96 and reader.height() == 64)
    Swag.require(reader.hasPlanarFrames())
}

// Marker bits in a VOL are required to be one; flip the parser-located bit without shifting any
// other field and verify that the otherwise valid configuration is rejected.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg4-simple.mkv").toString())
    const VolStartCode: [4] u8 = [0, 0, 1, 0x20]
    let volStart = Slice.findSubslice(bytes.toSlice(), VolStartCode)
    Swag.require(volStart != Swag.U64.Max)
    let volEnd = Mpeg4.nextStartCode(bytes.toSlice(), volStart + VolStartCode.count)
    Swag.require(volEnd > volStart + VolStartCode.count)

    var valid: Mpeg4.Decoder
    expect valid.configure(bytes.toSlice()[volStart until volEnd])

    let markerBit  = mpeg4VolMarkerBit(bytes.toSlice(), volStart + VolStartCode.count)
    let byteOffset = markerBit >> 3
    let bitShift   = cast(u32, 7 - (markerBit & 7))
    let bitMask    = cast(u8, 1_u32 << bitShift)
    Swag.require((bytes[byteOffset] & bitMask) != 0)
    bytes[byteOffset] = bytes[byteOffset] & (0xFF_u8 - bitMask)

    var invalid:  Mpeg4.Decoder
    var rejected: Swag.Error
    discard catch invalid.configure(bytes.toSlice()[volStart until volEnd]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// The decoder stores MPEG-4 chroma in 4:2:0 planes, so other declared formats are unsupported.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg4-simple.mkv").toString())
    const VolStartCode: [4] u8 = [0, 0, 1, 0x20]
    let volStart = Slice.findSubslice(bytes.toSlice(), VolStartCode)
    Swag.require(volStart != Swag.U64.Max)
    let volEnd = Mpeg4.nextStartCode(bytes.toSlice(), volStart + VolStartCode.count)
    Swag.require(volEnd > volStart + VolStartCode.count)

    var valid: Mpeg4.Decoder
    expect valid.configure(bytes.toSlice()[volStart until volEnd])

    let formatBit = mpeg4VolChromaFormatBit(bytes.toSlice(), volStart + VolStartCode.count)
    Swag.require(formatBit != Swag.U64.Max)
    let highByte  = formatBit >> 3
    let highShift = cast(u32, 7 - (formatBit & 7))
    let highMask  = cast(u8, 1_u32 << highShift)
    let lowBit    = formatBit + 1
    let lowByte   = lowBit >> 3
    let lowShift  = cast(u32, 7 - (lowBit & 7))
    let lowMask   = cast(u8, 1_u32 << lowShift)
    bytes[highByte] = bytes[highByte] | highMask
    bytes[lowByte]  = bytes[lowByte] & (0xFF_u8 - lowMask)

    var unsupported: Mpeg4.Decoder
    var rejected:    Swag.Error
    discard catch unsupported.configure(bytes.toSlice()[volStart until volEnd]) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// A resync header repeats the forward and backward motion-code ranges. Zero has no legal range
// and must be rejected here, before motion-vector decoding uses it to choose a shift count.
#test
{
    const ZeroForward:  [3] u8 = [0x06, 0xA8, 0x00]     // P plane, header extension, fcode_forward = 0.
    const ZeroBackward: [3] u8 = [0x06, 0xB0, 0x20]     // B plane, fcode_forward = 1, fcode_backward = 0.

    var decoder: Mpeg4.Decoder
    decoder.layer.mbWidth           = 1
    decoder.layer.mbHeight          = 1
    decoder.layer.quantPrecision    = 5
    decoder.layer.timeIncrementBits = 1

    var header:   Mpeg4.PlaneHeader
    var index  = 0_u64
    var reader = Mpeg4.BitReader.create(Swag.makeSlice(ref ZeroForward[0], ZeroForward.count))
    var rejected: Swag.Error
    discard catch decoder.readPacketHeader(ref reader, ref header, ref index) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    reader = Mpeg4.BitReader.create(Swag.makeSlice(ref ZeroBackward[0], ZeroBackward.count))
    discard catch decoder.readPacketHeader(ref reader, ref header, ref index) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// A full 4096-by-4096 plane needs sixteen bits to name every macroblock in a packet header.
#test
{
    var decoder: Mpeg4.Decoder
    decoder.layer.mbWidth        = 256
    decoder.layer.mbHeight       = 256
    decoder.layer.quantPrecision = 5

    var header: Mpeg4.PlaneHeader
    var index  = 0_u64
    var reader = Mpeg4.BitReader.create([0x40_u8, 0, 0x08])
    expect decoder.readPacketHeader(ref reader, ref header, ref index)
    Swag.require(index == 16_384 and decoder.quant == 1)
}

// A VOP time increment ranges from zero through one less than the VOL time resolution.
#test
{
    var layer: Mpeg4.Layer
    layer.timeResolution    = 1
    layer.timeIncrementBits = 1

    var header: Mpeg4.PlaneHeader
    var reader = Mpeg4.BitReader.create([0x14_u8])
    expect Mpeg4.readPlaneHeader(ref layer, ref reader, ref header)
    Swag.require(header.timeIncrement == 0)

    reader = Mpeg4.BitReader.create([0x1C_u8])
    var rejected: Swag.Error
    discard catch Mpeg4.readPlaneHeader(ref layer, ref reader, ref header) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
