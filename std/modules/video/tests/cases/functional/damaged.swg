#global private

using Core, Core.Errors, Pixel

struct Unit
{
    start: u64     // Its header byte.
    end:   u64
}

const PictureCount = 75_u64

// Returns the units of an Annex B stream that hold slices. Each picture of the fixtures is one unit.
func slicesOf(bytes: [..] const u8, isHevc = false)->Array!{Unit}
{
    var result: Array!{Unit}
    var at    = 0_u64
    var start = 0_u64
    while at <= bytes.count
    {
        let isEnd = at + 3 >= bytes.count
        if not isEnd and (bytes[at] or bytes[at + 1] or bytes[at + 2] != 1)
        {
            at += 1
            continue
        }

        if start
        {
            var end = isEnd ? bytes.count : at
            while not isEnd and end > start and not bytes[end - 1]
            {
                end -= 1
            }

            let kind    = bytes[start] & 31
            let isSlice = isHevc ? ((bytes[start] >> 1) & 63) < 32 : kind == 1 or kind == 5
            if isSlice
            {
                result.add({start, end})
            }
        }

        if isEnd
        {
            break
        }

        start = at + 3
        at    = start
    }

    return result
}

// Returns `bytes` without the part from `first` until `end`.
func without(bytes: [..] const u8, first, end: u64)->Array!{u8}
{
    var result: Array!{u8}
    result.add(bytes[until first])
    result.add(bytes[end until bytes.count])
    return result
}

func samePlanes(a, b: *const PlanarFrame)->bool
{
    return a.width == b.width and
           a.height == b.height and
           Slice.equals(a.luma.toSlice(), b.luma.toSlice()) and
           Slice.equals(a.chromaB.toSlice(), b.chromaB.toSlice()) and
           Slice.equals(a.chromaR.toSlice(), b.chromaR.toSlice())
}

func readPictures(name: string)->Array!{PlanarFrame}
{
    // A Matroska file states its frame count only when it is indexed whole, as in memory.
    let bytes  = expect File.readAllBytes(videoFixturePath(name))
    var reader = expect Reader.openMemory(name, bytes.toSlice())
    var pictures: Array!{PlanarFrame}
    pictures.resize(reader.frameCount())
    for index in pictures.count
    {
        expect reader.decodeFramePlanesInto(ref pictures[index], index)
    }

    return #move pictures
}

// Requires `reader` to refuse the frames from `first` until `end` and no other one, to state that
// range, and to give the pictures of `whole` everywhere else, in order and by seeks.
func requireDamage(reader: *Reader, whole: Array!{PlanarFrame}, first, end: u64, name: string)
{
    var picture: PlanarFrame
    var index = 0_u64
    while index < whole.count
    {
        var problem: Swag.Error
        catch reader.decodeFramePlanesInto(ref picture, index) into problem
        let range = reader.missingFramesAt(index)
        Swag.require(problem.isEmpty() == range.isEmpty(), name)
        if not problem.isEmpty()
        {
            Swag.require(problem.value() is InvalidFormatError, name)
            Swag.require(range.first == first and index >= first and range.end <= end, name)
            index = range.end
            continue
        }

        Swag.require(range.first == index and range.end == index, name)
        Swag.require(index < first or index >= end, name)
        Swag.require(samePlanes(ref picture, ref whole[index]), name)
        index += 1
    }

    Swag.require(end == first or reader.missingFramesAt(first).end == end, name)
    for step in whole.count
    {
        let back = whole.count - 1 - step
        if back >= first and back < end
        {
            requireError(try reader.decodeFramePlanesInto(ref picture, back), InvalidFormatError)
            continue
        }

        expect reader.decodeFramePlanesInto(ref picture, back)
        Swag.require(samePlanes(ref picture, ref whole[back]), name)
    }
}

// Reports whether `reader` gives a frame, which has to be one of the pictures of `whole` then.
func givesOriginal(reader: *Reader, index: u64, whole: Array!{PlanarFrame}, name: string)->bool
{
    var picture: PlanarFrame
    var problem: Swag.Error
    catch reader.decodeFramePlanesInto(ref picture, index) into problem
    if not problem.isEmpty()
    {
        return false
    }

    for rank in whole.count where samePlanes(ref picture, ref whole[rank])
    {
        return true
    }

    Swag.require(false, name)
    return false
}

