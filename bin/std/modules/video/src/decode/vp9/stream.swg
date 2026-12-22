//! Format: VP9 picture track of a container.
//! Supported: Every profile, single and superframe packets, packets that show no picture, repeated pictures, seeks from key packets, `vpcC` records and WebM codec features.
//! Not supported: RGB, displayed pictures whose coded size differs from their track, and packets that decode a hidden picture after the displayed one.
//! Role: This file joins stored packets to the VP9 decoder and presents its pictures by display rank.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Pixel

// H.273 matrix coefficients code of a track that declares none.
const UnspecifiedMatrix = 2_u16

// What a container declares about a VP9 track before its first packet is read.
struct Configuration
{
    profile:  u8
    bitDepth: u8 = 8
    matrixCoefficients: u16 = UnspecifiedMatrix
}

impl Configuration
{
    // Rejects a declared format the picture decoder cannot reconstruct.
    //
    // Without a declaration the first picture carries the same answer in its header.
    mtd const checkSupported() fail
    {
        const RgbMatrix = 0_u16
        if .profile > 3
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support VP9 profile %", .profile))}
        }

        // The even profiles cannot code RGB, so their pictures correct a container that claims it.
        if .matrixCoefficients == RgbMatrix and (.profile & 1) != 0
        {
            fail UnsupportedFormatError{"video decoder does not support VP9 RGB pictures"}
        }
    }
}

// Reads the payload of an ISO-BMFF `vpcC` box, including its version and flags.
func readConfigurationRecord(bytes: [..] const u8)->Configuration fail
{
    const RecordSize = 12_u64
    if bytes.count < RecordSize
    {
        fail InvalidFormatError{"MP4 VP9 configuration is truncated"}
    }

    if bytes[0] != 1
    {
        fail UnsupportedFormatError{"MP4 VP9 configuration version is unsupported"}
    }

    let profile  = bytes[4]
    let bitDepth = bytes[6] >> 4
    let chromaSubsampling = (bytes[6] >> 1) & 7
    let matrix   = bytes[9]
    if profile > 3 or chromaSubsampling > 3
    {
        fail InvalidFormatError{"MP4 VP9 configuration has a reserved profile or chroma subsampling"}
    }

    // The odd profiles carry the layouts other than 4:2:0, and the upper two the deeper samples.
    let is420       = chromaSubsampling <= 1
    let isHighDepth = bitDepth == 10 or bitDepth == 12
    if is420 != ((profile & 1) == 0) or (profile >= 2 ? not isHighDepth : bitDepth != 8)
    {
        fail InvalidFormatError{"MP4 VP9 configuration contradicts its profile"}
    }

    if matrix == 0 and chromaSubsampling != 3
    {
        fail InvalidFormatError{"MP4 VP9 configuration declares RGB with subsampled chroma"}
    }

    if bytes[10] or bytes[11]
    {
        fail InvalidFormatError{"MP4 VP9 configuration has unexpected initialization data"}
    }

    return {profile, bitDepth, matrix}
}

// Reads the optional WebM codec features, a list of one-byte identifiers, sizes and values.
//
// The list only restates the picture headers and few writers store it, so an unknown feature or an
// incomplete list leaves the remaining answers to the pictures.
func readCodecFeatures(bytes: [..] const u8)->Configuration
{
    const ProfileFeature  = 1_u8
    const BitDepthFeature = 3_u8
    var result:   #returntype
    var position: u64
    while position + 2 < bytes.count
    {
        let size = bytes[position + 1]
        if size == 1
        {
            let value = bytes[position + 2]
            switch bytes[position]
            {
            case ProfileFeature:  result.profile = value
            case BitDepthFeature: result.bitDepth = value
            }
        }

        position += 2 + cast(u64, size)
    }

    return result
}

// The leading fields of a coded frame that a packet index reads without a decoder.
private struct FrameTag
{
    isKey:   bool
    isShown: bool
    unspecifiedMatrix: bool     // A key picture leaves the matrix to its container.
}

