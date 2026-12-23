//! Format: H.265/HEVC Annex B elementary byte stream.
//! Supported: Progressive H.265 pictures, multiple slices, IDR, BLA and CRA seeks, leading pictures, EOS restarts, and pictures an access point suppresses.
//! Supported: Field pictures, whose two fields of one frame are shown together.
//! Supported: Several parameter sets and their redefinition, new picture dimensions included.
//! Supported: Streams cut out of a longer one, whose first pictures are left out, as are slices with a damaged header.
//! Not supported: Layers other than the base layer, which are skipped.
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

// The picture timing message, table D.1, and how much of a unit of messages is read.
private const PictureTimingMessage = 1_u32
private const MaxMessageBytes      = 1024_u64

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

// The latest display positions of the current sequence, which tell a picture that cannot belong to it.
private struct AnnexOrderWindow
{
    highest: [MaxDpbFrames + 1] s32     // The highest order counts so far, in rising order.
    count:   u32
}

impl AnnexOrderWindow
{
    // Returns how many pictures decoded before this one are shown after it.
    mtd const countAfter(poc: s32)->u32
    {
        var result = 0_u32
        while result < .count and .highest[.count - 1 - result] > poc
        {
            result += 1
        }

        return result
    }

    mtd const contains(poc: s32)->bool
    {
        let after = .countAfter(poc)
        return after < .count and .highest[.count - 1 - after] == poc
    }

