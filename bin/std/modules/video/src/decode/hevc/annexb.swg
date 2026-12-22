//! Format: H.265/HEVC Annex B elementary byte stream.
//! Supported: Progressive H.265 pictures, multiple slices, IDR, BLA and CRA seeks, leading pictures, EOS restarts, and pictures an access point suppresses.
//! Supported: Several parameter sets and their redefinition, new picture dimensions included.
//! Not supported: Layers other than the base layer, which are skipped, and field pictures.
//! Role: This file indexes byte ranges and feeds the HEVC picture stream.
//
#global namespace Hevc
#global internal

using Core, Core.Errors, Pixel

// Sixteen short-term and thirty-two long-term references, with their longest Exp-Golomb values
// and emulation prevention bytes, fit this prefix.
private const MaxAnnexPictureHeader = 1024_u64

// A decode-order entry can still be required even when it receives no display rank.
const AnnexBNoDisplayPoc = Swag.S64.Max

// A decoded picture whose display rank has not been committed by the output process.
private struct AnnexOutputEntry
{
    sample:     u64
    poc:        s32
    latency:    u32
    referenced: bool
}

impl AnnexOutputEntry
{
    mtd const namedBy(poc: s32, header: *const SliceHeader, sps: *const Sps)->bool
    {
        let short = header.activeRps(sps)
        for index in short.negativeCount where .poc == poc + short.negativeDelta[index]
        {
            return true
        }

        for index in short.positiveCount where .poc == poc + short.positiveDelta[index]
        {
            return true
        }

        let mask = (1_u32 << sps.log2MaxPocLsb) - 1
        for index in header.numLongTermSps + header.numLongTermPics
        {
            let lsb = header.ltPocLsb[index]
            if header.ltMsbPresent[index]
            {
                let base = cast(s64, poc) - cast(s64, (cast(u32, poc) & mask))
                let full = base - cast(s64, header.ltMsbCycle[index]) * (cast(s64, mask) + 1) + cast(s64, lsb)
                if .poc == full
                {
                    return true
                }
            }
            else if (cast(u32, .poc) & mask) == lsb
            {
                return true
            }
        }

        return false
    }
}

// Simulates output, to know which pictures an access point that suppresses earlier ones removes.
private struct AnnexOutputWindow
{
    entries: [MaxDpbFrames] AnnexOutputEntry
    count:   u32
    isValid: bool = true     // The sequence states output limits the simulation can follow.
}

impl AnnexOutputWindow
{
    mtd append(sample: u64, poc: s32, sps: *const Sps, header: *const SliceHeader, idr, output: bool)
    {
        .isValid = .isValid and sps.maxDecPicBuffering != 0 and sps.maxNumReorder < sps.maxDecPicBuffering
        if not .isValid
        {
            return
        }

        // The RPS already counts every reference buffer. Each pending output outside the set
        // occupies one more buffer, regardless of whether it was a reference before this picture.
        var occupied = 0_u32
        if not idr
        {
            occupied = header.activeRps(sps).totalCount() + header.numLongTermSps + header.numLongTermPics
        }

        for ref entry in .entries[until .count]
        {
            entry.referenced = not idr and entry.namedBy(poc, header, sps)
            if not entry.referenced
            {
                occupied += 1
            }
        }

        // Reserve storage before decoding. Afterwards, bump for output order and latency.
        while .count and occupied >= sps.maxDecPicBuffering
        {
            if not .bumpFirst()
            {
                occupied -= 1
            }
        }

        // A non-output picture still uses a decoding buffer, but it does not
        // enter the output queue or affect its picture latencies.
        if not output
        {
            return
        }

        for ref entry in .entries[until .count] where entry.poc > poc
        {
            entry.latency += 1
        }

        .entries[.count] = {sample, poc, 0, true}
        .count += 1

        let latencyLimit = sps.maxLatencyIncreasePlusOne ?
                           cast(u64, sps.maxNumReorder) + sps.maxLatencyIncreasePlusOne - 1 : Swag.U64.Max
        while .count and (.count > sps.maxNumReorder or .hasExpired(latencyLimit))
        {
            discard .bumpFirst()
        }
    }

    private mtd const hasExpired(latencyLimit: u64)->bool
    {
        for entry in .entries[until .count] where entry.latency >= latencyLimit
        {
            return true
        }

        return false
    }

