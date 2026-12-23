#global private

using Core

const FixtureName   = "ffmpeg-mxf-mpeg2"
const FixtureFrames = 10_u64
const Copies        = 40_u64
const PaddingSize   = 1024 * 1024_u64

// Where the parts of the fixture are: its body partition, its essence, its footer and the index segment
// in there.
const BodyPack    = 6144_u64
const Essence     = 6656_u64
const FooterPack  = 76_288_u64
const Segment     = 76_800_u64
const SegmentSize = 297_u64
const PackHead    = 20_u64     // Key and length.
const EntrySize   = 15_u64
const EssenceSize = FooterPack - Essence

func setInteger(bytes: *Array!{u8}, at, value, size: u64)
{
    for index in size
    {
        bytes[at + index] = cast(u8, (value >> cast(u32, 8 * (size - 1 - index))) & 255)
    }
}

// Returns where the value of the property `tag` starts in the index segment at `start`.
func findProperty(bytes: *const Array!{u8}, start: u64, tag: u16)->u64
{
    var at = start + PackHead
    while Math.make16(bytes[at], bytes[at + 1]) != tag
    {
        at += Math.make16(bytes[at + 2], bytes[at + 3]) + 4
    }

    return at + 4
}

enum TableForm
{
    Right
    OffPackets     // The entries point between packets.
    OffUnits       // They point one group of pictures too late.
    Missing
}

// Writes copies of the fixture that follow each other, each one a partition with room before its essence.
func writeCopies(path: string, form: TableForm)
{
    const Fill = [0x06_u8, 0x0E, 0x2B, 0x34, 1, 1, 1, 2, 3, 1, 2, 0x10, 1, 0, 0, 0, 0x83]
    let piece = expect File.readAllBytes(videoFixturePath(Format.toString("%.mxf", FixtureName)))
    var bytes: Array!{u8}
    var parts: Array!{u64}
    bytes.reserve(Copies * (EssenceSize + PaddingSize + 1024) + 128 * 1024)
    bytes.add(piece.toSlice()[until BodyPack])

    // The sequences state how many edit units there are.
    for index in BodyPack - 12 where Slice.equals(bytes.toSlice()[index until index + 4], [2_u8, 2, 0, 8])
    {
        setInteger(ref bytes, index + 4, Copies * FixtureFrames, 8)
    }

    parts.add(0)
    for copy in Copies
    {
        let start = bytes.count
        parts.add(start)
        bytes.add(piece.toSlice()[BodyPack until Essence])
        setInteger(ref bytes, start + PackHead + 8, start, 8)
        setInteger(ref bytes, start + PackHead + 52, copy * EssenceSize, 8)
        bytes.add(Fill)
        bytes.resize(bytes.count + 3)
        setInteger(ref bytes, bytes.count - 3, PaddingSize, 3)
        bytes.resize(bytes.count + PaddingSize)
        bytes.add(piece.toSlice()[Essence until FooterPack])
    }

    let footer = bytes.count
    if form == .Missing
    {
        expect File.writeAllBytes(path, bytes.toSlice())
        return
    }

    parts.add(footer)
    bytes.add(piece.toSlice()[FooterPack until Segment])
    setInteger(ref bytes, footer + PackHead + 8, footer, 8)
    setInteger(ref bytes, footer + PackHead + 40, Copies * SegmentSize, 8)
    for copy in Copies
    {
        let start = bytes.count
        bytes.add(piece.toSlice()[Segment until Segment + SegmentSize])
        setInteger(ref bytes, findProperty(ref bytes, start, 0x3F0C), copy * FixtureFrames, 8)
        let entries = findProperty(ref bytes, start, 0x3F0A) + 8
        for index in FixtureFrames
        {
            let at     = entries + index * EntrySize + 3
            var offset = copy * EssenceSize
            for byte, rank in bytes.toSlice()[at until at + 8]
            {
                offset += cast(u64, byte) << cast(u32, 8 * (7 - rank))
            }

            switch form
            {
            case .OffPackets: offset += 1000
            case .OffUnits:   offset = Math.min(offset + EssenceSize, (Copies - 1) * EssenceSize)
            default:          break
            }

            setInteger(ref bytes, at, offset, 8)
        }
    }

    // The random index pack lists every partition.
    let random = bytes.count
    let end    = bytes.count + PackHead + parts.count * 12 + 4
    bytes.add([0x06, 0x0E, 0x2B, 0x34, 2, 5, 1, 1, 0x0D, 1, 2, 1, 1, 0x11, 1, 0, 0x83])
    bytes.resize(end)
    setInteger(ref bytes, random + 17, parts.count * 12 + 4, 3)
    for part, index in parts
    {
        setInteger(ref bytes, random + PackHead + index * 12, part and part != footer ? 1 : 0, 4)
        setInteger(ref bytes, random + PackHead + index * 12 + 4, part, 8)
    }

    setInteger(ref bytes, end - 4, end - random, 4)
    expect File.writeAllBytes(path, bytes.toSlice())
}

// A time of a long file shows before every packet was read when the index tables say where it is. Without
// them, or with tables that lie, it waits for the index and is the same.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-nearby-%.mxf", Guid128.random()))
    defer discard catch File.delete(path)
    for form in [TableForm.Right, .Missing, .OffPackets]
    {
        writeCopies(path, form)
        videoRequireNearbyPictures(path, FixtureName, Copies, FixtureFrames, isPlaced: form == .Right)
    }
}

// Tables that point to other pictures show those, which then get their own rank.
#test
{
    const Wanted = 255_u64
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-nearby-%.mxf", Guid128.random()))
    defer discard catch File.delete(path)
    writeCopies(path, .OffUnits)
    var reader   = expect Reader.open(path)
    var picture: PlanarFrame
    let position = expect reader.decodeFramePlanesNear(ref picture, (cast(f64, Wanted) + 0.5) / 25)
    videoRequirePicture(ref picture, FixtureName, Wanted % FixtureFrames)
    while not reader.frameCount()
    {
        Threading.Thread.sleep(1_ms)
    }

    let final = expect reader.resolvePosition(position)
    Swag.require(final.index == Wanted + (position.isProvisional ? FixtureFrames : 0))
}
