//! Format: AV1 picture track of a container.
//! Supported: Profiles 0 through 2, packets of one temporal unit, seeks from key packets, and `av1C` records.
//! Not supported: RGB, and seeks from forward key pictures alone.
//! Role: This file joins stored packets to the AV1 decoder and presents its pictures by display rank.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Pixel

// What a container declares about an AV1 track before its first packet is read.
struct Configuration
{
    profile:            u8
    bitDepth:           u32
    monochrome:         bool
    shiftX:             u32     // How the chroma planes divide the luma sides.
    shiftY:             u32
    matrixCoefficients: u16 = UnspecifiedMatrix     // The code of H.273.
    setup:   Array!{u8}     // The units to decode before the first packet.
}

impl Configuration
{
    // Returns the chroma sampling as the code MPEG formats use: none, 4:2:0, 4:2:2, then 4:4:4.
    mtd const chromaFormat()->u8
    {
        return .monochrome ? 0 : (.shiftY ? 1 : (.shiftX ? 2 : 3))
    }
}

// Rejects the pictures that no planar YUV matrix describes.
private func checkMatrix(matrix: u32) fail
{
    const RgbMatrix = 0_u32
    if matrix == RgbMatrix
    {
        fail UnsupportedFormatError{"video decoder does not support AV1 RGB pictures"}
    }
}

// Reads the payload of an ISO-BMFF `av1C` box, which Matroska stores as private data too.
func readConfigurationRecord(bytes: [..] const u8)->Configuration fail
{
    const RecordSize = 4_u64
    if bytes.count < RecordSize
    {
        fail InvalidFormatError{"AV1 configuration is truncated"}
    }

    if bytes[0] != 0x81
    {
        fail UnsupportedFormatError{"AV1 configuration version is unsupported"}
    }

    var result: Configuration
    result.profile = bytes[1] >> 5
    if result.profile > 2
    {
        fail UnsupportedFormatError{"AV1 decoding supports profiles 0 through 2"}
    }

    result.bitDepth   = bytes[2] & 0x40 ? (bytes[2] & 0x20 ? 12 : 10) : 8
    result.monochrome = (bytes[2] & 0x10) != 0
    result.shiftX     = (bytes[2] >> 3) & 1
    result.shiftY     = (bytes[2] >> 2) & 1
    let units = bytes[RecordSize until bytes.count]
    var position: u64
    while position < units.count
    {
        let unit = try readUnit(units, ref position)
        if unit.kind == SequenceHeaderUnit
        {
            var bits   = BitReader{bytes: unit.payload}
            discard try readSequenceHeader(ref bits)
        }
    }

    result.setup.add(units)
    return #move result
}

// Reports whether a packet shows a picture and whether decoding can start with it.
//
// A damaged packet keeps a display rank, so its own picture reports the error and the rest of
// the track stays readable.
func summarizePacket(bytes: [..] const u8)->PacketSummary
{
    return catch readSummary(bytes) orelse {showsPicture: true}
}

private func readSummary(bytes: [..] const u8)->PacketSummary fail
{
    var result:   #returntype
    var position: u64
    var isStill:  bool
    var isFirst = true
    while position < bytes.count
    {
        let unit = try readUnit(bytes, ref position)
        var bits = BitReader{bytes: unit.payload}
        if unit.kind == SequenceHeaderUnit
        {
            let header = try readSequenceHeader(ref bits)
            isStill = header.reducedStill
        }

        if unit.kind != FrameHeaderUnit and unit.kind != FrameUnit
        {
            continue
        }

        var isKey = isStill
        var shows = isStill
        if not isStill
        {
            let showsExisting = try bits.flag()
            isKey = not showsExisting and not try bits.read(2)
            shows = showsExisting or try bits.flag()
        }

        result.startsWithKey = result.startsWithKey or (isFirst and isKey and shows)
        result.showsPicture  = result.showsPicture or shows
        isFirst = false
    }

    return result
}

// Decodes the AV1 packets of a container track by display rank.
#[Swag.NoCopy]
struct Stream
{
    decoder:   Decoder
    packets:   PacketTrack
    config:    Configuration
    width:     s32
    height:    s32
    converted: PlanarFrame     // Holds the pictures whose samples are not 8-bit planar YUV.
}

impl Stream
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, config: #move Configuration, width, height: s32, undisplayed: [..] const SampleEntry = []) fail
    {
        try DecodeOptions{}.checkImage(width, height, .RGB8)
        .config = #move config
        .width  = width
        .height = height
        try .packets.open(frames, prefix, undisplayed)
    }

    private mtd submitPacket(data: [..] const u8, restarts: bool)->maybe *const Surface fail
    {
        if restarts
        {
            // The references still held belong to another part of the track.
            .decoder.reset()
            discard try .decoder.decodePacket(.config.setup.toSlice())
        }

        return try .decoder.decodePacket(data)
    }

    private mtd decodePicture(source: *ByteSource)->*const Surface fail
    {
        let range = try .packets.nextPackets()
        defer #fail .packets.forgetHistory()
        for index in range.first until range.wanted
        {
            let data = try .packets.readPacket(source, index)
            discard try .submitPacket(data, range.restarts and index == range.first)
        }

        let data    = try .packets.readPacket(source, range.wanted)
        let picture = try .submitPacket(data, range.restarts and range.first == range.wanted)
        if not picture
        {
            fail InvalidFormatError{"AV1 packet shows no picture at its presentation time"}
        }

        try checkMatrix(picture.matrix)
        .packets.advance()
        return picture
    }

    // Returns the matrix of a picture. One that names none takes the matrix its container declares, or the
    // usual one for its size.
    private mtd const matrix(surface: *const Surface)->YuvMatrix
    {
        let named = surface.matrix != UnspecifiedMatrix
        return declaredMatrix(named ? cast(u16, surface.matrix) : .config.matrixCoefficients, .width, .height)
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        let surface = try .decodePicture(source)
        var view    = surface.view(ref .converted)
        view.matrix = .matrix(surface)
        view.convertToRgb(target)
    }

    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let surface = try .decodePicture(source)
        surface.copyTo(target)
        target.matrix = .matrix(surface)
    }
}
