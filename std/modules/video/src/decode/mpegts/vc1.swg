//! Format: VC-1 access units inside an MPEG-2 transport stream, SMPTE RP 227.
//! Supported: Pictures of the advanced profile, coded as frames or as fields, with random access at every entry point, and the closed captions of their user data.
//! Not supported: Streams without an entry point, and captions in the user data of a sequence or an entry point.
//! Role: This file tells the picture index where VC-1 pictures start and how they relate.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

#[Swag.NoCopy]
struct Vc1Parser
{
    sequence:   Vc1.Sequence
    setup:      Array!{u8}     // The first sequence header and entry point, as stored.
    isAccepted: bool           // The index holds a picture, which `setup` describes.
    hasEntry:   bool           // An entry point precedes the next picture.
    order:      s64            // Pictures described so far.
}

impl Vc1Parser
{
    // Reads the bits after the start code byte of a header, which `storage` receives without the
    // bytes that keep codes from appearing within it.
    private func headerBits(unit: *const CodedUnit, storage: *Array!{u8})->Mpeg2.BitReader
    {
        Vc1.removeEscapes(unit.head[1 until unit.head.count], storage)
        let size = storage.count
        // The new bytes are zeros.
        storage.resize(size + Mpeg2.PayloadPadding)
        return Mpeg2.BitReader.create(storage.toSlice(), 0, size)
    }

    // Keeps a header for the decoder, with the zeros the splitter took off.
    private mtd keepSetup(unit: *const CodedUnit)
    {
        .setup.add([0_u8, 0, 1])
        .setup.add(unit.head)
        .setup.add([0_u8, 0, 0, 0])
    }
}

impl IPictureParser for Vc1Parser
{
    mtd impl readUnit(unit: *const CodedUnit, _: u32, _, next: *PictureHeader)->UnitRole fail
        where ends .setup
        where .setup apart from unit
    {
        if not unit.head.count
        {
            return .Part
        }

        var storage: Array!{u8}
        let code = unit.head[0]
        switch code
        {
        case Vc1.CodeSequence:
            var bits = headerBits(unit, ref storage)
            try .sequence.readHeader(ref bits)
            if not .isAccepted
            {
                .setup.clear()
                .keepSetup(unit)
            }

            return .Prefix

        case Vc1.CodeEntryPoint:
            if not .sequence.width
            {
                return .Prefix
            }

            if not .isAccepted
            {
                .keepSetup(unit)
            }

            var bits = headerBits(unit, ref storage)
            try .sequence.readEntryPoint(ref bits)
            .hasEntry = true
            return .Prefix

        case Vc1.CodeSequenceUser, Vc1.CodeEntryPointUser:
            return .Prefix

        case Vc1.CodeFrame:
            if not .sequence.hasEntry
            {
                return .Unknown
            }

            let summary = try Vc1.summarize(ref .sequence, unit.head[1 until unit.head.count])
            let isSync  = summary.isSync and .hasEntry
            deref next = {
                order: summary.isReference ? .order : .order - 1,
                isSync: isSync,
                isClosed: .sequence.isClosed,
                startsSequence: isSync and .sequence.isBroken,
                crossesSync: not summary.isReference,
                isDelayed: summary.isReference,
                isWhole: true}
            .order    += 1
            .hasEntry = false
            return .Picture

        default:
            return .Part
        }
    }

    // The user data of a frame and of its second field hold captions as that of an MPEG-2 picture does.
    mtd impl readCaptions(unit: *const CodedUnit, captions: *Subtitle.CaptionData)
        where ends captions.pairs
    {
        let isUserData = unit.head.count > 1 and (unit.head[0] == Vc1.CodeFrameUser or unit.head[0] == Vc1.CodeFieldUser)
        if isUserData
        {
            var bytes: Array!{u8}
            Vc1.removeEscapes(unit.head[1 until unit.head.count], ref bytes)
            captions.addUserData(bytes.toSlice())
        }
    }

    mtd impl acceptPicture() { .isAccepted = true }

    mtd impl restart()
        where ends .setup
    {
        .hasEntry = false

        // What was lost may have followed headers that describe nothing kept.
        if not .isAccepted
        {
            .setup.clear()
            .sequence = {}
        }
    }

    mtd const impl frameRate()->FrameRate => .sequence.rate
    mtd const impl orderStep()->s64       => 1

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
    {
        try stream.open(PictureKind.Vc1, .setup.toSlice(), frames.toSlice(), [])
    }
}
