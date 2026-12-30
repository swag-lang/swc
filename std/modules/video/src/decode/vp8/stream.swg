#global #[Swag.StrictSafety]
#global internal
#global namespace Vp8

using Core, Core.Errors, Pixel

// Decodes the VP8 packets of a container track by display rank.
#[Swag.NoCopy]
struct Stream
{
    decoder: Pixel.Vp8.Decoder
    packets: PacketTrack
    width:   s32
    height:  s32

    // The size of the last key picture, which can differ from the size of the track.
    codedWidth:  s32
    codedHeight: s32
}

impl Stream
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, width, height: s32, undisplayed: [..] const SampleEntry) fail
        where ends .packets.displayed
        where ends .packets.samples
        where ends .packets
    {
        .width       = width
        .height      = height
        .codedWidth  = width
        .codedHeight = height
        try .packets.open(frames, prefix, undisplayed)
    }

    // Follows the size a key picture states. A stream recorded from a call changes it with the
    // bandwidth, and the container keeps the first one or the largest.
    private mtd followSize(data: [..] const u8)
    {
        if data.count < 10 or data[0] & 1
        {
            return
        }

        // The two bits above each dimension ask for scaling, which the decoder refuses.
        .codedWidth  = cast(s32, data[6]) | cast(s32, data[7] & 0x3F) << 8
        .codedHeight = cast(s32, data[8]) | cast(s32, data[9] & 0x3F) << 8
    }

    private mtd decodePicture(source: *ByteSource)->YuvPlanarView fail
    {
        let range = try .packets.nextPackets()
        defer #fail .packets.forgetHistory()
        for index in range.first until range.wanted
        {
            let data = try .packets.readPacket(source, index)
            .followSize(data)
            #[Swag.Trusted("The sample is in the source or in the payload of the track, and the decoder holds neither")]
            {
                try .decoder.advanceFrame(data, .codedWidth, .codedHeight)
            }
        }

        let data = try .packets.readPacket(source, range.wanted)
        .followSize(data)
        var picture: YuvPlanarView
        #[Swag.Trusted("The sample is in the source or in the payload of the track, and the decoder holds neither")]
        {
            picture = try .decoder.decodeFrame(data, .codedWidth, .codedHeight)
        }

        .packets.advance()
        return picture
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
    {
        let view = try .decodePicture(source)
        #[Swag.Trusted("The view shows the planes of the decoder, and 'target' is a frame of the caller that owns its own planes")]
        {
            target.copyView(ref view)
        }
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
        where ends me
        where ends source.window
        where ends target
        where lends target
        where target apart from me
        where source.window apart from me
        where me apart from source
    {
        let view = try .decodePicture(source)
        view.convertToRgb(target)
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
        try decodeWidened(me, source, target)
    }
}
