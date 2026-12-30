//! Format: VP9 picture track of a container.
//! Supported: Every profile, single and superframe packets, packets that show no picture, repeated pictures, seeks from key packets, tracks that start with an intra-only picture, `vpcC` records and WebM codec features.
//! Not supported: RGB.
//! Role: This file joins stored packets to the VP9 decoder and presents its pictures by display rank.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core, Core.Errors, Pixel

// What a container declares about a VP9 track before its first packet is read.
struct Configuration
{
    profile:  u8
    bitDepth: u8 = 8
    color:    FrameColor     // Colors of the pictures that declare none.
}

impl Configuration
{
    // Rejects a declared format the picture decoder cannot reconstruct.
    //
    // Without a declaration the first picture carries the same answer in its header.
    mtd const checkSupported() fail
    {
        if .profile > 3
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support VP9 profile %", .profile))}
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

    return {profile, bitDepth, {range: bytes[6] & 1 ? .Full : .Limited,
                                primaries: colorCode(bytes[7]),
                                transfer: colorCode(bytes[8]),
                                matrix: matrix}}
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
    isKey:       bool
    isShown:     bool
    isIntraOnly: bool     // It decodes alone like a key, but replaces only some of the references.
}

// Reads the marker, profile, kind and display flag, which the first byte holds whole.
private func readFrameTag(bytes: [..] const u8)->FrameTag fail
{
    const FrameMarker = 2_u8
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
    if not tag.isShown and not tag.isKey and bytes.count > 1
    {
        // The flag follows the error resilience flag, which that reserved bit moves by one place.
        tag.isIntraOnly = (bytes[1] & (isProfile3 ? 0x40_u8 : 0x80_u8)) != 0
    }

    return tag
}

// Reports whether a packet shows a picture and whether decoding can start with it.
//
// A damaged packet keeps a display rank, so its own picture reports the error and the rest of
// the track stays readable.
func summarizePacket(bytes: [..] const u8)->PacketSummary
{
    let packet = catch indexPacket(bytes) { return {showsPicture: true} }
    var result: #returntype
    var offset: u64
    for frame in packet.frameCount
    {
        let end = offset + packet.frameSizes[frame]
        let tag = catch readFrameTag(bytes[offset until end]) { return {showsPicture: true} }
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
    decoder:   Decoder
    packets:   PacketTrack
    width:     s32
    height:    s32
    converted: PlanarFrame     // Holds the pictures whose samples are not 8-bit planar YUV.
    output:    DisplayOutput
}

impl Stream
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, config: Configuration, width, height: s32, undisplayed: [..] const SampleEntry = []) fail
        where ends .packets.displayed
        where ends .packets.samples
        where ends .packets
    {
        try config.checkSupported()
        try DecodeOptions{}.checkImage(width, height, .RGB8)
        .width  = width
        .height = height
        .packets.triesFirst = true
        try .packets.open(frames, prefix, undisplayed)
    }

    // Submits every coded frame of a packet and returns the picture it shows, if any.
    //
    // Scalable streams may show one picture per spatial layer; the last one is the packet's.
    private mtd submitPacket(data: [..] const u8, restarts: bool)->maybe *const DecodedPicture fail
    {
        let packet = try indexPacket(data)
        var shown:  maybe *const DecodedPicture
        var offset: u64
        for frame in packet.frameCount
        {
            let end   = offset + packet.frameSizes[frame]
            let bytes = data[offset until end]
            let tag   = try readFrameTag(bytes)
            if restarts and not frame and not tag.isKey
            {
                if not tag.isIntraOnly
                {
                    fail InvalidFormatError{"VP9 packet marked as a key does not start with a key picture"}
                }

                // The references still held belong to another part of the track. A picture that
                // needs more of them than the intra-only ones have replaced finds an empty slot.
                .decoder.reset()
            }

            // The shown picture survives the hidden ones after it.
            let picture = try .decoder.decodeFrame(bytes)
            if picture
            {
                shown = picture
            }

            offset = end
        }

        return shown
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

        .packets.advance()
        return picture.frame()
    }

    // Returns the matrix of a picture. One that names none takes the matrix its container declares, or the
    // usual one for its size.
    private mtd const matrix(surface: *const Surface)->YuvMatrix
    {
        if surface.format.namesMatrix
        {
            return surface.format.matrix
        }

        return declaredMatrix(.output.declared.matrix, .width, .height, not surface.format.shiftX)
    }
}

internal impl IPictureDecoder for Stream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height}

    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
        where ends me
        where ends source.window
        where ends target
        where source.window apart from me
        where me apart from source
        where lends target
    {
        let surface = try .decodePicture(source)
        let color   = surface.color()
        if .output.begin(ref color)
        {
            surface.copyDeep(ref .output.deep)
            try .output.show(target)
            return
        }

        surface.copyTo(target)
        target.matrix = .matrix(surface)
        target.color  = .output.color
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
        where ends me
        where ends source.window
        where ends target
        where lends target
        where target apart from me
        where source.window apart from me
        where me apart from source
        where lends me
    {
        let surface = try .decodePicture(source)
        let color   = surface.color()
        if .output.begin(ref color)
        {
            surface.copyDeep(ref .output.deep)
            try .output.showImage(target)
            return
        }

        #[Swag.Trusted("The surface is a picture of the decoder, 'converted' is another field and 'target' is the image of the caller")]
        {
            var view = surface.view(ref .converted)
            view.matrix = .matrix(surface)
            view.convertToRgb(target)
        }
    }

    mtd impl decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
        where ends me
        where ends source.window
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
        where source.window apart from me
        where me apart from source
    {
        let surface = try .decodePicture(source)
        let color   = surface.color()
        discard .output.begin(ref color)
        surface.copyDeep(target)
        target.matrix = .matrix(surface)
        .output.describe(target)
    }
}
