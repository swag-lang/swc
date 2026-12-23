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
}

impl Stream
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, width, height: s32, undisplayed: [..] const SampleEntry) fail
    {
        .width  = width
        .height = height
        try .packets.open(frames, prefix, undisplayed)
    }

    private mtd decodePicture(source: *ByteSource)->YuvPlanarView fail
    {
        let range = try .packets.nextPackets()
        defer #fail .packets.forgetHistory()
        for index in range.first until range.wanted
        {
            let data = try .packets.readPacket(source, index)
            try .decoder.advanceFrame(data, .width, .height)
        }

        let data    = try .packets.readPacket(source, range.wanted)
        let picture = try .decoder.decodeFrame(data, .width, .height)
        .packets.advance()
        return picture
    }
}

internal impl IPictureDecoder for Stream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height}

    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let view = try .decodePicture(source)
        target.copyView(ref view)
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
    {
        let view = try .decodePicture(source)
        view.convertToRgb(target)
    }
}
