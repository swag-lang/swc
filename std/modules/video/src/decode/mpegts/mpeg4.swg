//! Format: MPEG-4 Part 2 video object planes, ISO/IEC 14496-2, in a container that keeps them in decoding order.
//! Supported: Intra, predicted and bidirectional planes placed by the clock of the stream, random access at every intra plane, and setup headers kept by the container.
//! Not supported: Short video headers (H.263), and planes of several objects.
//! Role: This file tells the picture index where MPEG-4 Part 2 planes start and how they relate.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

// The most that is read of a unit. The longest header, a layer with its two matrices, takes less.
private const MaxHeaderBytes = 1024_u64

#[Swag.NoCopy]
struct Mpeg4Parser
{
    clock:      Mpeg4.Decoder     // Follows the headers. It decodes nothing.
    setup:      Array!{u8}        // The headers before the first plane, as stored.
    isAccepted: bool              // The index holds a picture, which `setup` describes.
    isStated:   bool              // The container gave `setup`.
    isClosed:   bool              // No plane of the group in front of its first one refers before it.
    isBroken:   bool              // The group before it was cut away.
}

impl Mpeg4Parser
{
    // Takes the setup headers that the container keeps beside the stream.
    mtd takeSetup(bytes: [..] const u8) fail
        where ends .setup
    {
        try .clock.configure(bytes)
        .setup.add(bytes)
        .isStated = true
    }

    // Reads the header that `unit` starts with, with the start code that the splitter took off.
    private mtd readHeader(unit: *const CodedUnit, header: *Mpeg4.PlaneHeader) fail
    {
        var bytes: Array!{u8}
        bytes.add([0_u8, 0, 1])
        bytes.add(unit.head[until Math.min(unit.head.count, MaxHeaderBytes)])
        discard try .clock.readStartCodes(bytes.toSlice(), header)
    }

    private mtd readPlane(unit: *const CodedUnit, next: *PictureHeader)->UnitRole fail
    {
        if not .clock.layer.configured
        {
            return .Unknown
        }

        var header: Mpeg4.PlaneHeader
        try .readHeader(unit, ref header)
        let previous = .clock.anchorTime
        let order    = .clock.readClock(ref header)
        let isAnchor = header.codingType != Mpeg4.VopBidirectional
        deref next = {
            order: order,
            startsGroup: isAnchor and order <= previous,
            isSync: header.codingType == Mpeg4.VopIntra and header.coded,
            isClosed: .isClosed,
            startsSequence: .isBroken,
            crossesSync: not isAnchor,
            isWhole: true}

        if isAnchor
        {
            .isClosed = false
            .isBroken = false
        }

        return .Picture
    }
}

impl IPictureParser for Mpeg4Parser
{
    mtd impl readUnit(unit: *const CodedUnit, _: u32, _, next: *PictureHeader)->UnitRole fail
        where ends .setup
        where .setup apart from unit
    {
        if not unit.head.count
        {
            return .Part
        }

        let code    = cast(u32, unit.head[0])
        let isSetup = code <= 0x2F or
                      code == Mpeg4.CodeVideoObjectSequence or
                      code == Mpeg4.CodeVisualObject or
                      code == Mpeg4.CodeUserData
        if isSetup
        {
            if not .isAccepted and not .isStated
            {
                .setup.add([0_u8, 0, 1])
                .setup.add(unit.head)
            }

            var header: Mpeg4.PlaneHeader
            try .readHeader(unit, ref header)
            return .Prefix
        }

        switch code
        {
        case Mpeg4.CodeGroupOfVop:
            const TimeCodeBits = 18_u64
            var header: Mpeg4.PlaneHeader
            try .readHeader(unit, ref header)
            var reader = Mpeg4.BitReader.create(unit.head[1 until unit.head.count])
            discard reader.read(TimeCodeBits)
            .isClosed = reader.bit() != 0
            .isBroken = reader.bit() != 0
            return .Prefix

        case Mpeg4.CodeVop:
            return try .readPlane(unit, next)

        default:
            return .Part
        }
    }

    mtd impl readCaptions(_: *const CodedUnit, _: *Subtitle.CaptionData) {}

    mtd impl acceptPicture() { .isAccepted = true }

    mtd impl restart()
        where ends .setup
    {
        .isClosed = false
        .isBroken = false

        // What was lost may have followed headers that describe nothing kept.
        if not .isAccepted and not .isStated
        {
            .setup.clear()
            .clock.layer = {}
        }
    }

    mtd const impl frameRate()->FrameRate => {}
    mtd const impl orderStep()->s64 => 1

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
        where waits
    {
        try stream.open(PictureKind.Mpeg4, .setup.toSlice(), frames.toSlice(), [])
        stream.mpeg4.decoder.takeResolution(ref .clock.layer)
    }
}