// Requires every picture that `bytes` still gives to be one of the original stream, whether the
// reader arrives in order or starts there. Returns how many pictures it gives in order.
func requireOriginals(name: string, bytes: [..] const u8, whole: Array!{PlanarFrame})->u64
{
    var reader = expect Reader.openMemory(name, bytes)
    var given  = 0_u64
    for index in reader.frameCount()
    {
        given += givesOriginal(ref reader, index, whole, name) ? 1 : 0
        var fresh = expect Reader.openMemory(name, bytes)
        discard givesOriginal(ref fresh, index, whole, name)
    }

    return given
}

// A picture whose data stops halfway takes along those that predict from it. The next one that
// decodes on its own is right again, and so is everything before the damage.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-open-gop.h264"))
    let whole  = readPictures("ffmpeg-h264-open-gop.h264")
    let slices = slicesOf(bytes.toSlice())
    Swag.require(whole.count == PictureCount and slices.count == PictureCount)
    for entry in [{slice: 0_u64, first: 0_u64, end: 10_u64},
                  {slice: 1, first: 1, end: 10},
                  {slice: 8, first: 8, end: 20},
                  {slice: 20, first: 19, end: 20},
                  {slice: 40, first: 40, end: 50},
                  {slice: 74, first: 73, end: 75}]
    {
        let unit    = slices[entry.slice]
        let damaged = without(bytes.toSlice(), (unit.start + unit.end) / 2, unit.end)
        var reader  = expect Reader.openMemory("damaged.h264", damaged.toSlice())
        requireDamage(ref reader, whole, entry.first, entry.end, "damaged.h264")
    }
}

// Containers keep the time of each picture, and mark where a decode can start: a key picture, one
// with a recovery point, or the start of a gradual refresh, which shows nothing before its end.
#test
{
    for entry in [{fixture: "ffmpeg-h264-open-gop", slice: 3_u64, first: 1_u64, end: 10_u64},
                  {fixture: "ffmpeg-h264-open-gop", slice: 20, first: 19, end: 20},
                  {fixture: "ffmpeg-h264-open-gop", slice: 40, first: 40, end: 50},
                  {fixture: "ffmpeg-h264-gradual-refresh", slice: 0, first: 0, end: 32},
                  {fixture: "ffmpeg-h264-gradual-refresh", slice: 40, first: 40, end: 51}]
    {
        let stream = expect File.readAllBytes(videoFixturePath(Format.toString("%.h264", entry.fixture)))
        let whole  = readPictures(Format.toString("%.h264", entry.fixture))
        let unit   = slicesOf(stream.toSlice())[entry.slice]
        for extension in ["mp4", "mkv"]
        {
            let name  = Format.toString("%.%", entry.fixture, extension)
            var bytes = expect File.readAllBytes(videoFixturePath(name))
            let at    = Slice.findSubslice(bytes.toSlice(), stream.toSlice()[unit.start until unit.end])
            Swag.require(at < bytes.count, name)
            bytes[at] |= 0x80
            var reader = expect Reader.openMemory(name, bytes.toSlice())
            requireDamage(ref reader, whole, entry.first, entry.end, name)
            for index in whole.count
            {
                Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(index), cast(f64, index) / 25, 0.001), name)
            }
        }
    }
}

// A sample without a picture is lost alone when nothing predicts from it.
#test
{
    let stream = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-open-gop.h264"))
    let whole  = readPictures("ffmpeg-h264-open-gop.h264")
    let units  = slicesOf(stream.toSlice())
    for name in ["ffmpeg-h264-open-gop.mp4", "ffmpeg-h264-open-gop.mkv"]
    {
        for entry in [{slice: 3_u64, rank: 1_u64}, {slice: 20, rank: 19}, {slice: 74, rank: 73}]
        {
            let unit  = units[entry.slice]
            var bytes = expect File.readAllBytes(videoFixturePath(name))
            let at    = Slice.findSubslice(bytes.toSlice(), stream.toSlice()[unit.start until unit.end])
            Swag.require(at < bytes.count, name)

            // The unit becomes filler data.
            bytes[at] = 12
            var reader = expect Reader.openMemory(name, bytes.toSlice())
            requireDamage(ref reader, whole, entry.rank, entry.rank + 1, name)
        }
    }
}