    // Emits the lowest POC and reports whether its reference still occupies the buffer.
    private mtd bumpFirst()->bool
    {
        var first = 0_u32
        for index in 1_u32 until .count where .entries[index].poc < .entries[first].poc
        {
            first = index
        }

        let referenced = .entries[first].referenced
        .count -= 1
        for index in first until .count
        {
            .entries[index] = .entries[index + 1]
        }

        return referenced
    }
}

#[Swag.NoCopy]
private struct AnnexIndex
{
    frames:        Array!{SampleEntry}
    probe:         Decoder
    sets:          Array!{AnnexPictureSet}     // Every definition of a parameter set, in stream order.
    videoSets:     u32     // Bit of each video parameter set received.
    sequence:      AnnexPictureSet             // The sets the first picture uses.
    pictureSet:    AnnexPictureSet
    pending:       AnnexOutputWindow     // Pictures of the current sequence still waiting for output.
    rate:          FrameRate
    start:         u64
    group:         s64
    order:         s64
    pictures:      u64
    irapPoc:       s32
    irapType:      u32
    nalType:       u32
    temporalId:    u32
    hasPicture:    bool
    outputPicture: bool
    endMarker:     u32
    craRestarts:   Array!{u32}
}

// What `AnnexPictureSet.key` holds for the sequence and picture sets of each identifier.
private const SequenceSetKey = 1_u32
private const PictureSetKey  = 17_u32

// One past the largest of them.
const AnnexSetKeys = 81_u32

impl AnnexIndex
{
    mtd read(source: *ByteSource) fail
    {
        var scanner: AnnexBScanner
        try scanner.open(source)

        var unit: AnnexBNal
        while try scanner.next(source, ref unit)
        {
            try .readUnit(source, unit)
            if unit.payload + unit.size - .start > MaxAnnexAccessUnit
            {
                fail UnsupportedFormatError{"H.265 Annex B access unit exceeds the size limit"}
            }
        }

        if .hasPicture
        {
            try .finishPicture(source.size())
        }

        if not .frames.count
        {
            fail InvalidFormatError{"H.265 Annex B stream has no coded picture"}
        }
    }

    private mtd readUnit(source: *ByteSource, unit: AnnexBNal) fail
    {
        if unit.size < 2
        {
            fail InvalidFormatError{"H.265 Annex B NAL unit is truncated"}
        }

        if unit.size > MaxAnnexAccessUnit
        {
            fail UnsupportedFormatError{"H.265 Annex B NAL unit exceeds the size limit"}
        }

        try source.seek(unit.payload)
        let first  = try source.readByte()
        let second = try source.readByte()
        if first & 0x80 or not (second & 7)
        {
            fail InvalidFormatError{"H.265 Annex B NAL header is invalid"}
        }

        // A decoder of the base layer ignores the units of every other one, clause 7.4.2.2.
        if not isBaseLayerNal(first, second)
        {
            return
        }

        // Only the end markers are a header and nothing else.
        let kind = cast(u32, (first >> 1))
        if unit.size == 2 and kind != NalEos and kind != NalEob
        {
            fail InvalidFormatError{"H.265 Annex B NAL unit is truncated"}
        }

        if .hasPicture and (kind == NalVps or kind == NalSps or kind == NalPps or kind == NalAud or kind == NalPrefixSei)
        {
            try .finishPicture(unit.start)
        }

        if isVideoCodingNal(kind)
        {
            try .readSlice(source, unit, kind, cast(u32, (second & 7)) - 1)
            return
        }

        switch kind
        {
        case NalVps:         .videoSets |= 1_u32 << ((try source.readByte()) >> 4)
        case NalSps, NalPps: try .readParameterSet(source, unit, kind)
        case NalEos, NalEob: .endMarker = kind

        // Clause 7.4.2.2: a decoder ignores the types it has no use for, reserved ones included.
        default: break
        }
    }

    // Records a definition with the first picture that decodes after it.
    private mtd readParameterSet(source: *ByteSource, unit: AnnexBNal, kind: u32) fail
    {
        if unit.size > Swag.U16.Max
        {
            fail UnsupportedFormatError{"H.265 Annex B parameter set exceeds the configuration size limit"}
        }

        try source.seek(unit.payload)
        let bytes  = try source.peek(unit.size)
        let stored = try .probe.readParameterSet(kind, bytes[2 until unit.size])
        if stored.isNew
        {
            .sets.add({
                offset: unit.payload,
                sample: cast(u32, .frames.count),
                size: cast(u16, unit.size),
                key: cast(u16, (kind == NalSps ? SequenceSetKey : PictureSetKey) + stored.id)})
        }
    }

