//! Format: H.265/HEVC Annex B elementary byte stream.
//! Supported: Progressive H.265 pictures, multiple slices, IDR, BLA and CRA seeks, leading pictures, EOS restarts, and PPS renewal at IDR or at CRA and BLA after EOS.
//! Not supported: Changes to VPS, SPS, or the PPS identifier, and PPS renewal at other pictures.
//! Role: This file indexes byte ranges and feeds the HEVC picture stream.
//
#global namespace Hevc
#global internal

using Core, Core.Errors, Pixel

// The fields through POC occupy at most 64 bits with the decoder's parameter limits.
private const MaxAnnexPictureHeader = 16_u64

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

// Simulates output only for the coded video sequence immediately before a restarting CRA.
private struct AnnexOutputWindow
{
    entries: [MaxDpbFrames] AnnexOutputEntry
    count:   u32
}

impl AnnexOutputWindow
{
    mtd append(sample: u64, poc: s32, sps: *const Sps, header: *const SliceHeader, idr, output: bool)
    {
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
    videoSet:      Array!{u8}
    sequence:      Array!{u8}
    pictureSet:    Array!{u8}
    renewedPps:    Array!{u8}
    ppsChanges:    Array!{AnnexBPictureSet}
    ppsPending:    bool
    usesWavefront: bool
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
    sequenceStart: u64
    craRestarts:   Array!{u32}
    hiddenSamples: Array!{u32}
}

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

        if .ppsPending
        {
            fail UnsupportedFormatError{"H.265 Annex B stream changes its parameter sets"}
        }

        if not .frames.count
        {
            fail InvalidFormatError{"H.265 Annex B stream has no coded picture"}
        }