// The ranges that different requests find are joined as soon as they touch.
#test
{
    let bytes   = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-open-gop.h264"))
    let unit    = slicesOf(bytes.toSlice())[40]
    let damaged = without(bytes.toSlice(), (unit.start + unit.end) / 2, unit.end)
    var reader  = expect Reader.openMemory("damaged.h264", damaged.toSlice())
    var frame: Image
    Swag.require(reader.missingFramesAt(45).isEmpty())
    requireError(try reader.decodeFrameInto(ref frame, 47), InvalidFormatError)
    Swag.require(reader.missingFramesAt(47).first == 47 and reader.missingFramesAt(47).end == 50)
    Swag.require(reader.missingFramesAt(46).isEmpty() and reader.missingFramesAt(50).isEmpty())
    requireError(try reader.decodeFrameInto(ref frame, 41), InvalidFormatError)
    Swag.require(reader.missingFramesAt(47).first == 41 and reader.missingFramesAt(41).end == 50)
    expect reader.decodeFrameInto(ref frame, 39)
    expect reader.decodeFrameInto(ref frame, 50)
    requireError(try reader.decodeFrameInto(ref frame, 75), BadParameterError)
    Swag.require(reader.missingFramesAt(75).isEmpty())
}

// Pictures removed from an H.264 stream leave a gap in its frame numbers, and the blocks that predict
// from them have nothing to read. No picture is shown with other references instead.
#test
{
    for fixture in ["ffmpeg-h264-open-gop.h264", "ffmpeg-h264-gradual-refresh.h264"]
    {
        let bytes  = expect File.readAllBytes(videoFixturePath(fixture))
        let whole  = readPictures(fixture)
        let slices = slicesOf(bytes.toSlice())
        for index in [1_u64, 3, 8, 20, 40]
        {
            let unit    = slices[index]
            let damaged = without(bytes.toSlice(), unit.start - 3, unit.end)
            let given   = requireOriginals(fixture, damaged.toSlice(), whole)
            Swag.require(given >= 40 and given < PictureCount, fixture)
        }
    }
}

// The same in H.265, where a picture lists its references by their order.
#test
{
    const Name = "ffmpeg-hevc-annexb-open-gop.hevc"
    let bytes  = expect File.readAllBytes(videoFixturePath(Name))
    let whole  = readPictures(Name)
    let slices = slicesOf(bytes.toSlice(), isHevc: true)
    Swag.require(whole.count == 72 and slices.count == 72)
    for index in [1_u64, 2, 3, 8, 20]
    {
        let unit    = slices[index]
        let damaged = without(bytes.toSlice(), unit.start - 3, unit.end)
        Swag.require(requireOriginals(Name, damaged.toSlice(), whole) >= 64)
    }

    for entry in [{slice: 1_u64, first: 1_u64, end: 6_u64}, {slice: 4, first: 4, end: 12}, {slice: 40, first: 40, end: 48}]
    {
        let unit    = slices[entry.slice]
        let damaged = without(bytes.toSlice(), (unit.start + unit.end) / 2, unit.end)
        var reader  = expect Reader.openMemory(Name, damaged.toSlice())
        requireDamage(ref reader, whole, entry.first, entry.end, Name)
    }
}

// RealVideo, MPEG-4 Part 2 and VC-1 read one picture ahead to know the display order. A damaged one behind
// the picture asked for takes nothing from it. AVI has no times, so the header tells the order there,
// and a key picture is stored before the bidirectional ones shown ahead of it.
#test
{
    for entry in [{name: "rv40-ipb.mkv", at: 4470_u64, first: 5_u64, end: 8_u64},
                  {name: "rv40-ipb.mkv", at: 4471, first: 5, end: 8},
                  {name: "ffmpeg-mpeg4-bvop.mkv", at: 4850, first: 4, end: 30},
                  {name: "ffmpeg-mpeg4-packed.avi", at: 10700, first: 4, end: 30},
                  {name: "generated-vc1-groups.mkv", at: 1319, first: 5, end: 8},
                  {name: "generated-wmv9-groups.mkv", at: 774, first: 5, end: 8},
                  {name: "generated-wmv9-groups.avi", at: 6327, first: 5, end: 8}]
    {
        let whole = readPictures(entry.name)
        var bytes = expect File.readAllBytes(videoFixturePath(entry.name))
        for index in 12_u64
        {
            bytes[cast(u64, entry.at) + index] = 0
        }

        var reader = expect Reader.openMemory(entry.name, bytes.toSlice())
        requireDamage(ref reader, whole, entry.first, entry.end, entry.name)
    }
}