    // Returns the latest definition of one set.
    private mtd const definition(key: u32)->AnnexPictureSet
    {
        var index = .sets.count
        while index
        {
            index -= 1
            if .sets[index].key == key
            {
                break
            }
        }

        return .sets[index]
    }

    private mtd readSlice(source: *ByteSource, unit: AnnexBNal, kind, temporal: u32) fail
    {
        let idr        = isIdrNal(kind)
        let bla        = isBlaNal(kind)
        let afterEos   = .endMarker == NalEos
        let craRestart = afterEos and kind == NalCraNut
        let blaRestart = afterEos and bla
        let reset      = idr or bla or craRestart
        let irap       = reset or kind == NalCraNut
        if kind > NalRaslR and not irap
        {
            fail UnsupportedFormatError{"H.265 Annex B stream carries an unsupported coded picture type"}
        }

        if irap and temporal
        {
            fail InvalidFormatError{"H.265 Annex B random access point has a nonzero temporal ID"}
        }

        if not .videoSets or not .sets.count
        {
            fail InvalidFormatError{"H.265 Annex B picture requires VPS, SPS and PPS before its slices"}
        }

        let size  = Math.min(unit.size - 2, MaxAnnexPictureHeader)
        let bytes = try source.peek(size)
        unescapeRbsp(ref .probe.rbsp, bytes[until size])

        var reader: BitReader
        reader.init(.probe.rbsp.toSlice())
        let first   = reader.bit() != 0
        let noPrior = irap and reader.bit() != 0
        let ppsId   = reader.ue()
        if reader.overran or ppsId >= 64 or not .probe.pps[ppsId].valid
        {
            fail InvalidFormatError{"H.265 Annex B slice has a missing or invalid picture parameter set"}
        }

        if not first
        {
            if not .hasPicture or .endMarker or kind != .nalType or temporal != .temporalId
            {
                fail InvalidFormatError{"H.265 Annex B slice continues a different picture"}
            }

            return
        }

        if .hasPicture
        {
            try .finishPicture(unit.start)
        }

        if not .pictures and not irap
        {
            fail UnsupportedFormatError{"H.265 Annex B stream needs an initial IDR, BLA or CRA picture"}
        }

        if .endMarker and not (idr or craRestart or blaRestart)
        {
            fail UnsupportedFormatError{"H.265 Annex B restart needs IDR or an EOS marker before BLA or CRA"}
        }

        let pps    = ref .probe.pps[ppsId]
        let sps    = unwrap .probe.sequenceOf(pps)
        let fields = try readSlicePictureFields(ref reader, sps, pps, kind)
        var header: SliceHeader
        if not idr
        {
            try header.readReferencePictureFields(ref reader, sps)
        }

        if reader.overran
        {
            fail InvalidFormatError{"H.265 Annex B slice header is truncated"}
        }

        if sps.fieldSequence
        {
            fail UnsupportedFormatError{"H.265 Annex B stream carries field pictures"}
        }

        if not .pictures
        {
            if not (.videoSets & (1_u32 << sps.vpsId))
            {
                fail InvalidFormatError{"H.265 Annex B sequence names a video parameter set that was not received"}
            }

            .rate       = try nominalFrameRate(sps)
            .sequence   = .definition(SequenceSetKey + pps.spsId)
            .pictureSet = .definition(PictureSetKey + ppsId)
        }

        // Clause C.5.2.2: a picture still waiting for output when such an access point arrives is
        // never shown.
        if reset and .pictures
        {
            if craRestart or noPrior
            {
                try .suppressPendingOutput()
            }

            .group   += 1
            .pending = {}
        }

        if craRestart
        {
            .craRestarts.add(cast(u32, .frames.count))
            .probe.firstPicture = true
        }

        .probe.updatePictureOrder(kind, temporal, fields.pocLsb, sps)
        .probe.firstPicture = false
        try .validatePictureOrder(kind, irap)

        // A restart begins a new POC range, including the POCs of its RADL
        // pictures. An internal CRA keeps the same range as its preceding pictures.
        .order         = .group * (1_s64 << 32) + cast(s64, .probe.pocValue)
        .nalType       = kind
        .temporalId    = temporal
        .hasPicture    = true
        .outputPicture = fields.output
        .endMarker     = 0

        // A leading picture that lost its references is neither indexed nor kept.
        if not (isRaslNal(kind) and .probe.raslSuppressed)
        {
            .pending.append(.frames.count, .probe.pocValue, sps, ref header, idr, fields.output)
        }
    }

