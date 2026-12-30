#global #[Swag.StrictSafety]

#global private

using Core

const FixtureName   = "ffmpeg-flv-h264-aac"
const FixtureFrames = 50_u64
const FixtureTime   = 2000_u64     // In milliseconds.
const Copies        = 40_u64
const PaddingSize   = 1024 * 1024_u64
const FirstTag      = 13_u64
const TagHeader     = 11_u64

func addInteger(bytes: *Array!{u8}, value, size: u64)
{
    for index in size
    {
        bytes.add(cast(u8, (value >> cast(u32, 8 * (size - 1 - index))) & 255))
    }
}

func addName(bytes: *Array!{u8}, name: string)
{
    addInteger(bytes, name.count, 2)
    bytes.add(cast([..] const u8, name))
}

func addNumbers(bytes: *Array!{u8}, name: string, values: [..] const f64)
{
    addName(bytes, name)
    bytes.add(10)
    addInteger(bytes, values.count, 4)
    for value in values
    {
        bytes.add(0)
        addInteger(bytes, cast #bit(u64, value), 8)
    }
}

// Appends a script tag that holds `body`.
func addScript(bytes, body: *Array!{u8})
{
    bytes.add(18)
    addInteger(bytes, body.count, 3)
    addInteger(bytes, 0, 7)
    bytes.add(body.toSlice())
    addInteger(bytes, body.count + TagHeader, 4)
}

// Returns a script tag that says where the copies start, `error` bytes away.
func listKeyframes(size, stride, error: u64)->Array!{u8}
{
    var body: Array!{u8}
    body.add(2)
    addName(ref body, "onMetaData")
    body.add(8)
    addInteger(ref body, 2, 4)
    addName(ref body, "duration")
    body.add(0)
    addInteger(ref body, 0, 8)
    addName(ref body, "keyframes")
    body.add(3)
    var times, positions: Array!{f64}
    for index in Copies
    {
        times.add(cast(f64, index * FixtureTime) / 1000)
        positions.add(cast(f64, size + index * stride + error))
    }

    addNumbers(ref body, "filepositions", positions.toSlice())
    addNumbers(ref body, "times", times.toSlice())
    for _ in 2
    {
        addInteger(ref body, 9, 3)
    }

    var result: #returntype
    addScript(ref result, ref body)
    return result
}

// Writes copies of the fixture that follow each other, with room between them.
func writeCopies(path: string, listed: bool, error: u64)
{
    let piece = expect File.readAllBytes(videoFixturePath(Format.toString("%.flv", FixtureName)))
    var padding, empty: Array!{u8}
    empty.resize(PaddingSize)
    addScript(ref padding, ref empty)

    let stride   = piece.count - FirstTag + padding.count
    let listSize = listed ? listKeyframes(0, 0, 0).count : 0
    var bytes: Array!{u8}
    bytes.reserve(FirstTag + listSize + Copies * stride)
    bytes.add(piece.toSlice()[until FirstTag])
    if listed
    {
        let first = Math.make32(0, piece[FirstTag + 1], piece[FirstTag + 2], piece[FirstTag + 3]) + TagHeader + 4
        bytes.add(listKeyframes(FirstTag + listSize + first, stride, error).toSlice())
    }

    for copy in Copies
    {
        let start = bytes.count
        bytes.add(piece.toSlice()[FirstTag until piece.count])
        var at = start
        while at < bytes.count
        {
            let size = Math.make32(0, bytes[at + 1], bytes[at + 2], bytes[at + 3])
            let time = Math.make32(bytes[at + 7], bytes[at + 4], bytes[at + 5], bytes[at + 6]) + copy * FixtureTime
            bytes[at + 4] = cast(u8, (time >> 16) & 255)
            bytes[at + 5] = cast(u8, (time >> 8) & 255)
            bytes[at + 6] = cast(u8, time & 255)
            at += TagHeader + size + 4
        }

        bytes.add(padding.toSlice())
    }

    expect File.writeAllBytes(path, bytes.toSlice())
}

// A time of a long file shows before every tag was read: the tags around it say where it is, and so does a
// list of the key pictures. A list that is wrong changes nothing.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-nearby-%.flv", Guid128.random()))
    defer discard catch File.delete(path)
    for form in 3_u64
    {
        writeCopies(path, listed: form != 0, error: form == 2 ? 70_000 : 0)
        videoRequireNearbyPictures(path, FixtureName, Copies, FixtureFrames, isPlaced: true)
    }
}