// A slice whose header is damaged is left out of a raw stream, which has no other way to place its
// picture. The stream opens, and every picture it still gives is an original one.
#test
{
    for entry in [{name: "ffmpeg-h264-open-gop.h264", isHevc: false}, {name: "ffmpeg-hevc-annexb-open-gop.hevc", isHevc: true}]
    {
        let whole  = readPictures(entry.name)
        let stream = expect File.readAllBytes(videoFixturePath(entry.name))
        let slices = slicesOf(stream.toSlice(), entry.isHevc)
        for index in [0_u64, 1, 8, 20, 40]
        {
            // The forbidden bit, then an impossible picture parameter set.
            for isForbidden in [true, false]
            {
                var bytes = stream
                let start = slices[index].start
                if isForbidden
                {
                    bytes[start] |= 0x80
                }
                else
                {
                    let header = start + (entry.isHevc ? 2 : 1)
                    bytes[header]     = entry.isHevc ? 0x80 : 0xB0
                    bytes[header + 1] = 1
                }

                var reader = expect Reader.openMemory(entry.name, bytes.toSlice())
                Swag.require(reader.frameCount() < whole.count, entry.name)
                let given = requireOriginals(entry.name, bytes.toSlice(), whole)
                Swag.require(given >= 50 and given < whole.count, entry.name)
            }
        }
    }
}

// An H.265 key picture is missing, and the pictures shown before it are still there.
#test
{
    const Name = "ffmpeg-hevc-annexb-open-gop.hevc"
    let whole = readPictures(Name)
    let bytes = expect File.readAllBytes(videoFixturePath(Name))
    var count = 0_u64
    for unit in slicesOf(bytes.toSlice(), isHevc: true) where ((bytes[unit.start] >> 1) & 63) == 21
    {
        let damaged = without(bytes.toSlice(), unit.start - 3, unit.end)
        let given   = requireOriginals(Name, damaged.toSlice(), whole)
        Swag.require(given >= 40 and given < whole.count)
        count += 1
    }

    Swag.require(count != 0)
}

// A picture that lost the start of its sequence cannot take a reference from the one before, although
// some picture there has the order count it asks for.
#test
{
    const Name = "ffmpeg-hevc-annexb-radl.hevc"
    let whole = readPictures(Name)
    let bytes = expect File.readAllBytes(videoFixturePath(Name))
    for unit in slicesOf(bytes.toSlice(), isHevc: true)
    {
        let damaged = without(bytes.toSlice(), unit.start - 3, unit.end)
        Swag.require(requireOriginals(Name, damaged.toSlice(), whole) >= 6)
    }
}

// A damaged order count can name a place that another picture has, or one far from its neighbors. It
// takes that picture out of the display order, and no other one that does not need it. One flip is not
// here: with it the picture finds other references than its own, and nothing in it tells.
#test
{
    const Name = "ffmpeg-hevc-annexb-open-gop.hevc"
    let whole  = readPictures(Name)
    let bytes  = expect File.readAllBytes(videoFixturePath(Name))
    let slices = slicesOf(bytes.toSlice(), isHevc: true)
    for entry in [{slice: 30_u64, byte: 0_u64}, {slice: 59, byte: 0}, {slice: 1, byte: 1}, {slice: 14, byte: 1}, {slice: 23, byte: 1},
                  {slice: 31, byte: 1}, {slice: 55, byte: 1}]
    {
        for flip in [0x0F_u8, 0xF0, 0xFF, 0x55] where entry.slice != 14 or flip != 0x0F
        {
            var damaged = bytes
            damaged[slices[entry.slice].start + 2 + cast(u64, entry.byte)] ^= flip
            Swag.require(requireOriginals(Name, damaged.toSlice(), whole) >= 32)
        }
    }
}

// AVI gives its pictures no time. The key picture that waits behind a damaged header is still shown
// when its own time tells that nothing fits before it.
#test
{
    const Name = "ffmpeg-mpeg4-packed.avi"
    let whole = readPictures(Name)
    let bytes = expect File.readAllBytes(videoFixturePath(Name))
    var index = 0_u64
    for at in bytes.count - 5 where Slice.equals(bytes[at until at + 4], [0_u8, 0, 1, 0xB6])
    {
        // Two pictures lie between those that others predict from.
        if index < 15 and index % 3 == 1
        {
            var damaged = bytes
            damaged[at + 4] = 0xFF
            Swag.require(requireOriginals(Name, damaged.toSlice(), whole) == 30 + index)
        }

        index += 1
    }

    Swag.require(index == 60)
}

