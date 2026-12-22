//! Format: H.264/AVC access units inside an MPEG-2 transport stream.
//! Supported: Frames and field pairs of any number of slices, with or without access unit delimiters, and random access at IDR pictures and at intra pictures with a recovery point.
//! Not supported: Frames with a single field, and gradual decoder refresh as a random access point.
//! Role: This file tells the picture index where H.264 pictures start and how they relate.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors

private const AvcNalSlice    = 1_u32
private const AvcNalIdr      = 5_u32
private const AvcNalSei      = 6_u32
private const AvcNalSequence = 7_u32
private const AvcNalPicture  = 8_u32

private const RecoveryPointMessage = 6_u32

#[Swag.NoCopy]
struct AvcParser
{
    probe:       H264.Decoder
    sets:        ParameterSets = {headerSize: 1}
    slice:       H264.SliceHeader     // First slice of the picture in progress.
    isReference: bool
    isStarted:   bool     // `slice` describes a picture.
    awaitsField: bool     // That picture is the first field of a frame.
    fieldResets: bool     // That field restarts the picture order and the frame numbers.
    recovers:    bool     // A recovery point precedes the next picture.
    isBroken:    bool     // Pictures around that point come from different sequences.
    sequence:    u32
}

impl AvcParser
{
    private mtd readParameterSet(unit: *const CodedUnit, sample: u32) fail
    {
        // The identifiers come first in a picture parameter set, and after the profile in a
        // sequence parameter set.
        let isPicture = (unit.head[0] & 31) == AvcNalPicture
        var rbsp: Array!{u8}
        unescapeRbsp(ref rbsp, unit.head[1 until unit.head.count])
        var reader: BitReader
        reader.init(rbsp.toSlice())
        if not isPicture
        {
            reader.skip(24)
        }

        let id       = reader.ue()
        let sequence = isPicture ? reader.ue() : id
        if reader.overran
        {
            fail InvalidFormatError{"H.264 parameter set is truncated"}
        }

        // A capture can start, or resume after a loss, between the two sets.
        if isPicture and not .sets.find(.Sequence, sequence)
        {
            return
        }

        if try .sets.define(isPicture ? .Picture : .Sequence, id, sequence, unit, sample)
        {
            try .probe.readParameterSet(unit.head, readVuiTiming: true)
        }
    }

    // Looks for a recovery point the decoder reaches at once, clause D.2.8.
    private mtd readSei(unit: *const CodedUnit)
    {
        var rbsp: Array!{u8}
        unescapeRbsp(ref rbsp, unit.head[1 until unit.head.count])
        let bytes  = rbsp.toSlice()
        var offset = 0_u64
        while offset + 2 < bytes.count
        {
            let kind = readSeiNumber(bytes, ref offset)
            let size = readSeiNumber(bytes, ref offset)
            if size > bytes.count - offset
            {
                return
            }

            if kind == RecoveryPointMessage
            {
                var reader: BitReader
                reader.init(bytes[offset until offset + size])
                let delay = reader.ue()
                discard reader.bit()
                .isBroken = reader.bit() != 0
                .recovers = not reader.overran and not delay
                return
            }

            offset += size
        }
    }

    // Returns the role of a unit that precedes a coded picture. Each field is one, and the second
    // field stays in the access unit of the first.
    private mtd const prefixRole()->UnitRole => .awaitsField ? .Part : .Prefix

