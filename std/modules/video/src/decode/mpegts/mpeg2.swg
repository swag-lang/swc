//! Format: MPEG-1 and MPEG-2 video access units inside an MPEG-2 transport stream.
//! Supported: Frames, pairs of fields, open and closed groups, and random access at every intra picture.
//! Not supported: Streams without an intra picture.
//! Role: This file tells the picture index where MPEG-2 pictures start and how they relate.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

// Number of display positions before the temporal reference of a picture wraps.
private const TemporalReferences = 1024_s64

// The bytes that carry the fields this file reads, with those of the longest header.
private const HeaderBytes = 32_u64

#[Swag.NoCopy]
struct Mpeg2Parser
{
    sequence:    Mpeg2.Sequence
    setup:       Array!{u8}     // The first sequence header and its extensions, as stored.
    picture:     Mpeg2.PictureHeader
    isAccepted:  bool     // The index holds a picture, which `setup` describes.
    inSequence:  bool     // The units read now extend that sequence header.
    inPicture:   bool     // The last header read is that of a picture.
    needsField:  bool     // The picture in progress is a field without its pair.
    isSecond:    bool     // The last picture header is that of a second field.
    startsGroup: bool     // A group header precedes the next picture.
    isClosed:    bool     // It states that no picture of the group refers before it.
    isBroken:    bool     // It states that the group before it was cut away.
    order:       s64      // Display order of the last picture, counted past the wrap.
}

impl Mpeg2Parser
{
    // Reads the bits after the start code byte of a unit. A short header reads as zeros.
    private mtd const headerBits(unit: *const CodedUnit, storage: *[HeaderBytes + Mpeg2.PayloadPadding] u8)->Mpeg2.BitReader
    {
        let count = Math.min(unit.head.count, HeaderBytes)
        Slice.copy((deref storage)[until count], unit.head[until count])
        return Mpeg2.BitReader.create(deref storage, 1, HeaderBytes)
    }

    // Keeps a unit of the sequence header for the decoder, with the zeros the splitter took off.
    private mtd keepSetup(unit: *const CodedUnit)
    {
        .setup.add([0_u8, 0, 1])
        .setup.add(unit.head)
        .setup.add([0_u8, 0, 0, 0])
    }

    private mtd readPicture(reader: *Mpeg2.BitReader, next: *PictureHeader)->UnitRole fail
    {
        let previous = .picture.temporalReference
        try .picture.readHeader(reader)
        .isSecond   = .needsField and .picture.temporalReference == previous
        .inPicture  = true
        .needsField = false

        // The second field of a frame has a header of its own.
        if .isSecond
        {
            return .Part
        }

        // Within a group, the nearest position with these low bits is the one that is meant.
        let reference = cast(s64, .picture.temporalReference)
        if .startsGroup
        {
            .order = reference
        }
        else
        {
            let step = (reference - .order) & (TemporalReferences - 1)
            .order += step < TemporalReferences / 2 ? step : step - TemporalReferences
        }

        deref next = {
            order: .order,
            startsGroup: .startsGroup,
            isSync: .picture.kind == Mpeg2.PictureIntra,
            isClosed: .isClosed,
            startsSequence: .isBroken,
            crossesSync: .picture.kind == Mpeg2.PictureBidirectional}

        .startsGroup = false
        .isClosed    = false
        .isBroken    = false
        return .Picture
    }

    private mtd readExtension(unit: *const CodedUnit, reader: *Mpeg2.BitReader) fail
    {
        let kind = reader.read(4)
        if .inSequence
        {
            .keepSetup(unit)
            if kind == Mpeg2.ExtensionSequence
            {
                try .sequence.readExtension(reader)
            }
        }
        else if .inPicture and kind == Mpeg2.ExtensionPictureCoding
        {
            // Only the first picture of a pair waits for another one.
            try .picture.readExtension(reader)
            .needsField = not .isSecond and .picture.structure != Mpeg2.StructureFrame
        }
    }
}

impl IPictureParser for Mpeg2Parser
{
    mtd impl readUnit(unit: *const CodedUnit, _: u32, current, next: *PictureHeader)->UnitRole fail
        where ends .setup
        where .setup apart from unit
    {
        if not unit.head.count
        {
            return .Part
        }

        let code = unit.head[0]
        if code >= Mpeg2.CodeFirstSlice and code <= Mpeg2.CodeLastSlice
        {
            .inPicture      = false
            current.isWhole = current.isWhole or code == Mpeg2.CodeFirstSlice
            return .Part
        }

        var storage: [HeaderBytes + Mpeg2.PayloadPadding] u8
        var reader = .headerBits(unit, ref storage)
        switch code
        {
        case Mpeg2.CodeSequenceHeader:
            .inPicture  = false
            .needsField = false
            .inSequence = .setup.isEmpty()
            if .inSequence
            {
                try .sequence.readHeader(ref reader)
                .keepSetup(unit)
            }

            return .Prefix

        case Mpeg2.CodeGroup:

            // The time code before these flags only labels the group.
            reader.bitPos += 25
            .isClosed     = reader.flag()
            .isBroken     = reader.flag()
            .startsGroup  = true
            .inPicture    = false
            .needsField   = false
            .inSequence   = false
            return .Prefix

        case Mpeg2.CodePicture:
            .inSequence = false
            return .setup.isEmpty() ? .Unknown : try .readPicture(ref reader, next)

        case Mpeg2.CodeExtension:
            try .readExtension(unit, ref reader)
            return .Part

        default:
            return .Part
        }
    }

    mtd impl readCaptions(unit: *const CodedUnit, captions: *Subtitle.CaptionData)
        where captions.pairs apart from unit
        where ends captions.pairs
    {
        if unit.head.count > 1 and unit.head[0] == Mpeg2.CodeUserData
        {
            captions.addUserData(unit.head[1 until unit.head.count])
        }
    }

    mtd impl acceptPicture() { .isAccepted = true }

    mtd impl restart()
        where ends .setup
    {
        .inSequence  = false
        .inPicture   = false
        .needsField  = false
        .startsGroup = false
        .isClosed    = false
        .isBroken    = false

        // What was lost may have followed a sequence header that describes nothing kept.
        if not .isAccepted
        {
            .setup.clear()
        }
    }

    mtd const impl frameRate()->FrameRate => .sequence.frameRate()
    mtd const impl orderStep()->s64       => 1

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
    {
        try stream.open(PictureKind.Mpeg2, .setup.toSlice(), frames.toSlice(), [])
    }
}
