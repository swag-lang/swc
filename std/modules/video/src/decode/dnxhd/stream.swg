//! Format: Avid DNxHD and DNxHR (VC-3, SMPTE ST 2019-1) decoder component.
//! Supported: Indexed tracks whose samples each hold one frame, with its two fields when it is interlaced.
//! Not supported: Tracks that change their picture size or their compression identifier.
//! Role: This file owns an indexed track: its geometry, seeking, and decoding on demand.
//
#global namespace Dnxhd
#global internal

using Core, Core.Errors, Pixel

// Drives an indexed track independently of its container. Every frame decodes alone.
#[Swag.NoCopy]
struct Stream
{
    decoder: Decoder
    packets: PacketTrack
    setup:   FrameHeader     // The header of the first frame, which every other one agrees with.
    planes:  PlanarFrame     // The planes a packed picture is converted from.
    output:  DisplayOutput
}

impl Stream
{
    // Installs the samples of a track. `config` begins as its first sample does.
    mtd open(config: [..] const u8, frames: [..] const SampleEntry, prefix: [..] const u8) fail
        where ends .packets.displayed
        where ends .packets.samples
    {
        try .setup.read(config)
        .packets.isIntraOnly = true
        try .packets.open(frames, prefix, [])
    }

    mtd const codecName()->string => .setup.identity >= FirstHrIdentity ? "Avid DNxHR" : "Avid DNxHD"

    private mtd decodePicture(source: *ByteSource)->*const Frame fail
    {
        if .packets.next >= .packets.displayed.count
        {
            fail InvalidFormatError{"DNxHD track has no picture at the requested position"}
        }

        let stored = try .packets.readPacket(source, .packets.displayed[.packets.next])
        try .decoder.decode(stored, .output.declared.matrix)
        let header = ref .decoder.header
        if header.width != .setup.width or
           header.height != .setup.height or
           header.identity != .setup.identity
        {
            fail UnsupportedFormatError{"DNxHD track changes its picture format"}
        }

        .packets.advance()
        return ref .decoder.frame
    }
}

internal impl IPictureDecoder for Stream
{
    mtd const impl geometry()->PictureGeometry =>
    {cast(s32, .setup.width), cast(s32, .setup.height), .setup.aspectWidth, .setup.aspectHeight}

    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .decodePicture(source)
        let color = frame.color(ref .decoder.header)
        if .output.begin(ref color)
        {
            frame.copyDeep(ref .output.deep)
            try .output.show(target)
            return
        }

        frame.writePlanar(target)
        target.color = .output.color
    }

    mtd impl decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
    {
        let frame = try .decodePicture(source)
        let color = frame.color(ref .decoder.header)
        discard .output.begin(ref color)
        frame.copyDeep(target)
        .output.describe(target)
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
    {
        try .IPictureDecoder.decodeNextPlanes(source, ref .planes)
        .planes.view().convertToRgb(target)
    }
}
