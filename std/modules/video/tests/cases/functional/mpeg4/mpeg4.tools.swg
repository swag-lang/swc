#global private
#global #[Swag.StrictSafety]

using Core, Pixel

struct Mpeg4Case
{
    name:   string
    width:  s32
    height: s32
    count:  u64
    digest: string     // MD5 of the planes FFmpeg decodes, luminance then both chrominances.
}

// The tools of the Advanced Simple and Core profiles, each in the streams of the encoders that
// used them.
const Mpeg4Cases = [
    Mpeg4Case{"ffmpeg-mpeg4-quarter-sample.avi", 128, 96, 9, "0963BAA1A3AC418D05DEE997162E945F"},
    Mpeg4Case{"ffmpeg-mpeg4.mp4", 128, 96, 9, "0963BAA1A3AC418D05DEE997162E945F"},
    Mpeg4Case{"ffmpeg-mpeg4.mov", 128, 96, 9, "0963BAA1A3AC418D05DEE997162E945F"},
    Mpeg4Case{"ffmpeg-mpeg4-interlaced.avi", 128, 128, 9, "11890D9C92ECD0BECBB614BFA0A97896"},
    Mpeg4Case{"ffmpeg-mpeg4-interlaced-alternate.avi", 128, 128, 9, "D53061B062B076BD469C8AC782B01927"},
    Mpeg4Case{"ffmpeg-mpeg4-interlaced-quarter-sample.avi", 128, 128, 9, "C0C882781E7A04F29A87D7640B5F67C2"},
    Mpeg4Case{"ffmpeg-mpeg4-partitioned.avi", 128, 96, 6, "13D7D79009084D1A6C88F1E84F1AE5AD"},
    Mpeg4Case{"edited-mpeg4-reversible-codes.avi", 128, 96, 6, "13D7D79009084D1A6C88F1E84F1AE5AD"},
    Mpeg4Case{"ffmpeg-mpeg4-group-times.avi", 64, 48, 34, "3401F98DB3FD59A1F841EE413F731948"},
    Mpeg4Case{"ffmpeg-mpeg4-stream.m4v", 64, 48, 34, "3401F98DB3FD59A1F841EE413F731948"},
    Mpeg4Case{"ffmpeg-libxvid-packed.m4e", 96, 64, 23, "CC703365B8ACF4DC9A6E68B10597F831"},
    Mpeg4Case{"ffmpeg-libxvid-global-motion.avi", 128, 96, 7, "7C68D23AA0085998062E93DFBDB099E1"},
    Mpeg4Case{"ffmpeg-libxvid-global-motion-quarter-sample.avi", 128, 96, 7, "4FDD3C2B392012A0675CF8F35FF6746C"}]

#test
{
    for entry in Mpeg4Cases
    {
        let path   = videoFixturePath(entry.name)
        var reader = expect Reader.open(path)
        Swag.require(reader.width() == entry.width and reader.height() == entry.height, entry.name)
        Swag.require(reader.frameCount() == entry.count, entry.name)
        Swag.require(videoPlanesDigest(ref reader) == entry.digest, entry.name)
    }
}

// A bare stream is timed by its own clock, across the seconds its groups open, and seeks like any other.
#test
{
    let path   = videoFixturePath("ffmpeg-mpeg4-stream.m4v")
    var reader = expect Reader.open(path)
    Swag.require(reader.info.codecName == "MPEG-4 Part 2")
    Swag.require(reader.info.frameRate.numerator() == 25 and reader.info.frameRate.denominator() == 1)
    for index in reader.frameCount()
    {
        let time = reader.frameTimestamp(index)
        Swag.require(Math.abs(time - cast(f64, index) / 25) < 1e-9)
        Swag.require(reader.frameAtTime(time + 0.01) == index)
    }

    var pictures: Array!{Image}
    for index in reader.frameCount()
    {
        pictures.add(expect reader.decodeFrame(index))
    }

    for index in [30_u64, 3, 21, 20, 28, 0, 33, 8]
    {
        let image = expect reader.decodeFrame(index)
        Swag.require(image.pixels.toSlice() == pictures[index].pixels.toSlice())
    }
}

// Field prediction measures time in frames, which the first B-plane between two anchors tells. The
// B-planes left out after a seek have a single anchor, and tell nothing.
#test
{
    let path   = videoFixturePath("ffmpeg-mpeg4-interlaced-groups.m4v")
    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 13)

    var pictures: Array!{Image}
    for index in reader.frameCount()
    {
        pictures.add(expect reader.decodeFrame(index))
    }

    for index in [8_u64, 1, 10, 7, 2, 11]
    {
        let image = expect reader.decodeFrame(index)
        Swag.require(image.pixels.toSlice() == pictures[index].pixels.toSlice())
    }
}

