//! Format: H.265/HEVC access units inside an MPEG-2 transport stream.
//! Supported: Pictures of any number of slices, random access at IDR, BLA and CRA pictures, leading pictures, end-of-sequence units, field pictures, and pictures that are not output.
//! Not supported: Streams of more than one layer.
//! Role: This file tells the picture index where H.265 pictures start and how they relate.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors

#[Swag.NoCopy]
struct HevcParser
{
    probe:     Hevc.Decoder
    sets:      ParameterSets = {headerSize: 2}
    isStarted: bool     // A picture is in progress.
    endsPrior: bool     // The next picture starts another sequence.
    sequence:  u32

    timing:     u8             // `pic_struct` of the next picture, or zero.
    structure:  u8             // Of the picture in progress, as `structures` keeps it.
    structures: Array!{u8}     // `pic_struct` of every indexed picture, or `Hevc.WholePicture`.
}

impl HevcParser
{
    private mtd readParameterSet(unit: *const CodedUnit, kind, sample: u32) fail
    {
        let payload = unit.head[2 until unit.head.count]
        var rbsp: Array!{u8}
        unescapeRbsp(ref rbsp, payload)
        var reader: BitReader
        reader.init(rbsp.toSlice())

        var setKind      = ParameterSetKind.Picture
        var id, sequence = 0_u32
        switch kind
        {
        case Hevc.NalVps:
            setKind = .Video
            id      = reader.read(4)

        case Hevc.NalSps:
            setKind = .Sequence
            discard reader.read(4)
            let layers = reader.read(3)
            discard reader.bit()
            discard try Hevc.readProfileTierLevel(ref reader, layers)
            id = reader.ue()

        default:
            id       = reader.ue()
            sequence = reader.ue()
        }

        if reader.overran
        {
            fail InvalidFormatError{"H.265 parameter set is truncated"}
        }

        // A capture can start, or resume after a loss, between the two sets.
        if setKind == .Picture and not .sets.find(.Sequence, sequence)
        {
            return
        }

        if try .sets.define(setKind, id, sequence, unit, sample)
        {
            if kind != Hevc.NalVps
            {
                discard try .probe.readParameterSet(kind, payload)
            }
        }
    }

    private mtd readSlice(unit: *const CodedUnit, kind, temporal: u32, next: *PictureHeader)->UnitRole fail
    {
        // Two flags, two identifiers and the picture order fit in far fewer bytes.
        const MaxPictureFields = 64_u64

        let irap = Hevc.isIrapNal(kind)
        if kind > Hevc.NalRaslR and not irap
        {
            fail UnsupportedFormatError{"H.265 stream carries an unsupported coded picture type"}
        }

        unescapeRbsp(ref .probe.rbsp, unit.head[2 until Math.min(unit.head.count, MaxPictureFields)])
        var reader: BitReader
        reader.init(.probe.rbsp.toSlice())
        let isFirst = reader.bit() != 0
        if not isFirst and .isStarted
        {
            return .Part
        }

        if irap
        {
            discard reader.bit()
        }

        let setId = reader.ue()
        if not isFirst or reader.overran or setId >= 64 or not .probe.pps[setId].valid
        {
            .isStarted = false
            return .Unknown
        }

        let pps    = ref .probe.pps[setId]
        let sps    = unwrap .probe.sequenceOf(pps)
        let fields = try Hevc.readSlicePictureFields(ref reader, sps, pps, kind)
        if reader.overran
        {
            fail InvalidFormatError{"H.265 slice header is truncated"}
        }

        let starts = irap and (.endsPrior or Hevc.isIdrNal(kind) or Hevc.isBlaNal(kind))
        if irap and .endsPrior
        {
            .probe.firstPicture = true
        }

        .probe.updatePictureOrder(kind, temporal, fields.pocLsb, sps)
        .probe.firstPicture = false
        deref next = {
            order: .probe.pocValue,
            startsGroup: starts,
            isSync: irap,
            isClosed: Hevc.isIdrNal(kind),
            startsSequence: starts,
            changesSequence: .sets.changesSequence(pps.spsId),
            crossesSync: Hevc.isRaslNal(kind),
            isHidden: not fields.output,
            isWhole: true}

        .structure = sps.fieldSequence ? .timing : Hevc.WholePicture
        .timing    = 0
        .sequence  = pps.spsId
        .isStarted = true
        .endsPrior = false
        return .Picture
    }
}

