#global #[Swag.StrictSafety]
#global private

using Core

const Copies      = 40_u64
const PaddingSize = 1024 * 1024_u64
const PackHead    = 20_u64     // Key and length.
const Fill        = [0x06_u8, 0x0E, 0x2B, 0x34, 1, 1, 1, 2, 3, 1, 2, 0x10, 1, 0, 0, 0, 0x83]

// Where the parts of a fixture are: its body partition, its essence, its footer and the index segment in there.
struct Piece
{
    name:        string
    frames:      u64
    units:       u64 = 1     // Edit units of a frame.
    bodyPack:    u64
    essence:     u64
    footerPack:  u64
    segment:     u64
    segmentSize: u64
    entrySize:   u64
}

const FramePiece = Piece{
    name: "ffmpeg-mxf-mpeg2",
    frames: 10,
    bodyPack: 6144,
    essence: 6656,
    footerPack: 76_288,
    segment: 76_800,
    segmentSize: 297,
    entrySize: 15}
const FieldPiece = Piece{
    name: "generated-mxf-h264-fields",
    frames: 50,
    units: 2,
    bodyPack: 5120,
    essence: 5632,
    footerPack: 14_438,
    segment: 14_562,
    segmentSize: 1217,
    entrySize: 11}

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

// Makes the sequences of the header state how many edit units the copies of `from` have.
func stateLength(bytes: *Array!{u8}, from: Piece)
{
    for index in from.bodyPack - 12 where Slice.equals(bytes.toSlice()[index until index + 4], [2_u8, 2, 0, 8])
    {
        setInteger(bytes, index + 4, Copies * from.frames * from.units, 8)
    }
}

enum TableForm
{
    Right
    OffPackets     // The entries point between packets.
    OffUnits       // They point one group of pictures too late.
    Missing
}