// The content names a bare stream, and never takes a stream of another codec for one.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-libxvid-packed.m4e").toString())
    var format: StreamFormat
    Swag.require(Reader.tryDetectFormat(bytes.toSlice(), ref format) and format.name == "MPEG-4 Part 2 video stream")
    Swag.require((expect Reader.openMemory("capture.bin", bytes.toSlice())).frameCount() == 23)

    // The unit types of H.264 sequence and picture sets are also layer codes.
    Swag.require(not Reader.tryDetectFormat([0_u8, 0, 1, 0x27, 0x42, 0, 0x1E, 0x8D, 0, 0, 1, 0x28, 0xCE]))
    Swag.require(not Reader.tryDetectFormat(bytes.toSlice()[until 16]))
}

// The layer states the shape of its samples, which these containers do not repeat.
#test
{
    let path   = videoFixturePath("ffmpeg-mpeg4-interlaced.avi")
    var reader = expect Reader.open(path)
    Swag.require(reader.info.sampleAspectWidth == 2 and reader.info.sampleAspectHeight == 1)
    Swag.require(reader.info.displayWidth == 256 and reader.info.displayHeight == 128)

    let squarePath = videoFixturePath("ffmpeg-mpeg4-quarter-sample.avi")
    let square     = expect Reader.open(squarePath)
    Swag.require(square.info.sampleAspectWidth == 1 and
                 square.info.sampleAspectHeight == 1 and
                 not square.info.displayWidth)
}

// Samples that are not square give the picture another shape, a square one included.
#test
{
    let square = pictureDisplaySize(64, 128, 2, 1)
    Swag.require(square.width == 64 and square.height == 64)
    let wide = pictureDisplaySize(720, 576, 16, 11)
    Swag.require(wide.width == 1047 and wide.height == 576)
    let same = pictureDisplaySize(720, 576, 3, 3)
    Swag.require(same.width == 0 and same.height == 0)
}

// Some encoders signed streams that only decode with their own departures from the format. The
// same stream under another signature must then give what FFmpeg makes of it.
#test
{
    struct Signature
    {
        fixture: string
        from:    string
        text:    string
        digest:  string
    }

    const Signatures = [
        Signature{"ffmpeg-mpeg4-quarter-sample.avi", "Lavc60.31.102", "DivX503b1393p", "8E8969B253435CF33C41EE521E5EB53D"},
        Signature{"ffmpeg-mpeg4-quarter-sample.avi", "Lavc60.31.102", "DivX500b0803p", "40D92850FEB0C3EC3C2E054C0E2BD239"},
        Signature{"ffmpeg-mpeg4-quarter-sample.avi", "Lavc60.31.102", "XviD0001", "78FA24C49C9E6B0B248454C5F213E192"},
        Signature{"ffmpeg-mpeg4-interlaced.avi", "Lavc60.31.102", "DivX503b1393p", "88C8F0AA54C43F35C276FC7518F47CBD"},
        Signature{"ffmpeg-libxvid-global-motion-quarter-sample.avi", "XviD0069", "DivX5b1", "64AABB8219E56711E60EB8414F93688D"}]
    for signature in Signatures
    {
        var bytes = expect File.readAllBytes(videoFixturePath(signature.fixture).toString())
        var found = 0
        for at in bytes.count - signature.from.count
        {
            let span = bytes.toSlice()[at until at + signature.from.count]
            if Slice.equals(span, signature.from)
            {
                Slice.fill(span, 0_u8)
                Slice.copy(span[until signature.text.count], signature.text)
                found += 1
            }
        }

        Swag.require(found > 0, signature.text)
        var reader = expect Reader.openMemory("mpeg4.avi", bytes.toSlice())
        Swag.require(videoPlanesDigest(ref reader) == signature.digest, signature.text)
    }
}

