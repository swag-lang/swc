#global private

using Core, Core.Errors

// Returns where each unit of `kind` starts in an Annex B stream, its start code included.
func unitOffsets(bytes: [..] const u8, kind: u8)->Array!{u64}
{
    var offsets: Array!{u64}
    var at = 0_u64
    while at + 3 < bytes.count
    {
        if bytes[at] or bytes[at + 1] or bytes[at + 2] != 1
        {
            at += 1
            continue
        }

        if (bytes[at + 3] & 31) == kind
        {
            offsets.add(at and not bytes[at - 1] ? at - 1 : at)
        }

        at += 3
    }

    return offsets
}

func readPictures(reader: *Reader)->Array!{PlanarFrame}
{
    var pictures: Array!{PlanarFrame}
    pictures.resize(reader.frameCount())
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref pictures[index], index)
    }

    return #move pictures
}

func samePlanes(a, b: *const PlanarFrame)->bool
{
    return a.width == b.width and
           a.height == b.height and
           Slice.equals(a.luma.toSlice(), b.luma.toSlice()) and
           Slice.equals(a.chromaB.toSlice(), b.chromaB.toSlice()) and
           Slice.equals(a.chromaR.toSlice(), b.chromaR.toSlice())
}

// Requires every picture of `bytes`, reached in order and by seeks, to be one of the last pictures
// of the stream it was cut out of.
func requireTail(bytes: [..] const u8, whole: Array!{PlanarFrame}, count: u64)
{
    var reader = expect Reader.openMemory("cut.h264", bytes)
    Swag.require(reader.frameCount() == count and reader.syncFrameAt(0) == 0)
    let first    = whole.count - count
    let pictures = readPictures(ref reader)
    for ref picture, index in pictures
    {
        Swag.require(samePlanes(picture, ref whole[first + index]))
    }

    var picture: PlanarFrame
    for step in count
    {
        let index = count - 1 - step
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(samePlanes(ref picture, ref whole[first + index]))
    }
}

// A stream that refreshes its pictures column by column has one IDR picture. Cut at a later recovery
// point, it starts with the first picture whose refresh is complete.
#test
{
    let bytes    = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-gradual-refresh.h264"))
    var reader   = expect Reader.openMemory("whole.h264", bytes.toSlice())
    let whole    = readPictures(ref reader)
    let sets     = unitOffsets(bytes.toSlice(), 7)
    let slices   = unitOffsets(bytes.toSlice(), 1)
    let messages = unitOffsets(bytes.toSlice(), 6)
    Swag.require(whole.count == 75 and sets.count == 4)
    requireTail(bytes.toSlice()[sets[1] until bytes.count], whole, 43)

    // Each picture reached by a seek of its own, most of them from a recovery point.
    for step in 15_u64
    {
        let rank  = 74 - step * 5
        var fresh = expect Reader.openMemory("whole.h264", bytes.toSlice())
        var picture: PlanarFrame
        expect fresh.decodeFramePlanesInto(ref picture, rank)
        Swag.require(samePlanes(ref picture, ref whole[rank]))
    }

    // What a cut leaves before the recovery point has lost its references.
    var stray: Array!{u8}
    stray.add(bytes.toSlice()[sets[0] until messages[0]])
    var last = 0_u64
    while slices[last + 1] < sets[1]
    {
        last += 1
    }

    stray.add(bytes.toSlice()[slices[last] until bytes.count])
    requireTail(stray.toSlice(), whole, 43)

    // Too short to complete one refresh, or without any place to start.
    requireError(try Reader.openMemory("short.h264", bytes.toSlice()[sets[1] until slices[last + 4]]), UnsupportedFormatError)
    stray.resize(messages[0] - sets[0])
    stray.add(bytes.toSlice()[slices[last - 3] until sets[1]])
    requireError(try Reader.openMemory("lost.h264", stray.toSlice()), UnsupportedFormatError)
}