// The sound goes on where pictures are missing, and playback goes on after them.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    var intact = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    waitForMatroskaAudio(ref intact, 2)

    // The header of the slice of the fourth picture.
    let at = 6046_u64
    Swag.require(bytes[at] == 0x41)
    bytes[at] |= 0x80
    let fileName = videoTempPath("damaged", "mkv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())
    var reader = expect Reader.open(fileName)
    defer reader.close()

    var picture:  PlanarFrame
    var expected: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 2)
    requireError(try reader.decodeFramePlanesInto(ref picture, 3), InvalidFormatError)
    let next = reader.missingFramesAt(3).end
    Swag.require(next == 12)
    for index in next until 20
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        expect intact.decodeFramePlanesInto(ref expected, index)
        Swag.require(samePlanes(ref picture, ref expected))
    }

    waitForMatroskaAudio(ref reader, 2)
    for track in 2_u32
    {
        var samples: [2] Array!{s16}
        for source, which in [ref reader, ref intact]
        {
            let sound = unwrap source.audioTrack(track)
            expect sound.decodePcm16(func|ref samples, which|(part)
            {
                samples[which].add(part)
                return true
            })
        }

        Swag.require(samples[0].count != 0 and Slice.equals(samples[0].toSlice(), samples[1].toSlice()))
    }
}

// Some files store the two fields of a frame in samples of their own, with other samples between
// them. The first one shows the frame, and the others show nothing.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-hcaff1-hhi.h264"))
    let slices = slicesOf(bytes.toSlice())
    let head   = bytes.toSlice()[until slices[3].end]
    var reader = expect Reader.openMemory("fields.h264", head)
    Swag.require(reader.frameCount() == 2)

    // The parameter sets of the stream, up to the start code of the next unit.
    var sets: [2] Unit
    for kind, index in [7_u8, 8]
    {
        var at = 0_u64
        while head[at] or head[at + 1] or head[at + 2] != 1 or (head[at + 3] & 31) != kind
        {
            at += 1
        }

        sets[index].start = at + 3
        at = sets[index].start
        while head[at] or head[at + 1] or head[at + 2] > 1
        {
            at += 1
        }

        sets[index].end = at
    }

    let sequence = head[sets[0].start until sets[0].end]
    let picture  = head[sets[1].start until sets[1].end]
    var config: Array!{u8}
    config.add([1_u8, sequence[1], sequence[2], sequence[3], 0xFF, 0xE1, 0, cast(u8, sequence.count)])
    config.add(sequence)
    config.add([1_u8, 0, cast(u8, picture.count)])
    config.add(picture)

    var stored:  Array!{u8}
    var samples: Array!{SampleEntry}
    for index in 4
    {
        let unit = head[slices[index].start until slices[index].end]
        const Filler: [3] u8 = [12, 0xFF, 0x80]
        for isFiller in [false, true]
        {
            let part = isFiller ? Filler[0 until 3] : unit
            let size = cast(u32, part.count)
            let time = cast(s64, samples.count)
            samples.add({offset: stored.count, size: part.count + 4, presentationTime: time, isSync: not time})
            stored.add([cast(u8, size >> 24), cast(u8, (size >> 16) & 0xFF), cast(u8, (size >> 8) & 0xFF), cast(u8, size & 0xFF)])
            stored.add(part)
        }
    }

    var stream: H264.AvcStream
    expect stream.open(config.toSlice(), #move samples)
    var source = ByteSource.openMemory(stored.toSlice())
    for rank in 8_u64
    {
        var frame: PlanarFrame
        stream.IPictureTrack.seekTo(rank)
        if rank % 4
        {
            requireError(try stream.IPictureDecoder.decodeNextPlanes(ref source, ref frame), LostPictureError)
            continue
        }

        var expected: PlanarFrame
        expect stream.IPictureDecoder.decodeNextPlanes(ref source, ref frame)
        expect reader.decodeFramePlanesInto(ref expected, rank / 4)
        Swag.require(samePlanes(ref frame, ref expected))
    }
}