    mtd add(poc: s32)
    {
        var at = .count - .countAfter(poc)
        if .count < .highest.count
        {
            for index in reversed(.count - at)
            {
                .highest[at + index + 1] = .highest[at + index]
            }

            .highest[at] = poc
            .count       += 1
            return
        }

        if not at
        {
            return
        }

        at -= 1
        for index in at
        {
            .highest[index] = .highest[index + 1]
        }

        .highest[at] = poc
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
    shown:         AnnexOrderWindow     // Pictures of the current group.
    hasTrailing:   bool     // A picture shown after the random access point has come.
    isLeading:     bool     // The current picture needs what comes before that point.
    nalType:       u32
    temporalId:    u32
    hasPicture:    bool
    outputPicture: bool
    timing:        u8     // First byte of the picture timing message of the next picture.
    hasTiming:     bool
    structure:     u8             // Of the current picture, as `structures` keeps it.
    captions:      Subtitle.CaptionData     // Closed captions of the pictures.
    structures:    Array!{u8}     // `pic_struct` of every indexed picture, or `WholePicture`.
    endMarker:     u32
    craRestarts:   Array!{u32}
    lostStarts:    Array!{u32}     // First pictures of the groups whose random access point is lost.
    gap:           AnnexBGap       // Damaged slices since the current picture.
    lostStart:     bool            // One of them starts a sequence.
    problem:       Swag.Error      // What is wrong with the first of all.
    hasDropped:    bool            // Pictures were left out before the first random access point.
}

// What `AnnexPictureSet.key` holds for the sequence and picture sets of each identifier.
private const SequenceSetKey = 1_u32
private const PictureSetKey  = 17_u32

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
            try .problem.raise()
            if .hasDropped
            {
                fail UnsupportedFormatError{"H.265 Annex B stream has no IDR, BLA or CRA picture to start from"}
            }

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
        let kind   = (cast(u32, first) >> 1) & 63
        if isVideoCodingNal(kind) and (first & 0x80 or not (second & 7))
        {
            try .readSliceOrGap(source, unit, kind, second)
            return
        }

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
            try .readSliceOrGap(source, unit, kind, second)
            return
        }

        switch kind
        {
        case NalVps:
            .videoSets |= 1_u32 << ((try source.readByte()) >> 4)

        case NalSps, NalPps:
            try .readParameterSet(source, unit, kind)

        case NalEos, NalEob:
            .endMarker = kind

        case NalPrefixSei, NalSuffixSei:
            let size = Math.min(unit.size, MaxMessageBytes)
            try source.seek(unit.payload)
            let bytes = try source.peek(size)
            unescapeRbsp(ref .probe.rbsp, bytes[2 until size])
            .captions.picture = cast(u32, .frames.count)
            .captions.addMessages(.probe.rbsp.toSlice())
            if kind == NalPrefixSei
            {
                .readPictureTiming(.probe.rbsp.toSlice())
            }

        // Clause 7.4.2.2: a decoder ignores the types it has no use for, reserved ones included.
        default:
            break
        }
    }

    // Keeps the byte of a picture timing message that tells which field a picture is, clause D.2.3.
    private mtd readPictureTiming(messages: [..] const u8)
    {
        var offset = 0_u64
        while offset + 2 < messages.count
        {
            var fields: [2] u32
            for ref field in fields
            {
                while offset < messages.count and messages[offset] == 0xFF
                {
                    deref field += 255
                    offset      += 1
                }

                if offset >= messages.count
                {
                    return
                }

                deref field += messages[offset]
                offset      += 1
            }

            if fields[0] == PictureTimingMessage and fields[1] and offset < messages.count
            {
                .timing    = messages[offset]
                .hasTiming = true
                return
            }

            offset += fields[1]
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

    // Reads a slice, and leaves it out when its header is damaged. `second` ends its unit header.
    private mtd readSliceOrGap(source: *ByteSource, unit: AnnexBNal, kind: u32, second: u8) fail
    {
        var problem: Swag.Error
        catch .readSlice(source, unit, kind, second) into problem
        if not (problem.value() is InvalidFormatError)
        {
            try problem.raise()
            return
        }

        if .problem.isEmpty()
        {
            .problem = problem
        }

        if isIdrNal(kind) or isBlaNal(kind) or .endMarker == NalEos
        {
            .lostStart = true
        }

        .endMarker = 0
        .gap.add(unit)
        if not .hasPicture
        {
            .passGap()
        }
    }

    // Goes on after the damaged slices, which belong to no picture of the index.
    private mtd passGap()
    {
        .start = .gap.end
        .gap   = {}
        if .lostStart
        {
            .lostStart = false
            .startLostGroup()
            .probe.prevPocLsb = 0
            .probe.prevPocMsb = 0
        }
    }

    // Shows what follows a lost random access point after everything before it.
    private mtd startLostGroup()
    {
        .group       += 1
        .irapPoc     = Swag.S32.Min
        .hasTrailing = true
        .pending     = {}
        .shown       = {}
        if .frames.count and (.lostStarts.isEmpty() or .lostStarts.back() != cast(u32, .frames.count))
        {
            .lostStarts.add(cast(u32, .frames.count))
        }
    }

    private mtd readSlice(source: *ByteSource, unit: AnnexBNal, kind: u32, second: u8) fail
    {
        try source.seek(unit.payload)
        if (try source.readByte()) & 0x80 or not (second & 7)
        {
            fail InvalidFormatError{"H.265 Annex B NAL header is invalid"}
        }

        try source.skip(1)
        let temporal   = cast(u32, second & 7) - 1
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

            if not .gap.isEmpty()
            {
                .gap.add(unit)
            }

            return
        }

        if .hasPicture
        {
            try .finishPicture(unit.start)
        }

        if not .pictures and not irap
        {
            .hasDropped = true
            .start      = unit.payload + unit.size
            return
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

        if not .pictures
        {
            if not (.videoSets & (1_u32 << sps.vpsId))
            {
                fail InvalidFormatError{"H.265 Annex B sequence names a video parameter set that was not received"}
            }

            .rate = try nominalFrameRate(sps)
            if sps.fieldSequence
            {
                let isEven = not (.rate.numeratorValue & 1)
                .rate = try FrameRate.create(isEven ? .rate.numeratorValue / 2 : .rate.numeratorValue, isEven ? .rate.denominatorValue : .rate.denominatorValue * 2)
            }

            .sequence   = AnnexPictureSet.definition(.sets.toSlice(), SequenceSetKey + pps.spsId)
            .pictureSet = AnnexPictureSet.definition(.sets.toSlice(), PictureSetKey + ppsId)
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
            .shown   = {}
        }

        if craRestart
        {
            .craRestarts.add(cast(u32, .frames.count))
            .probe.firstPicture = true
        }

        let previousLsb = .probe.prevPocLsb
        let previousMsb = .probe.prevPocMsb
        .probe.updatePictureOrder(kind, temporal, fields.pocLsb, sps)
        .probe.firstPicture = false
        if isLeadingNal(kind) and not .hasTrailing and .probe.pocValue >= .irapPoc
        {
            fail InvalidFormatError{"H.265 Annex B leading picture is not shown before its random access point"}
        }

        .followPictureOrder(kind, irap, sps)
        if .shown.contains(.probe.pocValue)
        {
            // Two pictures cannot share a place: the order count of one of them is damaged.
            .probe.prevPocLsb = previousLsb
            .probe.prevPocMsb = previousMsb
            fail InvalidFormatError{"H.265 Annex B pictures share the same order count"}
        }

        if fields.output and not (isRaslNal(kind) and .probe.raslSuppressed)
        {
            .shown.add(.probe.pocValue)
        }

        // A restart begins a new POC range, including the POCs of its RADL
        // pictures. An internal CRA keeps the same range as its preceding pictures.
        .order         = .group * (1_s64 << 32) + cast(s64, .probe.pocValue)
        .nalType       = kind
        .temporalId    = temporal
        .hasPicture    = true
        .outputPicture = fields.output
        .structure     = not sps.fieldSequence ? WholePicture : (.hasTiming ? .timing >> 4 : 0)
        .hasTiming     = false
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

    // Follows the order of the current picture around the last random access point.
    //
    // Pictures shown before that point come ahead of those shown after it. A picture that breaks this
    // rule belongs to a point the stream has lost, and so does one that comes later in decoding order
    // than the sequence allows.
    private mtd followPictureOrder(kind: u32, irap: bool, sps: *const Sps)
    {
        let poc = .probe.pocValue
        .isLeading = false
        if irap
        {
            .irapPoc     = poc
            .hasTrailing = false
            return
        }

        if isLeadingNal(kind) and poc < .irapPoc and not .hasTrailing
        {
            .isLeading = isRaslNal(kind)
            return
        }

        let isStated = sps.maxDecPicBuffering != 0 and sps.maxNumReorder < sps.maxDecPicBuffering
        let limit    = isStated ? sps.maxNumReorder : MaxDpbFrames
        if poc <= .irapPoc or isLeadingNal(kind) or .shown.countAfter(poc) > limit
        {
            .startLostGroup()
        }

        .hasTrailing = true
    }

    private mtd finishPicture(end: u64) fail
    {
        if .gap.isEmpty()
        {
            try .storePicture(end)
            return
        }

        try .storePicture(.gap.start)
        .passGap()
    }

    private mtd storePicture(end: u64) fail
    {
        let size = end - .start
        if size > MaxAnnexAccessUnit or .pictures == MaxAnnexFrames
        {
            fail UnsupportedFormatError{"H.265 Annex B index exceeds the decoder limits"}
        }

        if not (isRaslNal(.nalType) and .probe.raslSuppressed)
        {
            .frames.add({offset: .start, size: size, presentationTime: .outputPicture ? .order : AnnexBNoDisplayPoc,
                         isSync: isIrapNal(.nalType), needsBeforeSync: .isLeading})
            .structures.add(.structure)
        }

        // The captions of a picture that is left out go with it.
        .captions.keepPictures(.frames.count)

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
    stream:    HevcStream
    captions:  Array!{Subtitle.Track}
    skipsText: bool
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

        try .stream.open(config.toSlice(), #move index.frames, readsAnnexB: true, craRestarts: index.craRestarts.toSlice(), lostStarts: index.lostStarts.toSlice())
        .stream.pairFields(index.structures.toSlice())
        if not .skipsText
        {
            let interval = 1 / index.rate.framesPerSecond()
            .captions = index.captions.decode(.stream.displaySeconds(interval).toSlice(), .stream.shownCount() * interval)
        }

        let display = pictureDisplaySize(.stream.width, .stream.height, .stream.sampleAspectWidth, .stream.sampleAspectHeight)
        return {
            width: .stream.width,
            height: .stream.height,
            displayWidth: display.width,
            displayHeight: display.height,
            codecName: "H.265 / HEVC",
            frameRate: index.rate,
            frameCount: .stream.shownCount()}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .stream.shownCount()
        {
            fail BadParameterError{"H.265 Annex B frame index exceeds the frame count"}
        }

        .stream.IPictureTrack.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .stream.IPictureDecoder.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .stream.IPictureTrack.syncRankAt(index)
}

impl IPlanarDecoder for AnnexBReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .stream.IPictureDecoder.decodeNextPlanes(source, target)
}

impl ISubtitleDecoder for AnnexBReader
{
    mtd const impl subtitleTrackCount()->u32 => cast(u32, .captions.count)

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track => index < .captions.count ? ref .captions[index] : null
}

impl IPictureOnlyDecoder for AnnexBReader
{
    mtd impl skipOtherTracks() { .skipsText = true; }
}
