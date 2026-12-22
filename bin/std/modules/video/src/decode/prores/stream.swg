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
    decoder:        Decoder
    packets:        PacketTrack
    setup:          FrameHeader     // The header of the first frame, which every other one agrees with.
    planes:         PlanarFrame     // The planes a packed picture is converted from.
    colour:         Image           // The colour of a picture that also has alpha.
    declaredMatrix: u16
    width:          s32
    height:         s32
}

impl Stream
{
    // Installs the samples of a track. `config` begins as its first sample does: a container states
    // nothing about the pictures that their own headers do not.
    mtd open(config: [..] const u8, frames: [..] const SampleEntry, prefix: [..] const u8, declaredMatrix: u16) fail
    {
        discard try .setup.read(frameContent(config))
        .declaredMatrix = declaredMatrix
        .width          = cast(s32, .setup.width)
        .height         = cast(s32, .setup.height)
        try .packets.open(frames, prefix, [])
    }

    // Returns the first display rank at or after `rank` that decodes alone, whatever the container
    // marked.
    mtd const syncRankAt(rank: u64)->u64 => Math.min(rank, .packets.displayed.count)

    private mtd decodePicture(source: *ByteSource, wantsAlpha: bool)->*const Frame fail
    {
        if .packets.next >= .packets.displayed.count
        {
            fail InvalidFormatError{"ProRes track has no picture at the requested position"}
        }

        let stored = try .packets.readPacket(source, .packets.displayed[.packets.next])
        try .decoder.decode(stored, .declaredMatrix, wantsAlpha)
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

    // Decodes the picture with the current display rank and hands over its planes, without alpha.
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .decodePicture(source, wantsAlpha: false)
        frame.writePlanar(target)
    }

    // Decodes the picture with the current display rank and converts it to packed colour, with the
    // alpha the frame codes.
    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        let frame = try .decodePicture(source, wantsAlpha: true)
        frame.writeImage(target, ref .planes, ref .colour)
    }
}