        // EOS replay needs the original POC even for pictures excluded from
        // display. Replace those keys only after the last replay.
        for sample in .hiddenSamples
        {
            .frames[cast(u64, sample)].presentationTime = AnnexBNoDisplayPoc
        }
    }

    private mtd readUnit(source: *ByteSource, unit: AnnexBNal) fail
    {
        if unit.size < 3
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

        if first & 1 or second >> 3
        {
            fail UnsupportedFormatError{"H.265 Annex B stream uses more than one layer"}
        }

        let kind = cast(u32, (first >> 1))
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
        case NalVps:         try .readParameterSet(source, unit, kind, ref .videoSet)
        case NalSps:         try .readParameterSet(source, unit, kind, ref .sequence)
        case NalPps:         try .readParameterSet(source, unit, kind, .ppsChanges.count ? ref .renewedPps : ref .pictureSet)
        case NalEos, NalEob: .endMarker = kind
        case NalAud, NalFillerData, NalPrefixSei, NalSuffixSei: break
        default:             fail UnsupportedFormatError{"H.265 Annex B stream carries an unsupported NAL type"}
        }
    }

    private mtd readParameterSet(source: *ByteSource, unit: AnnexBNal, kind: u32, stored: *Array!{u8}) fail
    {
        if unit.size > Swag.U16.Max
        {
            fail UnsupportedFormatError{"H.265 Annex B parameter set exceeds the configuration size limit"}
        }

        try source.seek(unit.payload)
        let bytes = try source.peek(unit.size)
        let nal   = bytes[until unit.size]
        if stored.count
        {
            if stored.count == nal.count and Memory.compare(stored.storage() + 2, nal.buffer + 2, nal.count - 2) == 0
            {
                return
            }

            if kind != NalPps or not .pictures or .ppsPending
            {
                fail UnsupportedFormatError{"H.265 Annex B stream changes its parameter sets"}
            }

            .renewedPps.clear()
            .renewedPps.add(nal)
            .ppsChanges.add({unit.payload, cast(u32, .frames.count), cast(u16, unit.size)})
            .ppsPending = true
            return
        }

        try .probe.readParameterSet(kind, nal[2 until nal.count])
        stored.add(nal)
        if kind == NalPps
        {
            var reader: BitReader
            reader.init(.probe.rbsp.toSlice())
            .probe.renewablePpsId = reader.ue()
        }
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

        if not .videoSet.count or not .sequence.count or not .pictureSet.count
        {
            fail InvalidFormatError{"H.265 Annex B picture requires VPS, SPS and PPS before its slices"}
        }

        let renewPps = .ppsPending
        if renewPps
        {
            if not (idr or craRestart or blaRestart)
            {
                fail UnsupportedFormatError{"H.265 Annex B stream changes its parameter sets"}
            }

            var discardPrior = craRestart
            if blaRestart
            {
                // An IRAP slice carries no_output_of_prior_pics_flag immediately after
                // first_slice_segment_in_pic_flag, before any PPS-dependent fields.
                let header = try source.peek(1)
                discardPrior = (header[0] & 0x40) != 0
            }

            if discardPrior
            {
                // The PPS prefix closed the preceding picture. Replay its sequence with
                // the old syntax before installing the PPS for this access point.
                try .suppressPendingOutput(source)
                try source.seek(unit.payload + 2)
            }

            try .probe.readParameterSet(NalPps, .renewedPps.toSlice()[2 to])
            .usesWavefront = .usesWavefront or .probe.pps[.probe.renewablePpsId].entropyCodingSync
            .ppsPending    = false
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

        if .pictures and reset and noPrior and not (craRestart or blaRestart)
        {
            fail UnsupportedFormatError{"H.265 Annex B access point suppresses earlier pictures"}
        }

        let pps    = ref .probe.pps[ppsId]
        let sps    = unwrap .probe.sequenceOf(pps)
        let fields = try readSlicePictureFields(ref reader, sps, pps, kind)
        if reader.overran
        {
            fail InvalidFormatError{"H.265 Annex B slice header is truncated"}
        }

        if not .pictures
        {
            if sps.vpsId != cast(u32, (.videoSet[2] >> 4))
            {
                fail InvalidFormatError{"H.265 Annex B sequence names a video parameter set that was not received"}
            }

            if sps.fieldSequence
            {
                fail UnsupportedFormatError{"H.265 Annex B stream carries field pictures"}
            }

            .rate = try nominalFrameRate(sps)
        }

        if (craRestart or (blaRestart and noPrior)) and not renewPps
        {
            try .suppressPendingOutput(source)
        }

        if craRestart
        {
            .craRestarts.add(cast(u32, .frames.count))
            .probe.firstPicture = true
        }

        if reset and .pictures
        {
            .group         += 1
            .sequenceStart = .frames.count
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
    }

    private mtd suppressPendingOutput(source: *ByteSource) fail
    {
        var pending: AnnexOutputWindow
        for sample in .sequenceStart until .frames.count
        {
            try .rereadOutputPicture(source, sample, ref pending)
        }

        for entry in pending.entries[until pending.count]
        {
            .frames[entry.sample].presentationTime = AnnexBNoDisplayPoc
        }
    }

    // The usual index only reads through POC. Replay headers here because an EOS followed by
    // a CRA observes the pending outputs of the preceding sequence, not all its decoded pictures.
    private mtd rereadOutputPicture(source: *ByteSource, sample: u64, pending: *AnnexOutputWindow) fail
    {
        let entry = .frames[sample]
        let end   = entry.offset + entry.size
        var scanner: AnnexBScanner
        try scanner.open(source, entry.offset)
        var unit: AnnexBNal
        while try scanner.next(source, ref unit)
        {
            if unit.start >= end
            {
                break
            }

            if unit.size < 3 or unit.payload + unit.size > end
            {
                fail InvalidFormatError{"H.265 Annex B picture changes its indexed NAL bounds"}
            }

            try source.seek(unit.payload)
            let kind = cast(u32, (try source.readByte()) >> 1)
            if not isVideoCodingNal(kind)
            {
                continue
            }

            try source.skip(1)

            // Sixteen short-term and thirty-two long-term entries, including their longest
            // Exp-Golomb values and emulation prevention bytes, fit this prefix.
            const MaxAnnexRpsHeader = 1024_u64
            let count = Math.min(unit.size - 2, MaxAnnexRpsHeader)
            let bytes = try source.peek(count)
            unescapeRbsp(ref .probe.rbsp, bytes[until count])
            var reader: BitReader
            reader.init(.probe.rbsp.toSlice())
            if not reader.bit()
            {
                fail InvalidFormatError{"H.265 Annex B access unit needs a first slice"}
            }

            if isIrapNal(kind)
            {
                discard reader.bit()
            }

            let ppsId = reader.ue()
            if reader.overran or ppsId >= 64 or not .probe.pps[ppsId].valid
            {
                fail InvalidFormatError{"H.265 Annex B slice has a missing or invalid picture parameter set"}
            }

            let pps = ref .probe.pps[ppsId]
            let sps = unwrap .probe.sequenceOf(pps)
            if not sps.maxDecPicBuffering or sps.maxNumReorder >= sps.maxDecPicBuffering
            {
                fail InvalidFormatError{"H.265 sequence has invalid picture output limits"}
            }

            let fields = try readSlicePictureFields(ref reader, sps, pps, kind)
            let idr    = isIdrNal(kind)
            var header: SliceHeader
            if not idr
            {
                try header.readReferencePictureFields(ref reader, sps)
            }

            if reader.overran
            {
                fail InvalidFormatError{"H.265 Annex B reference picture header is truncated"}
            }

            let poc = cast(s32, (entry.presentationTime - .group * (1_s64 << 32)))
            pending.append(sample, poc, sps, ref header, idr, fields.output)
            return
        }

        fail InvalidFormatError{"H.265 Annex B access unit needs a coded picture"}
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
            if not .outputPicture
            {
                .hiddenSamples.add(cast(u32, .frames.count))
            }

            .frames.add({offset: .start, size: size, presentationTime: .order,
                         isSync: isIrapNal(.nalType), needsBeforeSync: rasl})
        }

        .pictures   += 1
        .start      = end
        .hasPicture = false
    }

    mtd const configuration()->Array!{u8}
    {
        var bytes: Array!{u8}
        appendAnnexNal(ref bytes, .videoSet.toSlice())
        appendAnnexNal(ref bytes, .sequence.toSlice())
        appendAnnexNal(ref bytes, .pictureSet.toSlice())
        return bytes
    }
}

private func nominalFrameRate(sps: *const Sps)->FrameRate fail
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

#[Swag.NoCopy]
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
        let config = index.configuration()
        .stream.annexPpsChanges = #move index.ppsChanges
        .stream.annexPpsId      = .stream.annexPpsChanges.count ? index.probe.renewablePpsId : Swag.U32.Max
        try .stream.open(config.toSlice(), #move index.frames, readsAnnexB: true, craRestarts: index.craRestarts.toSlice(), annexUsesWavefront: index.usesWavefront)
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