// Writes copies of `from` that follow each other, each one a partition with room before its essence.
func writeCopies(path: string, from: Piece, form: TableForm)
{
    let piece       = expect File.readAllBytes(videoFixturePath(Format.toString("%.mxf", from.name)))
    let essenceSize = from.footerPack - from.essence
    let unitCount   = from.frames * from.units
    var bytes: Array!{u8}
    var parts: Array!{u64}
    bytes.reserve(Copies * (essenceSize + PaddingSize + 1024) + 128 * 1024)
    bytes.add(piece.toSlice()[until from.bodyPack])

    stateLength(ref bytes, from)

    parts.add(0)
    for copy in Copies
    {
        let start = bytes.count
        parts.add(start)
        bytes.add(piece.toSlice()[from.bodyPack until from.essence])
        setInteger(ref bytes, start + PackHead + 8, start, 8)
        setInteger(ref bytes, start + PackHead + 52, copy * essenceSize, 8)
        bytes.add(Fill)
        bytes.resize(bytes.count + 3)
        setInteger(ref bytes, bytes.count - 3, PaddingSize, 3)
        bytes.resize(bytes.count + PaddingSize)
        bytes.add(piece.toSlice()[from.essence until from.footerPack])
    }

    let footer = bytes.count
    if form == .Missing
    {
        expect File.writeAllBytes(path, bytes.toSlice())
        return
    }

    parts.add(footer)
    bytes.add(piece.toSlice()[from.footerPack until from.segment])
    setInteger(ref bytes, footer + PackHead + 8, footer, 8)
    setInteger(ref bytes, footer + PackHead + 40, Copies * from.segmentSize, 8)
    for copy in Copies
    {
        let start = bytes.count
        bytes.add(piece.toSlice()[from.segment until from.segment + from.segmentSize])
        setInteger(ref bytes, findProperty(ref bytes, start, 0x3F0C), copy * unitCount, 8)
        let entries = findProperty(ref bytes, start, 0x3F0A) + 8
        for index in unitCount
        {
            let at     = entries + index * from.entrySize + 3
            var offset = copy * essenceSize
            for byte, rank in bytes.toSlice()[at until at + 8]
            {
                offset += cast(u64, byte) << cast(u32, 8 * (7 - rank))
            }

            switch form
            {
            case .OffPackets: offset += 1000
            case .OffUnits:   offset = Math.min(offset + essenceSize, (Copies - 1) * essenceSize)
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
        writeCopies(path, FramePiece, form)
        videoRequireNearbyPictures(path, FramePiece.name, Copies, FramePiece.frames, isPlaced: form == .Right)
    }

    // The units of these tables are fields.
    writeCopies(path, FieldPiece, .Right)
    videoRequireNearbyPictures(path, FieldPiece.name, Copies, FieldPiece.frames, isPlaced: true)
}

// Writes copies of one piece that holds every picture of the fixture `from`. The index table counts the pieces, as
// SMPTE ST 381-2 clause 7.3 has it.
func writePieces(path: string, from: Piece)
{
    const PictureItem   = 0x15_u8
    const ElementType   = 14_u64     // In a key.
    const CustomWrapped = 7_u8
    let file = expect File.readAllBytes(videoFixturePath(Format.toString("%.mxf", from.name)))
    var piece: Array!{u8}
    var bytes: Array!{u8}
    bytes.reserve(Copies * PaddingSize + 64 * 1024)
    bytes.add(file.toSlice()[until from.essence])
    stateLength(ref bytes, from)

    // The track states the end of the keys of its essence.
    var at = from.essence
    while at < from.footerPack
    {
        let size = cast(u64, Math.make32(0, file[at + 17], file[at + 18], file[at + 19]))
        Swag.require(file[at + 16] == 0x83)
        if file[at + 8] == 0x0D and file[at + 10] == 3 and file[at + 12] == PictureItem
        {
            if piece.isEmpty()
            {
                piece.add(file.toSlice()[at until at + PackHead])
                let number = Slice.findSubslice(bytes.toSlice(), piece.toSlice()[12 until 16])
                bytes[number + 2]  = CustomWrapped
                piece[ElementType] = CustomWrapped
            }

            piece.add(file.toSlice()[at + PackHead until at + PackHead + size])
        }

        at += PackHead + size
    }

    setInteger(ref piece, 17, piece.count - PackHead, 3)
    for _ in Copies
    {
        let end = bytes.count + PaddingSize
        bytes.add(piece.toSlice())
        bytes.add(Fill)
        bytes.resize(bytes.count + 3)
        setInteger(ref bytes, bytes.count - 3, end - bytes.count, 3)
        bytes.resize(end)
    }

    // The table states units of 1 MiB, 25/10 of them a second.
    let footer = bytes.count
    setInteger(ref bytes, PackHead + 24, footer, 8)
    setInteger(ref bytes, from.bodyPack + PackHead + 24, footer, 8)
    bytes.add(file.toSlice()[from.footerPack until from.segment])
    let segment = bytes.count
    setInteger(ref bytes, footer + PackHead + 8, footer, 8)
    setInteger(ref bytes, footer + PackHead + 24, footer, 8)
    bytes.add([0x06, 0x0E, 0x2B, 0x34, 2, 0x53, 1, 1, 0x0D, 1, 2, 1, 1, 0x10, 1, 0, 60])
    bytes.add([0x3F, 0x0B, 0, 8, 0, 0, 0, 25, 0, 0, 0, 10])
    bytes.add([0x3F, 0x0C, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0])
    bytes.add([0x3F, 0x0D, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0])
    bytes.add([0x3F, 0x05, 0, 4, 0, 0x10, 0, 0])
    bytes.add([0x3F, 0x06, 0, 4, 0, 0, 0, 2])
    bytes.add([0x3F, 0x07, 0, 4, 0, 0, 0, 1])
    setInteger(ref bytes, footer + PackHead + 40, bytes.count - segment, 8)
    expect File.writeAllBytes(path, bytes.toSlice())
}

// A table can count the pieces of the essence, whose pictures it does not place.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-nearby-%.mxf", Guid128.random()))
    defer discard catch File.delete(path)
    writePieces(path, FramePiece)
    videoRequireNearbyPictures(path, FramePiece.name, Copies, FramePiece.frames, isPlaced: true)
}

// Tables that point to other pictures show those, which then get their own rank.
#test
{
    const Wanted = 255_u64
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-nearby-%.mxf", Guid128.random()))
    defer discard catch File.delete(path)
    writeCopies(path, FramePiece, .OffUnits)

    // Held, the index of the whole file cannot give the picture before the tables do.
    Atomic.exchange(ref g_HoldIndexing, 1)
    defer Atomic.exchange(ref g_HoldIndexing, 0)
    var reader   = expect Reader.open(path)
    var picture: PlanarFrame
    let position = expect reader.decodeFramePlanesNear(ref picture, (cast(f64, Wanted) + 0.5) / 25)
    videoRequirePicture(ref picture, FramePiece.name, Wanted % FramePiece.frames)
    Swag.require(position.isProvisional)
    Atomic.exchange(ref g_HoldIndexing, 0)
    reader.waitForIndex()

    let final = expect reader.resolvePosition(position)
    Swag.require(final.index == Wanted + FramePiece.frames)
}