// The vectorised quarter-sample prediction must give what clause 7.6.2.2 states: eight taps over
// the block and its one extra row and column read back in reverse past their ends.
#test
{
    const Stride = 96_u64
    const Side   = 32_u32
    var samples: [Stride * Stride] u8
    var state = 0x2545_F491_u32
    for index in samples.count
    {
        state = (state * #wrap 1_664_525_u32) + #wrap 1_013_904_223_u32
        samples[index] = cast(u8, state >> 24)
    }

    func mirror(index, size: s32)->s32
    {
        return index < 0 ? -1 - index : (index > size ? 2 * size + 1 - index : index)
    }

    func average(first, second: s32, rounding: u32)->s32 => (first + second + 1 - cast(s32, rounding)) >> 1

    // One resolved line of `size` samples taken from `line`, which holds one more.
    func resolve(line: [..] const s32, size, quarter: s32, rounding: u32, result: [..] s32)
    {
        const Taps = [-1_s32, 3, -6, 20, 20, -6, 3, -1]
        for index in cast(u64, size)
        {
            let at = cast(s32, index)
            if not quarter
            {
                result[index] = line[index]
                continue
            }

            var sum = 16 - cast(s32, rounding)
            for tap in 8_u64
            {
                sum += Taps[tap] * line[cast(u64, mirror(at - 3 + cast(s32, tap), size))]
            }

            result[index] = Math.clamp(sum >> 5, 0_s32, 255_s32)
            if quarter & 1
            {
                result[index] = average(result[index], line[index + cast(u64, quarter >> 1)], rounding)
            }
        }
    }

    func check!{Size: u64, Rows: u64}(samples: [..] const u8)
    {
        let reference = Mpeg4.Reference{samples: samples, origin: 32 * Stride + 32, stride: Stride, width: Side, height: Side}
        for position in 32_u32
        {
            let rounding = position >> 4
            let vector   = Mpeg4.Vector{cast(s32, position & 3) - 8, cast(s32, (position >> 2) & 3) + 4}
            var actual:  [16 * 16] u8
            var blended: [16 * 16] u8
            Slice.fill(blended, 90_u8)
            Mpeg4.compensateQuarter!{Size, Rows, false}(actual, 16, ref reference, 5, 3, vector, rounding)
            Mpeg4.compensateQuarter!{Size, Rows, true}(blended, 16, ref reference, 5, 3, vector, rounding)

            // The rows first, one more than the block has, then the columns of what they give.
            var across: [17] [16] s32
            for row in Rows + 1
            {
                var line: [17] s32
                for column in Size + 1
                {
                    line[column] = cast(s32, samples[(32 + 3 + 1 + row) * Stride + 32 + 5 - 2 + column])
                }

                resolve(line, cast(s32, Size), vector.x & 3, rounding, across[row])
            }

            for column in Size
            {
                var line:     [17] s32
                var expected: [16] s32
                for row in Rows + 1
                {
                    line[row] = across[row][column]
                }

                resolve(line, cast(s32, Rows), vector.y & 3, rounding, expected)
                for row in Rows
                {
                    Swag.require(cast(s32, actual[row * 16 + column]) == expected[row])
                    Swag.require(cast(s32, blended[row * 16 + column]) == average(expected[row], 90, 0))
                }
            }
        }
    }

    check!{16, 16}(samples)
    check!{16, 8}(samples)
    check!{8, 8}(samples)
}

// Every reversible code must reach its own event, and the escape the entry behind them all.
#test
{
    func check(lengths: [..] const u8, codes: [..] const u16, tree: [..] const s16)
    {
        Swag.require(lengths.count == codes.count and codes.count == Mpeg4.ReversibleIntra.count + 1)
        for length, index in lengths
        {
            let word   = cast(u32, codes[index]) << (32 - cast(u32, length))
            let bytes  = [cast(u8, word >> 24), cast(u8, (word >> 16) & 255), cast(u8, (word >> 8) & 255), cast(u8, word & 255), 0]
            var reader = Mpeg4.BitReader.create(bytes)
            Swag.require(reader.decode(tree) == cast(s32, index))
            Swag.require(reader.bitPos == length)
        }
    }

    check(Mpeg4.ReversibleIntraLen, Mpeg4.ReversibleIntraCod, Mpeg4.ReversibleIntraTree)
    check(Mpeg4.ReversibleInterLen, Mpeg4.ReversibleInterCod, Mpeg4.ReversibleInterTree)
}

// A layer can state another time resolution than its planes use. The width of their time is then taken
// from the marker behind it, and the pictures follow each other at the rate the layer states.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg4-stream.m4v").toString())

    // The resolution of 25 ends inside this byte of each layer, and becomes 5.
    const LayerCode: [4] u8 = [0, 0, 1, 0x20]
    let first = Slice.findSubslice(bytes.toSlice(), LayerCode)
    for at in first until bytes.count - 24 where Slice.equals(bytes.toSlice()[at until at + 4], LayerCode)
    {
        Swag.require(bytes[at + 24 - first] == 0b1100_1101)
        bytes[at + 24 - first] = 0b0010_1101
    }

    var reader = expect Reader.openMemory("stream.m4v", bytes.toSlice())
    Swag.require(reader.frameCount() == 34 and videoPlanesDigest(ref reader) == "3401F98DB3FD59A1F841EE413F731948")
    Swag.require(reader.frameRate() == expect FrameRate.create(5, 1))
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(10), 2.0, 0.0001) and reader.frameAtTime(2.1) == 10)
}
