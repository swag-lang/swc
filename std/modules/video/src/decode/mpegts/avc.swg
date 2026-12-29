//! Format: H.264/AVC access units inside an MPEG-2 transport stream.
//! Supported: Frames and field pairs of any number of slices, with or without access unit delimiters, and random access at IDR pictures, at intra pictures with a recovery point and at gradual refreshes of frames.
//! Not supported: Frames with a single field, which are left out as damaged, and gradual refreshes of field pictures as random access points.
//! Role: This file tells the picture index where H.264 pictures start and how they relate.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

private const AvcNalSlice            = 1_u32
private const AvcNalPartitionedSlice = 2_u32     // Its residual follows in units of its own.
private const AvcNalIdr              = 5_u32
private const AvcNalSei              = 6_u32
private const AvcNalSequence         = 7_u32
private const AvcNalPicture          = 8_u32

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
    recovery:    H264.RecoveryPoint     // The one that precedes the next picture.
    sequence:    u32

    isRefreshing: bool     // The pictures in progress belong to a gradual refresh.
    refreshStart: u32      // Frame number of the picture that started it.
    refreshDelay: u32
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
            discard try .probe.readParameterSet(unit.head, readVuiTiming: true)
        }
    }

    // Looks for a recovery point, clause D.2.8.
    private mtd readSei(unit: *const CodedUnit)
    {
        var rbsp: Array!{u8}
        unescapeRbsp(ref rbsp, unit.head[1 until unit.head.count])
        let point = H264.RecoveryPoint.find(rbsp.toSlice())
        if point.isFound
        {
            .recovery = point
        }
    }

    // Follows the gradual refreshes up to the picture `slice` starts, and tells `picture` its part
    // in them. The pictures of a refresh predict from the parts already refreshed.
    private mtd followRefresh(slice: *const H264.SliceHeader, isReference, resetsOrder: bool, recovery: H264.RecoveryPoint, picture: *PictureHeader)
    {
        let sps = unwrap .probe.sps
        if .isRefreshing
        {
            let span     = 1_u32 << sps.log2MaxFrameNum
            let distance = (slice.frameNum - #wrap .refreshStart) & (span - 1)
            if slice.isIdr or resetsOrder or (isReference and distance >= .refreshDelay)
            {
                .isRefreshing       = false
                picture.endsRefresh = true
            }
        }

        // It takes a reference picture, whose refreshed blocks others predict from, and some time. The
        // message in front of any other picture belongs to one that was lost.
        let isGradual = recovery.isFound and
                        recovery.delay != 0 and
                        isReference and
                        not slice.isIdr and
                        sps.frameMbsOnly and
                        not sps.separateColourPlanes
        if isGradual and not .isRefreshing
        {
            picture.startsRefresh = true
            picture.isExact       = recovery.isExact
            .isRefreshing         = true
            .refreshStart         = slice.frameNum
            .refreshDelay         = recovery.delay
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
            // The second field may predict from the first one.
            let isInFirstField = .awaitsField or slice.header.structure == H264.StructureFrame
            current.isSync = current.isSync and (isIntra or not isInFirstField)
            return .Part
        }

        let isSecondField = .awaitsField and H264.completesFrame(.slice, slice.header, .fieldResets)
        let resetsOrder   = .probe.resetsOrder()
        .probe.isRefPicture = isReference
        var order = 0_s32
        if resetsOrder
        {
            .probe.resetOrderAfterMarking(slice.header.deltaPocBottom)
        }
        else
        {
            var header = slice.header
            order = .probe.computePoc(ref header)
        }

        .sequence    = .probe.ppsSet[setId].spsId
        .slice       = slice.header
        .isReference = isReference
        .isStarted   = true
        .awaitsField = slice.header.structure != H264.StructureFrame and not isSecondField
        .fieldResets = resetsOrder
        let recovery = .recovery
        .recovery = {}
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
            changesSequence: .sets.changesSequence(.sequence),
            isReference: isReference,
            isSync: isIdr or (recovery.isFound and not recovery.delay and isIntra),
            isClosed: isIdr,
            startsSequence: recovery.isFound and not recovery.delay and recovery.isBroken,
            crossesSync: true,
            isWhole: slice.header.firstMb == 0,
            needsField: .awaitsField}
        .followRefresh(ref slice.header, isReference, resetsOrder, recovery, next)
        return .Picture
    }
}

impl IPictureParser for AvcParser
{
    mtd impl readUnit(unit: *const CodedUnit, sample: u32, current, next: *PictureHeader)->UnitRole fail
        where ends .probe.ppsSet
        where ends .probe.spsSet
        where ends .sets
        where ends .probe.mmcoOps
        where ends .probe.rbsp
        where .probe.ppsSet apart from unit
        where .probe.spsSet apart from unit
        where .sets apart from unit
        where .probe.mmcoOps apart from unit
        where .probe.rbsp apart from unit
    {
        if not unit.size or unit.head[0] & 0x80
        {
            fail InvalidFormatError{"H.264 network abstraction layer unit has an invalid header"}
        }

        let kind = cast(u32, unit.head[0]) & 31
        switch kind
        {
        case AvcNalSlice, AvcNalPartitionedSlice, AvcNalIdr:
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

        default:
            return .Part
        }
    }

    mtd impl readCaptions(unit: *const CodedUnit, captions: *Subtitle.CaptionData)
        where ends captions.pairs
    {
        if unit.head.count > 1 and (unit.head[0] & 31) == AvcNalSei
        {
            var rbsp: Array!{u8}
            unescapeRbsp(ref rbsp, unit.head[1 until unit.head.count])
            captions.addMessages(rbsp.toSlice())
        }
    }

    mtd impl acceptPicture()
        where ends .sets.opening
    {
        .sets.accept(.sequence)
    }

    mtd impl restart()
    {
        .isStarted    = false
        .awaitsField  = false
        .recovery     = {}
        .isRefreshing = false
    }

    mtd const impl frameRate()->FrameRate => .sets.isInUse ? .probe.spsSet[.sets.sequence].frameRate : {}

    // Two units of order count are one frame, clause 8.2.1.
    mtd const impl orderStep()->s64 => 2

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
        where waits
    {
        var sequence, pictures: Array!{u8}
        var count = 0_u8
        for ref entry in .sets.opening where entry.kind == .Sequence and entry.id == .sets.openingSequence
        {
            sequence.add(entry.bytes.toSlice())
        }

        for ref entry in .sets.opening where entry.kind == .Picture and entry.sequence == .sets.openingSequence
        {
            appendSized(ref pictures, entry.bytes.toSlice())
            count += 1
            if count == Swag.U8.Max
            {
                break
            }
        }

        // An AVCDecoderConfigurationRecord with 4-byte lengths, ISO/IEC 14496-15 clause 5.3.3.
        var config: Array!{u8}
        config.add([1, sequence[1], sequence[2], sequence[3], 0xFF, 0xE1])
        appendSized(ref config, sequence.toSlice())
        config.add(count)
        config.add(pictures.toSlice())
        try stream.openAnnexB(PictureKind.Avc, config.toSlice(), #move frames, .sets.changes())
    }
}

private func appendSized(target: *Array!{u8}, bytes: [..] const u8)
{
    target.add(cast(u8, bytes.count >> 8))
    target.add(cast(u8, (bytes.count & 255)))
    target.add(bytes)
}