    private mtd suppressPendingOutput() fail
    {
        if not .pending.isValid
        {
            fail InvalidFormatError{"H.265 sequence has invalid picture output limits"}
        }

        for entry in .pending.entries[until .pending.count]
        {
            .frames[entry.sample].presentationTime = AnnexBNoDisplayPoc
        }
    }

    private mtd validatePictureOrder(kind: u32, irap: bool) fail
    {
        let poc = .probe.pocValue
        if irap
        {
            .irapType = kind
            .irapPoc  = poc
        }
        else if isLeadingNal(kind)
        {
            let allowsRasl = .irapType == NalCraNut or .irapType == NalBlaWLp
            let allowsRadl = .irapType != NalIdrNLp and .irapType != NalBlaNLp
            let permitted  = isRaslNal(kind) ? allowsRasl : allowsRadl
            if not permitted or poc >= .irapPoc
            {
                fail InvalidFormatError{"H.265 Annex B leading picture is outside its random access group"}
            }
        }
        else
        {
            if poc <= .irapPoc
            {
                fail InvalidFormatError{"H.265 Annex B trailing picture precedes its random access point"}
            }
        }
    }

    private mtd finishPicture(end: u64) fail
    {
        let size = end - .start
        if size > MaxAnnexAccessUnit or .pictures == MaxAnnexFrames
        {
            fail UnsupportedFormatError{"H.265 Annex B index exceeds the decoder limits"}
        }

        let rasl = isRaslNal(.nalType)
        if not (rasl and .probe.raslSuppressed)
        {
            .frames.add({offset: .start, size: size, presentationTime: .outputPicture ? .order : AnnexBNoDisplayPoc,
                         isSync: isIrapNal(.nalType), needsBeforeSync: rasl})
        }

        .pictures   += 1
        .start      = end
        .hasPicture = false
    }

    // Returns the sets of the first picture, which is all that most streams have.
    mtd const configuration(source: *ByteSource)->Array!{u8} fail
    {
        var bytes: Array!{u8}
        for set in [.sequence, .pictureSet]
        {
            try source.seek(set.offset)
            appendAnnexNal(ref bytes, (try source.peek(set.size))[until set.size])
        }

        return bytes
    }
}

// Returns the picture rate the sequence declares, or 25 frames per second when it declares none.
func nominalFrameRate(sps: *const Sps)->FrameRate fail
{
    if not sps.vuiTimingPresent
    {
        return try FrameRate.create(25, 1)
    }

    let scale = cast(u64, sps.vuiTimeScale)
    let ticks = sps.vuiTicksPerPicture
    if not scale or not ticks
    {
        fail InvalidFormatError{"H.265 Annex B sequence set has invalid VUI timing"}
    }

    let divisor = cast(u64, try Math.gcd(cast(s64, scale), cast(s64, (ticks % scale))))
    if ticks / divisor > Swag.U32.Max
    {
        fail UnsupportedFormatError{"H.265 VUI rate exceeds the frame-rate range"}
    }

    return try FrameRate.create(cast(u32, (scale / divisor)), cast(u32, (ticks / divisor)))
}

#[Swag.NoCopy, Swag.ReflectPublic]
struct AnnexBReader
{
    stream: HevcStream
}

impl IDecoder for AnnexBReader
{
    mtd impl format()->StreamFormat => {"H.265 Annex B elementary stream", ".hevc;.h265"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var index: AnnexIndex
        try index.read(source)
        let config = try index.configuration(source)
        if index.sets.count > 2
        {
            .stream.annexSets = #move index.sets
        }

        try .stream.open(config.toSlice(), #move index.frames, readsAnnexB: true, craRestarts: index.craRestarts.toSlice())
        let display = pictureDisplaySize(.stream.width, .stream.height, .stream.sampleAspectWidth, .stream.sampleAspectHeight)
        return {
            width: .stream.width,
            height: .stream.height,
            displayWidth: display.width,
            displayHeight: display.height,
            codecName: "H.265 / HEVC",
            frameRate: index.rate,
            frameCount: .stream.sampleAtRank.count}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .stream.sampleAtRank.count
        {
            fail BadParameterError{"H.265 Annex B frame index exceeds the frame count"}
        }

        .stream.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .stream.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .stream.syncRankAt(index)
}

impl IPlanarDecoder for AnnexBReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .stream.decodeNextPlanes(source, target)
}