// Writers of MP4 and Matroska files mark both kinds of recovery point as places a decode can start
// from, although the pictures of a gradual refresh predict from earlier ones, and those shown before
// an open group do too.
#test
{
    const Names = [
        ["ffmpeg-h264-gradual-refresh.h264", "ffmpeg-h264-gradual-refresh.mp4", "ffmpeg-h264-gradual-refresh.mkv"],
        ["ffmpeg-h264-open-gop.h264", "ffmpeg-h264-open-gop.mp4", "ffmpeg-h264-open-gop.mkv"]]
    for names in Names
    {
        var stream = expect Reader.open(videoFixturePath(names[0]))
        let whole  = readPictures(ref stream)
        for name in [names[1], names[2]]
        {
            var reader = expect Reader.open(videoFixturePath(name))
            for step in whole.count
            {
                let rank = whole.count - 1 - step
                var picture: PlanarFrame
                expect reader.decodeFramePlanesInto(ref picture, rank)
                Swag.require(samePlanes(ref picture, ref whole[rank]), name)
                if step % 7
                {
                    continue
                }

                var fresh = expect Reader.open(videoFixturePath(name))
                expect fresh.decodeFramePlanesInto(ref picture, rank)
                Swag.require(samePlanes(ref picture, ref whole[rank]), name)
            }
        }
    }
}

// A far seek in a Matroska file indexes only what follows a cue. It takes an earlier cue when the
// refresh that starts at the nearest one is not complete at the position.
#test
{
    let path  = videoFixturePath("ffmpeg-h264-gradual-refresh-long.mkv")
    var plain = expect Reader.open(path)
    var whole: Array!{PlanarFrame}
    whole.resize(1000)
    for index in whole.count
    {
        expect plain.decodeFramePlanesInto(ref whole[index], index)
    }

    for step in 90_u64
    {
        let rank  = 999 - step * 11
        var fresh = expect Reader.open(path)
        for wanted in [rank, rank - 6, rank + 1] where wanted < whole.count
        {
            var picture: PlanarFrame
            expect fresh.decodeFramePlanesInto(ref picture, wanted)
            Swag.require(samePlanes(ref picture, ref whole[wanted]))
        }
    }
}

// An intra picture with a recovery point starts a decode. The pictures shown before it that follow it
// in the stream refer to the previous group, and are left out when that group is not there.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-open-gop.h264"))
    var reader = expect Reader.openMemory("whole.h264", bytes.toSlice())
    let whole  = readPictures(ref reader)
    let sets   = unitOffsets(bytes.toSlice(), 7)
    let second = reader.syncFrameAt(1)
    Swag.require(whole.count == 75 and second == 10 and reader.syncFrameAt(second + 1) == 20)
    requireTail(bytes.toSlice()[sets[1] until bytes.count], whole, whole.count - second)
    for step in whole.count
    {
        let rank = whole.count - 1 - step
        var picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(samePlanes(ref picture, ref whole[rank]))
    }
}

// MP4 and Matroska files cut in the middle of a gradual refresh start with pictures whose references
// are gone. The first complete picture stands for them, as for any stream clipped inside a group.
#test
{
    var stream = expect Reader.open(videoFixturePath("ffmpeg-h264-gradual-refresh.h264"))
    let whole  = readPictures(ref stream)
    for name in ["ffmpeg-h264-cut-refresh.mp4", "ffmpeg-h264-cut-refresh.mkv"]
    {
        const Hidden = 29_u64
        const Count  = 72_u64
        const Lost   = 75_u64 - Count
        var reader = expect Reader.open(videoFixturePath(name))
        var picture: PlanarFrame
        for step in Count * 2
        {
            let index = step < Count ? step : Count * 2 - 1 - step
            expect reader.decodeFramePlanesInto(ref picture, index)
            Swag.require(samePlanes(ref picture, ref whole[Lost + Math.max(index, Hidden)]), name)
        }

        Swag.require(reader.syncFrameAt(0) == Hidden, name)
        for index in [0_u64, 28, 29, 30, 50, 71]
        {
            var fresh = expect Reader.open(videoFixturePath(name))
            expect fresh.decodeFramePlanesInto(ref picture, index)
            Swag.require(samePlanes(ref picture, ref whole[Lost + Math.max(index, Hidden)]), name)
        }
    }
}
