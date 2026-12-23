//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: Indexed tracks whose samples each hold one frame, with or without its `icpf` atom header.
//! Not supported: Tracks that change their picture size or chroma format.
//! Role: This file owns an indexed track: its geometry, seeking, and decoding on demand.
//
#global namespace ProRes
#global internal

using Core, Core.Errors, Pixel

// Drives an indexed ProRes track independently of its container. Every frame decodes alone.
#[Swag.NoCopy]
struct Stream
{
    decoder: Decoder
    packets: PacketTrack
    setup:   FrameHeader     // The header of the first frame, which every other one agrees with.
    planes:  PlanarFrame     // The planes a packed picture is converted from.
    colour:  Image           // The colour of a picture that also has alpha.
    width:   s32
    height:  s32
    output:  DisplayOutput
}

impl Stream
{
    // Installs the samples of a track. `config` begins as its first sample does: a container states
    // nothing about the pictures that their own headers do not.
    mtd open(config: [..] const u8, frames: [..] const SampleEntry, prefix: [..] const u8) fail
    {
        discard try .setup.read(frameContent(config))
        .width  = cast(s32, .setup.width)
        .height = cast(s32, .setup.height)
        .packets.isIntraOnly = true
        try .packets.open(frames, prefix, [])
    }

    private mtd decodePicture(source: *ByteSource, alpha: AlphaForm)->*const Frame fail
    {
        if .packets.next >= .packets.displayed.count
        {
            fail InvalidFormatError{"ProRes track has no picture at the requested position"}
        }

        let stored = try .packets.readPacket(source, .packets.displayed[.packets.next])
        try .decoder.decode(stored, .output.declared.matrix, alpha)
        let header = ref .decoder.header
        if header.width != .setup.width or
           header.height != .setup.height or
           header.is444 != .setup.is444
        {
            fail UnsupportedFormatError{"ProRes track changes its picture geometry"}
        }

        .packets.advance()
        return ref .decoder.frame
    }
}

internal impl IPictureDecoder for Stream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height}

    // Decodes the picture with the current display rank and hands over its planes, without alpha.
    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .decodePicture(source, .None)
        try .writePlanes(frame, target)
    }

    // Writes the colour of `frame` in eight bits.
    private mtd writePlanes(frame: *const Frame, target: *PlanarFrame) fail
    {
        let color = .decoder.header.color()
        if .output.begin(ref color)
        {
            frame.copyDeep(ref .output.deep)
            try .output.show(target)
            return
        }

        frame.writePlanar(target)
        target.color = .output.color
    }

    // Decodes the picture with the current display rank with every bit of its samples and of its alpha.
    mtd impl decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
    {
        let frame = try .decodePicture(source, .Coded)
        let color = .decoder.header.color()
        discard .output.begin(ref color)
        frame.copyDeep(target)
        .output.describe(target)
    }

    // Decodes the picture with the current display rank and converts it to packed colour, with the
    // alpha the frame codes.
    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
    {
        let frame = try .decodePicture(source, .Bytes)
        try .writePlanes(frame, ref .planes)
        frame.writeImage(target, ref .planes, ref .colour)
    }
}