    private mtd readSlice(unit: *const CodedUnit, isIdr: bool, current, next: *PictureHeader)->UnitRole fail
    {
        let refIdc      = cast(u32, unit.head[0]) >> 5
        let isReference = refIdc != 0
        unescapeRbsp(ref .probe.rbsp, unit.head[1 until unit.head.count])

        var reader: BitReader
        reader.init(.probe.rbsp.toSlice())
        discard reader.ue()
        discard reader.ue()
        let setId = reader.ue()
        if setId >= .probe.ppsSet.count or not .probe.ppsSet[setId].valid
        {
            .isStarted   = false
            .awaitsField = false
            return .Unknown
        }

        .probe.markingParsed = false
        .probe.mmcoOps.clear()
        var slice: H264.Slice
        if not try slice.parseHeader(ref .probe, refIdc, isIdr)
        {
            // A redundant copy of a part of the picture in progress.
            return .Part
        }

        let isIntra = slice.header.type == H264.SliceTypeI
        if .isStarted and H264.samePicture(.slice, slice.header, .isReference, isReference)
        {
            current.isSync = current.isSync and isIntra
            return .Part
        }

        // The second field of a frame has the other parity and the same frame number, which
        // counts from zero again after a first field that resets the order.
        let isSecondField = .awaitsField and
                            slice.header.structure == H264.StructureFrame - .slice.structure and
                            slice.header.frameNum == (.fieldResets ? 0 : .slice.frameNum)

        var resetsOrder = false
        for operation in .probe.mmcoOps where operation.op == 5
        {
            resetsOrder = true
            break
        }

        .probe.isRefPicture = isReference
        var order = 0_s32
        if resetsOrder
        {
            .probe.resetOrderAfterMarking(slice.header.deltaPocBottom)
        }
        else
        {
            order = .probe.computePoc(ref slice.header)
        }

        .sequence    = .probe.ppsSet[setId].spsId
        .slice       = slice.header
        .isReference = isReference
        .isStarted   = true
        .awaitsField = slice.header.structure != H264.StructureFrame and not isSecondField
        .fieldResets = resetsOrder
        let recovers = .recovers
        let isBroken = .isBroken
        .recovers = false
        .isBroken = false
        if isSecondField
        {
            // A frame displays from the earlier of its two fields.
            current.order       = Math.min(current.order, cast(s64, order))
            current.startsGroup = current.startsGroup or resetsOrder
            current.needsField  = false
            return .Part
        }

        deref next = {
            order: order,
            startsGroup: isIdr or resetsOrder,
            isSync: isIdr or (recovers and isIntra),
            isClosed: isIdr,
            startsSequence: recovers and isBroken,
            crossesSync: true,
            isWhole: slice.header.firstMb == 0,
            needsField: .awaitsField}
        return .Picture
    }
}

// Reads a type or a size of a supplemental message, which a run of 255 extends.
func readSeiNumber(bytes: [..] const u8, offset: *u64)->u32
{
    var result = 0_u32
    while deref offset < bytes.count
    {
        let value = bytes[deref offset]
        deref offset += 1
        result       += value
        if value != 255
        {
            break
        }
    }

    return result
}

impl IPictureParser for AvcParser
{
    mtd impl readUnit(unit: *const CodedUnit, sample: u32, current, next: *PictureHeader)->UnitRole fail
    {
        if not unit.size or unit.head[0] & 0x80
        {
            fail InvalidFormatError{"H.264 network abstraction layer unit has an invalid header"}
        }

        let kind = cast(u32, unit.head[0]) & 31
        switch kind
        {
        case AvcNalSlice, AvcNalIdr:
            return try .readSlice(unit, kind == AvcNalIdr, current, next)

        case AvcNalSequence, AvcNalPicture:
            .isStarted = false
            try .readParameterSet(unit, sample)
            return .prefixRole()

        case AvcNalSei:
            .isStarted = false
            .readSei(unit)
            return .prefixRole()

        // The delimiter, and the types reserved for units that precede a picture.
        case 9, 14, 15, 16, 17, 18:
            .isStarted = false
            return .prefixRole()

        case 2, 3, 4:
            fail UnsupportedFormatError{"video decoder does not support H.264 data partitioning"}

        default:
            return .Part
        }
    }

    mtd impl acceptPicture(picture: *const PictureHeader) fail => try .sets.accept(.sequence, picture.isSync)

    mtd impl restart()
    {
        .isStarted   = false
        .awaitsField = false
        .recovers    = false
        .isBroken    = false
    }

    mtd const impl frameRate()->FrameRate => .sets.isInUse ? .probe.spsSet[.sets.sequence].frameRate : {}

    // Two units of order count are one frame, clause 8.2.1.
    mtd const impl orderStep()->s64 => 2

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
    {
        let sequence = unwrap .sets.find(.Sequence, .sets.sequence)
        var pictures: Array!{u8}
        var count    = 0_u8
        for ref entry in .sets.sets where entry.kind == .Picture and entry.sequence == .sets.sequence
        {
            appendSized(ref pictures, entry.openingBytes())
            count += 1
            if count == Swag.U8.Max
            {
                break
            }
        }

        // An AVCDecoderConfigurationRecord with 4-byte lengths, ISO/IEC 14496-15 clause 5.3.3.
        var config: Array!{u8}
        let bytes = sequence.bytes.toSlice()
        config.add([1, bytes[1], bytes[2], bytes[3], 0xFF, 0xE1])
        appendSized(ref config, bytes)
        config.add(count)
        config.add(pictures.toSlice())
        try stream.openAnnexB(PictureAvc, config.toSlice(), #move frames, .sets.changes.toSlice(), .sets.changedId)
    }
}

private func appendSized(target: *Array!{u8}, bytes: [..] const u8)
{
    target.add(cast(u8, bytes.count >> 8))
    target.add(cast(u8, (bytes.count & 255)))
    target.add(bytes)
}