impl IPictureParser for HevcParser
{
    mtd impl readUnit(unit: *const CodedUnit, sample: u32, _, next: *PictureHeader)->UnitRole fail
    {
        if unit.size < 2 or unit.head[0] & 0x80 or not (unit.head[1] & 7)
        {
            fail InvalidFormatError{"H.265 network abstraction layer unit has an invalid header"}
        }

        let kind  = cast(u32, unit.head[0]) >> 1
        let layer = ((cast(u32, unit.head[0]) & 1) << 5) | (unit.head[1] >> 3)

        // A decoder of the base layer ignores the units of every other one, clause 7.4.2.2.
        if layer
        {
            return .Part
        }

        if Hevc.isVideoCodingNal(kind)
        {
            return try .readSlice(unit, kind, cast(u32, unit.head[1] & 7) - 1, next)
        }

        switch kind
        {
        case Hevc.NalVps, Hevc.NalSps, Hevc.NalPps:
            .isStarted = false
            try .readParameterSet(unit, kind, sample)
            return .Prefix

        case Hevc.NalEos, Hevc.NalEob:
            .endsPrior = true
            return .Part

        // The delimiter, the message that precedes a picture, and the types reserved or left
        // unspecified for units that precede one, clause 7.4.2.4.4.
        case Hevc.NalPrefixSei:
            .isStarted = false
            unescapeRbsp(ref .probe.rbsp, unit.head[2 until unit.head.count])
            let timing = Hevc.readPictureStructure(.probe.rbsp.toSlice())
            if timing.isFound
            {
                .timing = timing.structure
            }

            return .Prefix

        case Hevc.NalAud, 41, 42, 43, 44, 48, 49, 50, 51, 52, 53, 54, 55:
            .isStarted = false
            return .Prefix

        default:
            return .Part
        }
    }

    mtd impl readCaptions(unit: *const CodedUnit, captions: *Subtitle.CaptionData)
    {
        if unit.head.count <= 2
        {
            return
        }

        let kind = (unit.head[0] >> 1) & 63
        if kind == Hevc.NalPrefixSei or kind == Hevc.NalSuffixSei
        {
            var rbsp: Array!{u8}
            unescapeRbsp(ref rbsp, unit.head[2 until unit.head.count])
            captions.addMessages(rbsp.toSlice())
        }
    }

    mtd impl acceptPicture()
    {
        .sets.accept(.sequence)
        .structures.add(.structure)
    }

    mtd impl restart()
    {
        .isStarted = false
        .endsPrior = true
        .timing    = 0
    }

    mtd const impl frameRate()->FrameRate
    {
        if not .sets.isInUse
        {
            return {}
        }

        let sps = ref .probe.sps[.sets.sequence]
        return sps.vuiTimingPresent ? (catch Hevc.nominalFrameRate(sps) orelse {}) : {}
    }

    mtd const impl orderStep()->s64 => 1

    mtd impl openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
    {
        // A picture parameter set needs its sequence before it, and a sequence its video set.
        var config: Array!{u8}
        let kinds:  [3] ParameterSetKind = [.Video, .Sequence, .Picture]
        for kind in kinds
        {
            for ref entry in .sets.opening where entry.kind == kind
            {
                let isUsed = kind == .Video or (kind == .Sequence ? entry.id : entry.sequence) == .sets.openingSequence
                if isUsed
                {
                    appendAnnexNal(ref config, entry.bytes.toSlice())
                }
            }
        }

        // The last pictures of a part of a stream can have been left out.
        .structures.resize(frames.count)
        try stream.openAnnexB(PictureKind.Hevc, config.toSlice(), #move frames, .sets.changes())
        stream.hevc.setStructures(.structures.toSlice())
    }
}