// Reads the marker, profile, kind and display flag, which the first byte holds whole.
private func readFrameTag(bytes: [..] const u8)->FrameTag fail
{
    const FrameMarker      = 2_u8
    const KeyColorByte     = 4_u64
    const UnspecifiedColor = 0_u8
    if not bytes.count or (bytes[0] >> 6) != FrameMarker
    {
        fail InvalidFormatError{"VP9 packet has an invalid frame marker"}
    }

    // Profile 3 is followed by a reserved bit.
    let isProfile3    = (bytes[0] & 0x30) == 0x30
    let flags         = isProfile3 ? bytes[0] & 7 : (bytes[0] >> 1) & 7
    let showsExisting = (flags & 4) != 0
    var tag: FrameTag
    tag.isShown = showsExisting or (flags & 1) != 0
    tag.isKey   = not showsExisting and (flags & 2) == 0
    if tag.isKey and bytes.count > KeyColorByte
    {
        // The colour space follows the sync code, after a bit-depth flag in the upper two profiles.
        let hasDepthFlag = (bytes[0] & 0x10) != 0
        let shift        = 5_u8 - cast(u8, hasDepthFlag) - cast(u8, isProfile3)
        tag.unspecifiedMatrix = ((bytes[KeyColorByte] >> shift) & 7) == UnspecifiedColor
    }

    return tag
}

// Reports whether a packet shows a picture and whether decoding can start with it.
//
// A damaged packet keeps a display rank, so its own picture reports the error and the rest of
// the track stays readable.
func summarizePacket(bytes: [..] const u8)->PacketSummary
{
    let packet = catch indexPacket(bytes) { return {showsPicture: true}; }
    var result: #returntype
    var offset: u64
    for frame in packet.frameCount
    {
        let end = offset + packet.frameSizes[frame]
        let tag = catch readFrameTag(bytes[offset until end]) { return {showsPicture: true}; }
        result.showsPicture = result.showsPicture or tag.isShown
        if not frame
        {
            result.startsWithKey = tag.isKey
        }

        offset = end
    }

    return result
}

// Decodes the VP9 packets of a container track by display rank.
#[Swag.NoCopy]
struct Stream
{
    decoder:            Decoder
    packets:            PacketTrack
    width:              s32
    height:             s32
    matrixCoefficients: u16 = UnspecifiedMatrix
    converted:          PlanarFrame     // Holds the pictures whose samples are not 8-bit planar YUV.
    inferMatrix:        bool            // The current key picture leaves its matrix unspecified.
}

impl Stream
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, config: Configuration, width, height: s32, undisplayed: [..] const SampleEntry = []) fail
    {
        try config.checkSupported()
        try DecodeOptions{}.checkImage(width, height, .RGB8)
        .width  = width
        .height = height
        .matrixCoefficients = config.matrixCoefficients
        try .packets.open(frames, prefix, undisplayed)
    }

    // Submits every coded frame of a packet and returns the picture it shows, if any.
    //
    // Scalable streams may show one picture per spatial layer; the last one is the packet's.
    private mtd submitPacket(data: [..] const u8, restarts: bool)->maybe *const DecodedPicture fail
    {
        let packet = try indexPacket(data)
        var picture: maybe *const DecodedPicture
        var shown:   bool
        var offset:  u64
        for frame in packet.frameCount
        {
            let end   = offset + packet.frameSizes[frame]
            let bytes = data[offset until end]
            let tag   = try readFrameTag(bytes)
            if restarts and not frame and not tag.isKey
            {
                // The references still held belong to another part of the track.
                fail InvalidFormatError{"VP9 packet marked as a key does not start with a key picture"}
            }

            picture = try .decoder.decodeFrame(bytes)
            shown   = shown or picture != null
            if tag.isKey
            {
                .inferMatrix = tag.unspecifiedMatrix
            }

            offset = end
        }

        if shown and not picture
        {
            fail UnsupportedFormatError{"VP9 packets with a hidden picture after the displayed one are not supported"}
        }

        return picture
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
            fail InvalidFormatError{"VP9 packet shows no picture at its presentation time"}
        }

        let surface = picture.frame()
        if surface.width != .width or surface.height != .height
        {
            fail UnsupportedFormatError{"VP9 pictures with a coded size other than their track's are not supported"}
        }

        .packets.advance()
        return surface
    }

    // Returns the matrix of a picture. One that names none takes the matrix its container declares, or the
    // usual one for its size.
    private mtd const matrix(surface: *const Surface)->YuvMatrix
    {
        if not .inferMatrix
        {
            return surface.format.matrix
        }

        switch .matrixCoefficients
        {
        case 1:     return .Bt709
        case 5, 6:  return .Bt601
        case 9, 10: return .Bt2020
        default:    return .width >= 1280 or .height > 576 ? .Bt709 : .Bt601
        }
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
