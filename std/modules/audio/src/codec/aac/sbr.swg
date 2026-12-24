//! Format: MPEG-4 spectral band replication (HE-AAC).
//! Supported: Extension payloads of AAC frames of 1024 and 960 samples for single channels and coupled or independent pairs, with 64-band and 32-band synthesis, and the parametric stereo they carry.
//! Not supported: The low-power decoder and the payload checksum, which is skipped.
//! Role: This file owns the payload syntax, the high-frequency generator, and the envelope adjuster of ISO/IEC 14496-3 clause 4.6.18.
//
#global namespace Aac
#global internal

using Core, Core.Errors, Core.Math

const SbrFrameSamples = 2048

private const MaxEnvelopes  = 5
private const MaxBandCount  = 48     // Bands of the widest replicated range, in QMF bands or in scalefactors.
private const MaxNoiseBands = 5
private const MaxPatches    = 6     // One more than the standard allows, which existing encoders use.
private const MaxLimiters   = MaxBandCount + MaxPatches
private const SlotSamples   = 64     // Samples of the coded channel in one envelope time slot, which has two QMF columns.
private const AdjustDelay   = 2      // Columns the adjuster keeps behind the generator.
private const LeadColumns   = QmfHistory - AdjustDelay
private const SmoothSlots   = 4
private const RowWidth      = 64

// Bands above the limits of the scalefactor values a frame can state.
private const MaxFineLevel   = 127
private const MaxCoarseLevel = 63
private const MaxNoiseLevel  = 30

// What an extension payload states about the replicated range until the next header.
struct SbrHeader
{
    coarseLevels:   bool
    startFrequency: u32
    stopFrequency:  u32
    crossoverBand:  u32
    scale:          u32
    isAltered:      bool
    noiseBands:     u32
    limiterBands:   u32
    limiterGains:   u32
    interpolates:   bool
    skipsSmoothing: bool
}

private impl SbrHeader
{
    // Reads the header, table 4.63.
    func read(reader: *BitReader)->SbrHeader
    {
        with var result: #returntype
        {
            .coarseLevels   = reader.get1() != 0
            .startFrequency = reader.get(4)
            .stopFrequency  = reader.get(4)
            .crossoverBand  = reader.get(3)
            discard reader.get(2)

            let hasScale   = reader.get1() != 0
            let hasLimiter = reader.get1() != 0
            .scale      = hasScale ? reader.get(2) : 2
            .isAltered  = hasScale ? reader.get1() != 0 : true
            .noiseBands = hasScale ? reader.get(2) : 2

            .limiterBands   = hasLimiter ? reader.get(2) : 2
            .limiterGains   = hasLimiter ? reader.get(2) : 2
            .interpolates   = hasLimiter ? reader.get1() != 0 : true
            .skipsSmoothing = hasLimiter ? reader.get1() != 0 : true
        }

        return result
    }

    // Returns whether the two headers divide the frequencies the same way.
    mtd const hasSameBands(other: SbrHeader)->bool
    {
        return .startFrequency == other.startFrequency and
               .stopFrequency == other.stopFrequency and
               .crossoverBand == other.crossoverBand and
               .scale == other.scale and
               .isAltered == other.isAltered and
               .noiseBands == other.noiseBands
    }
}

// Borders of consecutive frequency bands, in QMF bands.
private struct BandTable!{Limit: u64}
{
    borders: [Limit + 1] s32
    count:   s32
}

private impl BandTable
{
    // Returns whether the table holds one more band, up to `border`.
    mtd add(border: s32)->bool
    {
        if .count >= cast(s32, Limit)
        {
            return false
        }

        .count += 1
        .borders[.count] = border
        return true
    }

    mtd const last()->s32 => .borders[.count]

    mtd const contains(border: s32)->bool
    {
        for index in .count + 1 where .borders[index] == border
        {
            return true
        }

        return false
    }
}

// How a header divides the replicated range, clause 4.6.18.3.2.
private struct SbrBands
{
    first:        s32                          // First replicated band.
    count:        s32                          // Number of replicated bands.
    high:         BandTable!{MaxBandCount}     // Scalefactor bands of the high resolution.
    low:          BandTable!{MaxBandCount}     // Scalefactor bands of the low resolution.
    noise:        BandTable!{MaxNoiseBands}
    limiter:      BandTable!{MaxLimiters}
    patches:      BandTable!{MaxPatches}     // Where each copied range goes.
    patchSources: [MaxPatches] s32           // First band each range is copied from.
}

private func nearest(value: f64)->s32 => cast(s32, Math.floor(value + 0.5))

// Divides a range into bands whose borders grow by the same ratio, and puts the narrowest first.
private func divideEvenly(first, last: s32, widths: [..] s32)
{
    let ratio    = cast(f64, last) / cast(f64, first)
    var previous = first
    for ref width, index in widths
    {
        let border = nearest(first * Math.pow(ratio, cast(f64, index + 1) / cast(f64, widths.count)))
        deref width = border - previous
        previous    = border
    }

    Slice.sort(widths)
}

private impl SbrBands
{
    func create(header: SbrHeader, sampleRate: u32)->SbrBands fail
    {
        func findStop(header: SbrHeader, start, lowest: s32)->s32
        {
            if header.stopFrequency >= 14
            {
                return Math.min(64, (cast(s32, header.stopFrequency) - 12) * start)
            }

            var widths: [13] s32
            divideEvenly(lowest, 64, widths)
            var result = lowest
            for index in header.stopFrequency
            {
                result += widths[index]
            }

            return Math.min(64, result)
        }

        // First bands relative to the lowest one the sample rate allows, clause 4.6.18.3.2.1.
        const StartOffsets: [6, 16] s8 = [
            [-8, -7, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7],
            [-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13],
            [-5, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16],
            [-6, -4, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16],
            [-4, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16, 20],
            [-2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16, 20, 24]]

        var row: u64
        switch sampleRate
        {
        case 16_000:                 row = 0
        case 22_050:                 row = 1
        case 24_000:                 row = 2
        case 32_000:                 row = 3
        case 44_100, 48_000, 64_000: row = 4
        case 88_200, 96_000:         row = 5
        default:                     fail UnsupportedFormatError{"AAC band replication does not support this sample rate"}
        }

        let lowest = sampleRate < 32_000 ? 3000.0 : sampleRate < 64_000 ? 4000.0 : 5000.0
        let start  = nearest(lowest * 128.0 / sampleRate) + StartOffsets[row, header.startFrequency]
        let stop   = findStop(header, start, nearest(lowest * 256.0 / sampleRate))
        if start <= 0 or stop <= start or stop - start > MaxBandCount
        {
            fail InvalidFormatError{"AAC band replication range is invalid"}
        }

        var master: BandTable!{MaxBandCount}
        master.borders[0] = start
        let isBuilt = header.scale ? buildWarped(ref master, header, start, stop) : buildLinear(ref master, header, stop)
        if not isBuilt or header.crossoverBand >= cast(u32, master.count)
        {
            fail InvalidFormatError{"AAC band replication range is invalid"}
        }

        var result: #returntype
        try result.divide(ref master, header)
        try result.patch(ref master, sampleRate)
        result.limit(header.limiterBands)
        return result
    }

    // Bands of one or two QMF bands, clause 4.6.18.3.2.1.
    func buildLinear(master: *BandTable!{MaxBandCount}, header: SbrHeader, stop: s32)->bool
    {
        let span    = stop - master.borders[0]
        let isWide  = header.isAltered
        let count   = isWide ? 2 * ((span + 2) / 4) : 2 * (span / 2)
        var missing = span - (isWide ? 2 * count : count)
        for index in count
        {
            // A band is narrowed from the start, or widened from the end, to land on the stop.
            var width = isWide ? 2 : 1
            if missing < 0 and index < -missing
            {
                width -= 1
            }
            else if missing > 0 and index >= count - missing
            {
                width += 1
            }

            if width <= 0 or not master.add(master.last() + width)
            {
                return false
            }
        }

        return count > 0
    }

    // Bands that grow with the frequency, in one or two regions.
    func buildWarped(master: *BandTable!{MaxBandCount}, header: SbrHeader, start, stop: s32)->bool
    {
        func bandCount(first, last: s32, octaveBands: f64)->s32
            => 2 * nearest(octaveBands * Math.log2(cast(f64, last) / first) / 2.0)

        func addAll(master: *BandTable!{MaxBandCount}, widths: [..] const s32)->bool
        {
            for width in widths
            {
                if width <= 0 or not master.add(master.last() + width)
                {
                    return false
                }
            }

            return true
        }

        let hasRegions  = cast(f64, stop) / start > 2.2449
        let middle      = hasRegions ? 2 * start : stop
        let octaveBands = 14.0 - 2.0 * header.scale
        var widths: [2 * MaxBandCount] s32

        let count = bandCount(start, middle, octaveBands)
        if count <= 0 or count > MaxBandCount
        {
            return false
        }

        let lower = widths[until count]
        divideEvenly(start, middle, lower)
        if not addAll(master, lower)
        {
            return false
        }

        if not hasRegions
        {
            return true
        }

        let widest     = lower[lower.count - 1]
        let upperCount = bandCount(middle, stop, header.isAltered ? octaveBands / 1.3 : octaveBands)
        if upperCount <= 0 or upperCount > MaxBandCount
        {
            return false
        }

        // The upper region never starts with narrower bands than the lower one ends with.
        let upper = widths[until upperCount]
        divideEvenly(middle, stop, upper)
        if upper[0] < widest
        {
            let change = Math.min(widest - upper[0], (upper[upper.count - 1] - upper[0]) / 2)
            upper[0] += change
            upper[upper.count - 1] -= change
            Slice.sort(upper)
        }

        return addAll(master, upper)
    }

    // Derives the scalefactor and noise bands, clause 4.6.18.3.2.2.
    mtd divide(master: *const BandTable!{MaxBandCount}, header: SbrHeader) fail
    {
        let crossover = cast(s32, header.crossoverBand)
        .high.count = master.count - crossover
        for index in .high.count + 1
        {
            .high.borders[index] = master.borders[crossover + index]
        }

        .first = .high.borders[0]
        .count = .high.last() - .first
        if .first > 32
        {
            fail InvalidFormatError{"AAC band replication starts above the coded bands"}
        }

        // Two high-resolution bands make one of the low resolution, but for an odd first one.
        let isOdd = .high.count & 1
        .low.count      = (.high.count + 1) / 2
        .low.borders[0] = .first
        for index in 1 until .low.count + 1
        {
            .low.borders[index] = .high.borders[2 * index - isOdd]
        }

        let octaves = Math.log2(cast(f64, .high.last()) / .first)
        let count   = Math.max(1, nearest(header.noiseBands * octaves))
        if count > MaxNoiseBands
        {
            fail InvalidFormatError{"AAC band replication has too many noise bands"}
        }

        .noise.count      = count
        .noise.borders[0] = .first
        var at = 0_s32
        for index in 1 until count + 1
        {
            at += (.low.count - at) / (count + 1 - index)
            .noise.borders[index] = .low.borders[at]
        }
    }

    // Chooses the coded ranges that are copied up, clause 4.6.18.6.3.
    mtd patch(master: *const BandTable!{MaxBandCount}, sampleRate: u32) fail
    {
        let start = master.borders[0]
        let end   = .first + .count
        let goal  = nearest(2_048_000.0 / sampleRate)
        var last  = master.count
        if goal < end
        {
            last = 0
            while last < master.count and master.borders[last] < goal
            {
                last += 1
            }
        }

        .patches.borders[0] = .first
        var sourceEnd = start
        var border    = .first
        for 64
        {
            // Take the highest border that the bands below the source end can reach.
            var index = last
            var odd   = 0_s32
            while true
            {
                border = master.borders[index]
                odd    = (border - 2 + start) & 1
                if border <= start - 1 + sourceEnd - odd
                {
                    break
                }

                if not index
                {
                    fail InvalidFormatError{"AAC band replication has no source bands"}
                }

                index -= 1
            }

            let width  = Math.max(border - .patches.last(), 0)
            let source = start - odd - width
            if width
            {
                let at = .patches.count
                if source < 0 or not .patches.add(border)
                {
                    fail InvalidFormatError{"AAC band replication has no source bands"}
                }

                .patchSources[at] = source
                sourceEnd         = border
            }
            else
            {
                sourceEnd = .first
            }

            if master.borders[last] - border < 3
            {
                last = master.count
            }

            if border == end
            {
                break
            }
        }

        if border != end
        {
            fail InvalidFormatError{"AAC band replication has no source bands"}
        }

        // A narrow last range is left silent.
        let count = .patches.count
        if count > 1 and .patches.borders[count] - .patches.borders[count - 1] < 3
        {
            .patches.count -= 1
        }
    }

    // Derives the bands that share one gain limit, clause 4.6.18.3.2.3.
    mtd limit(limiterBands: u32)
    {
        func removeBorder(borders: *[MaxLimiters + 1] s32, count: *s32, index: s32)
        {
            for at in index + 1 until deref count
            {
                (deref borders)[at - 1] = (deref borders)[at]
            }

            deref count -= 1
        }

        .limiter.count      = 1
        .limiter.borders[0] = .low.borders[0]
        .limiter.borders[1] = .low.last()
        if not limiterBands
        {
            return
        }

        const BandsPerOctave: [3] f64 = [1.2, 2.0, 3.0]
        let density = BandsPerOctave[limiterBands - 1]
        var borders: [MaxLimiters + 1] s32
        var count   = 0_s32
        for index in .low.count + 1
        {
            borders[count] = .low.borders[index]
            count += 1
        }

        for index in 1 until .patches.count
        {
            borders[count] = .patches.borders[index]
            count += 1
        }

        Slice.sort(borders[until count])
        var index = 1_s32
        while index < count
        {
            let border   = borders[index]
            let previous = borders[index - 1]
            if Math.log2(cast(f64, border) / previous) * density >= 0.49
            {
                index += 1
                continue
            }

            // Of two close borders, one where a copied range starts stays, and so does the end.
            if border == previous or not .patches.contains(border) and border != .low.last()
            {
                removeBorder(ref borders, ref count, index)
            }
            else if not .patches.contains(previous)
            {
                removeBorder(ref borders, ref count, index - 1)
            }
            else
            {
                index += 1
            }
        }

        .limiter.count = count - 1
        for at in count
        {
            .limiter.borders[at] = borders[at]
        }
    }
}

// When the envelopes and the noise floors of one channel start and end, clause 4.6.18.3.3.
struct SbrGrid
{
    envelopes:    s32
    noises:       s32
    borders:      [MaxEnvelopes + 1] s32     // In time slots.
    noiseBorders: [3] s32
    isDetailed:   [MaxEnvelopes] bool     // Envelopes with the high frequency resolution.
    attack:       s32      // Envelope that starts with a transient, or -1.
    isSteady:     bool     // One envelope over the whole access unit.
}

impl SbrGrid
{
    // `timeSlots` is the number of time slots in the access unit.
    func read(reader: *BitReader, timeSlots: s32)->SbrGrid fail
    {
        const FixFix = 0_u32
        const FixVar = 1_u32
        const VarFix = 2_u32

        var result: #returntype
        let kind    = reader.get(2)
        var start   = 0_s32
        var end     = timeSlots
        var pointer = 0_s32
        if kind == FixFix
        {
            let count = 1_s32 << reader.get(2)
            if count > 4
            {
                fail InvalidFormatError{"AAC band replication has too many envelopes"}
            }

            let isDetailed = reader.get1() != 0
            for index in count
            {
                result.isDetailed[index] = isDetailed
                result.borders[index]    = index * ((timeSlots + count / 2) / count)
            }

            result.envelopes = count
            result.isSteady  = count == 1
        }
        else
        {
            if kind != FixVar
            {
                start = cast(s32, reader.get(2))
            }

            if kind != VarFix
            {
                end += cast(s32, reader.get(2))
            }

            let leading  = kind != FixVar ? cast(s32, reader.get(2)) : 0
            let trailing = kind != VarFix ? cast(s32, reader.get(2)) : 0
            let count    = leading + trailing + 1
            if count > MaxEnvelopes
            {
                fail InvalidFormatError{"AAC band replication has too many envelopes"}
            }

            result.envelopes  = count
            result.borders[0] = start
            for index in 1 until leading + 1
            {
                result.borders[index] = result.borders[index - 1] + 2 * cast(s32, reader.get(2)) + 2
            }

            var border = end
            for index in trailing
            {
                border -= 2 * cast(s32, reader.get(2)) + 2
                result.borders[count - 1 - index] = border
            }

            pointer = cast(s32, reader.get(count == 1 ? 1 : count <= 3 ? 2 : 3))
            for index in count
            {
                result.isDetailed[kind == FixVar ? count - 1 - index : index] = reader.get1() != 0
            }
        }

        let count = result.envelopes
        result.borders[count] = end
        for index in count where result.borders[index + 1] <= result.borders[index]
        {
            fail InvalidFormatError{"AAC band replication envelopes overlap"}
        }

        if pointer > count + 1
        {
            fail InvalidFormatError{"AAC band replication names a missing envelope"}
        }

        // The pointer counts from the end of the access unit when its last border moves.
        result.attack = -1
        var middle = count / 2
        if kind == VarFix
        {
            middle = pointer == 0 ? 1 : pointer == 1 ? count - 1 : pointer - 1
            if pointer > 1
            {
                result.attack = pointer - 1
            }
        }
        else if kind != FixFix
        {
            middle = count - Math.max(pointer - 1, 1)
            if pointer
            {
                result.attack = count + 1 - pointer
            }
        }

        result.noises = count > 1 ? 2 : 1
        result.noiseBorders[0] = start
        result.noiseBorders[result.noises] = end
        if count > 1
        {
            if middle <= 0 or middle >= count
            {
                fail InvalidFormatError{"AAC band replication names a missing envelope"}
            }

            result.noiseBorders[1] = result.borders[middle]
        }

        return result
    }
}

// The values one access unit states for one channel.
private struct SbrChannelData
{
    grid:         SbrGrid
    levels:       [MaxEnvelopes, MaxBandCount] s32     // Envelope scalefactors, in steps of 1.5 or 3 dB.
    noiseLevels:  [2, MaxNoiseBands] s32
    inverseModes: [MaxNoiseBands] u8
    hasSine:      [MaxBandCount] bool     // High-resolution bands with an added tone.
    isTimeCoded:  [MaxEnvelopes] bool
    isNoiseTime:  [2] bool
}

// What the extension payload of one access unit states for a channel element.
private struct SbrFrame
{
    isPresent: bool
    isReset:   bool     // The frequency bands differ from those of the access unit before.
    header:    SbrHeader
    bands:     SbrBands
    isCoupled: bool
    channels:  [2] SbrChannelData
}

// What one channel keeps between access units.
private struct SbrChannel
{
    analysis:     AnalysisBank
    synthesis:    SynthesisBank
    lowRe:        [QmfHistory, QmfStride] f32     // Last columns of the coded bands.
    lowIm:        [QmfHistory, QmfStride] f32
    highRe:       [LeadColumns, QmfStride] f32     // Adjusted columns past the end of the access unit.
    highIm:       [LeadColumns, QmfStride] f32
    levels:       [MaxBandCount] s32     // Last envelope, the base of deltas in time.
    isDetailed:   bool
    noiseLevels:  [MaxNoiseBands] s32
    inverseModes: [MaxNoiseBands] u8
    chirps:       [MaxNoiseBands] f32
    gains:        [SmoothSlots, RowWidth] f32
    noiseGains:   [SmoothSlots, RowWidth] f32
    hasSine:      [RowWidth] bool     // QMF bands whose tone goes on.
    noiseIndex:   u32
    sineIndex:    u32
    first:        s32 = 32     // Bands of the last access unit.
    count:        s32
    overhang:     s32     // Time slots of its last envelope past its end.
    endsInAttack: bool
}

// Column storage one decoder shares between its channels.
struct SbrScratch
{
    low:   QmfGrid
    high:  QmfGrid
    mixed: QmfGrid
    right: QmfGrid
}

// The band replication state of one channel element.
struct SbrElement
{
    sampleRate: u32     // Rate the bands are divided for, twice that of the coded channels.
    timeSlots:  s32     // Envelope time slots of one access unit.
    hasHeader:  bool
    header:     SbrHeader
    bands:      SbrBands
    frame:      SbrFrame
    channels:   [2] SbrChannel
    stereo:     PsDecoder
    isRestart:  bool     // The next payload follows no other.
}

// Codes of one kind of value, coded as differences in time or in frequency.
private struct SbrCodes
{
    time:      *const HuffTree
    frequency: *const HuffTree
    largest:   s32     // Largest difference, whose negative is the first symbol.
}

private var g_SbrTrees:   [10] HuffTree
private var g_NoiseRe:    [512 + MaxBandCount + 8] f32
private var g_NoiseIm:    [512 + MaxBandCount + 8] f32
private var g_HalfPowers: [320] f64     // 2^((index - 64) / 2).

func initializeSbrTables()
{
    initializeQmfTables()
    g_SbrTrees[0].build(SbrEnvelopeTime)
    g_SbrTrees[1].build(SbrEnvelopeFrequency)
    g_SbrTrees[2].build(SbrCoarseEnvelopeTime)
    g_SbrTrees[3].build(SbrCoarseEnvelopeFrequency)
    g_SbrTrees[4].build(SbrBalanceTime)
    g_SbrTrees[5].build(SbrBalanceFrequency)
    g_SbrTrees[6].build(SbrCoarseBalanceTime)
    g_SbrTrees[7].build(SbrCoarseBalanceFrequency)
    g_SbrTrees[8].build(SbrNoiseTime)
    g_SbrTrees[9].build(SbrNoiseBalanceTime)
    for index in g_NoiseRe.count
    {
        g_NoiseRe[index] = SbrNoise[2 * (index & 511)]
        g_NoiseIm[index] = SbrNoise[2 * (index & 511) + 1]
    }

    for index in g_HalfPowers.count
    {
        g_HalfPowers[index] = Math.pow(2.0, 0.5 * (cast(f64, index) - 64.0))
    }
}

private func envelopeCodes(isCoarse, isBalance: bool)->SbrCodes
{
    let tree = (isBalance ? 4_u64 : 0) + (isCoarse ? 2_u64 : 0)
    return {ref g_SbrTrees[tree], ref g_SbrTrees[tree + 1], isBalance ? (isCoarse ? 12 : 24) : (isCoarse ? 31 : 60)}
}

// Differences of the noise floor in frequency use the codes of the coarse envelope.
private func noiseCodes(isBalance: bool)->SbrCodes
{
    return isBalance ? {ref g_SbrTrees[9], ref g_SbrTrees[7], 12} : {ref g_SbrTrees[8], ref g_SbrTrees[3], 31}
}

private impl SbrCodes
{
    mtd const read(reader: *BitReader, isTimeCoded: bool)->s32 fail
    {
        let symbol = (isTimeCoded ? .time : .frequency).decode(reader)
        if symbol < 0
        {
            fail InvalidFormatError{"AAC band replication code is invalid"}
        }

        return symbol - .largest
    }
}

private impl SbrFrame
{
    mtd readDirections(reader: *BitReader, channel: u64)
    {
        let data = ref .channels[channel]
        for index in data.grid.envelopes
        {
            data.isTimeCoded[index] = reader.get1() != 0
        }

        for index in data.grid.noises
        {
            data.isNoiseTime[index] = reader.get1() != 0
        }
    }

    mtd readInverseModes(reader: *BitReader, channel: u64)
    {
        for index in .bands.noise.count
        {
            .channels[channel].inverseModes[index] = cast(u8, reader.get(2))
        }
    }

    // Reads the envelopes of a channel, and adds the differences they are coded as.
    mtd readEnvelopes(reader: *BitReader, channel: u64, state: *const SbrChannel) fail
    {
        let data      = ref .channels[channel]
        let isBalance = .isCoupled and channel == 1
        let isCoarse  = .header.coarseLevels and not data.grid.isSteady
        let codes     = envelopeCodes(isCoarse, isBalance)
        let step      = isBalance ? 2_s32 : 1
        let largest   = isCoarse ? MaxCoarseLevel : MaxFineLevel
        for index in data.grid.envelopes
        {
            let isDetailed = data.grid.isDetailed[index]
            let table      = isDetailed ? ref .bands.high : ref .bands.low
            let values     = cast([*] s32, ref data.levels[index, 0])
            if not data.isTimeCoded[index]
            {
                let bits  = 7_s32 - cast(s32, isCoarse) - cast(s32, isBalance)
                var level = step * cast(s32, reader.get(bits))
                values[0] = level
                for band in 1 until table.count
                {
                    level        += step * (try codes.read(reader, false))
                    values[band] = level
                }
            }
            else
            {
                let previous    = index ? cast([*] const s32, ref data.levels[index - 1, 0]) : cast([*] const s32, ref state.levels[0])
                let wasDetailed = index ? data.grid.isDetailed[index - 1] : state.isDetailed
                for band in table.count
                {
                    let source = .previousBand(band, isDetailed, wasDetailed)
                    values[band] = previous[source] + step * (try codes.read(reader, true))
                }
            }

            for band in table.count where values[band] < 0 or values[band] > largest
            {
                fail InvalidFormatError{"AAC band replication level is out of range"}
            }
        }
    }

    // Returns the band of the envelope before that a difference in time applies to.
    mtd const previousBand(band: s32, isDetailed, wasDetailed: bool)->s32
    {
        if isDetailed == wasDetailed
        {
            return band
        }

        let isOdd = .bands.high.count & 1
        return isDetailed ? (band + isOdd) / 2 : band ? 2 * band - isOdd : 0
    }

    mtd readNoise(reader: *BitReader, channel: u64, state: *const SbrChannel) fail
    {
        let data      = ref .channels[channel]
        let isBalance = .isCoupled and channel == 1
        let codes     = noiseCodes(isBalance)
        let step      = isBalance ? 2_s32 : 1
        for index in data.grid.noises
        {
            let values = cast([*] s32, ref data.noiseLevels[index, 0])
            if not data.isNoiseTime[index]
            {
                var level = step * cast(s32, reader.get(5))
                values[0] = level
                for band in 1 until .bands.noise.count
                {
                    level        += step * (try codes.read(reader, false))
                    values[band] = level
                }
            }
            else
            {
                let previous = index ? cast([*] const s32, ref data.noiseLevels[index - 1, 0]) : cast([*] const s32, ref state.noiseLevels[0])
                for band in .bands.noise.count
                {
                    values[band] = previous[band] + step * (try codes.read(reader, true))
                }
            }

            for band in .bands.noise.count where values[band] < 0 or values[band] > MaxNoiseLevel
            {
                fail InvalidFormatError{"AAC band replication noise level is out of range"}
            }
        }
    }

    mtd readSines(reader: *BitReader, channel: u64)
    {
        let hasSines = reader.get1() != 0
        for band in .bands.high.count
        {
            .channels[channel].hasSine[band] = hasSines and reader.get1() != 0
        }
    }
}

impl SbrElement
{
    mtd initialize(coreRate: u32, frameSamples: s32)
    {
        .sampleRate = 2 * coreRate
        .timeSlots  = frameSamples / SlotSamples
    }

    // Forgets the sound decoded so far, but not the header, which packets repeat only now and then.
    mtd restart()
    {
        let stereo = .stereo
        .beginFrame()
        .channels[0]      = {}
        .channels[1]      = {}
        .stereo           = {}
        .stereo.config    = stereo.config
        .stereo.hasConfig = stereo.hasConfig
        .isRestart        = true
    }

    // Forgets the payload of the access unit before.
    mtd beginFrame()
    {
        .frame.isPresent        = false
        .stereo.frame.isPresent = false
    }

    // Reads the extension payload that follows the coded channels in a fill element, table 4.62.
    //
    // A damaged payload leaves the access unit without replicated bands, and those after it until
    // the next header.
    mtd read(reader: *BitReader, bitCount: u64, hasChecksum, isPair: bool)
    {
        let left = reader.left()
        catch .readPayload(reader, hasChecksum, isPair)
        {
            .drop()
            return
        }

        if reader.overrun or left - reader.left() > bitCount
        {
            .drop()
        }
    }

    private mtd drop()
    {
        .beginFrame()
        .hasHeader = false
    }

    private mtd readPayload(reader: *BitReader, hasChecksum, isPair: bool) fail
    {
        if hasChecksum
        {
            discard reader.get(10)
        }

        let frame = ref .frame
        frame.isReset = .isRestart
        frame.header  = .header
        frame.bands   = .bands
        if reader.get1()
        {
            frame.header = SbrHeader.read(reader)
            if not .hasHeader or not frame.header.hasSameBands(.header)
            {
                frame.bands   = try SbrBands.create(frame.header, .sampleRate)
                frame.isReset = true
            }
            else if frame.header.limiterBands != .header.limiterBands
            {
                frame.bands.limit(frame.header.limiterBands)
            }
        }
        else if not .hasHeader
        {
            return
        }

        if isPair
        {
            try .readPair(reader)
        }
        else
        {
            try .readSingle(reader)
        }

        try .readExtensions(reader, isPair)
        frame.isPresent = true
    }

    private mtd readSingle(reader: *BitReader) fail
    {
        if reader.get1()
        {
            discard reader.get(4)
        }

        let frame = ref .frame
        frame.isCoupled        = false
        frame.channels[0].grid = try SbrGrid.read(reader, .timeSlots)
        frame.readDirections(reader, 0)
        frame.readInverseModes(reader, 0)
        try frame.readEnvelopes(reader, 0, ref .channels[0])
        try frame.readNoise(reader, 0, ref .channels[0])
        frame.readSines(reader, 0)
    }

    private mtd readPair(reader: *BitReader) fail
    {
        if reader.get1()
        {
            discard reader.get(8)
        }

        let frame = ref .frame
        frame.isCoupled        = reader.get1() != 0
        frame.channels[0].grid = try SbrGrid.read(reader, .timeSlots)
        frame.channels[1].grid = frame.isCoupled ? frame.channels[0].grid : try SbrGrid.read(reader, .timeSlots)
        frame.readDirections(reader, 0)
        frame.readDirections(reader, 1)
        frame.readInverseModes(reader, 0)
        if frame.isCoupled
        {
            frame.channels[1].inverseModes = frame.channels[0].inverseModes
            try frame.readEnvelopes(reader, 0, ref .channels[0])
            try frame.readNoise(reader, 0, ref .channels[0])
            try frame.readEnvelopes(reader, 1, ref .channels[1])
            try frame.readNoise(reader, 1, ref .channels[1])
        }
        else
        {
            frame.readInverseModes(reader, 1)
            try frame.readEnvelopes(reader, 0, ref .channels[0])
            try frame.readEnvelopes(reader, 1, ref .channels[1])
            try frame.readNoise(reader, 0, ref .channels[0])
            try frame.readNoise(reader, 1, ref .channels[1])
        }

        frame.readSines(reader, 0)
        frame.readSines(reader, 1)
    }

    private mtd readExtensions(reader: *BitReader, isPair: bool) fail
    {
        const ParametricStereoData = 2_u32
        if not reader.get1()
        {
            return
        }

        var size = reader.get(4)
        if size == 15
        {
            size += reader.get(8)
        }

        // One extension can follow another, and only parametric stereo is defined.
        let end = cast(s64, reader.left()) - 8 * size
        while cast(s64, reader.left()) - end > 7 and not reader.overrun
        {
            if reader.get(2) != ParametricStereoData or isPair
            {
                break
            }

            try .stereo.read(reader, 2 * .timeSlots)
        }

        let unread = cast(s64, reader.left()) - end
        if unread < 0
        {
            fail InvalidFormatError{"AAC band replication extension is truncated"}
        }

        for unread
        {
            discard reader.get1()
        }
    }

    // Rebuilds the full band of the element from its coded channels.
    //
    // `inputs` and `outputs` hold one row per channel. A stereo output of a single channel comes
    // from its parametric stereo, or repeats that channel. `isDownsampled` keeps the rate of the coded channels.
    mtd process(inputs: [..] const ([*] const f32), outputs: [..] const ([*] f32), scratch: *SbrScratch, isDownsampled: bool)
    {
        func synthesize(bank: *SynthesisBank, columns: *const QmfGrid, slots: u64, output: [*] f32, isDownsampled: bool)
        {
            if isDownsampled
            {
                bank.process!{32}(columns, slots, output)
            }
            else
            {
                bank.process!{64}(columns, slots, output)
            }
        }

        let slots = cast(u64, 2 * .timeSlots)
        let frame = ref .frame
        if frame.isPresent
        {
            .header    = frame.header
            .bands     = frame.bands
            .hasHeader = true
            .isRestart = false
        }

        for input, index in inputs
        {
            let channel = ref .channels[index]
            .buildColumns(channel, index, input, scratch)
            if outputs.count == inputs.count
            {
                synthesize(ref channel.synthesis, ref scratch.mixed, slots, outputs[index], isDownsampled)
                continue
            }

            .stereo.process(ref scratch.mixed, ref scratch.right, slots, channel.first + channel.count)
            synthesize(ref channel.synthesis, ref scratch.mixed, slots, outputs[0], isDownsampled)
            synthesize(ref .channels[1].synthesis, ref scratch.right, slots, outputs[1], isDownsampled)
        }
    }

    // Fills `scratch.mixed` with the coded bands and the replicated ones above them.
    private mtd buildColumns(channel: *SbrChannel, index: u64, input: [*] const f32, scratch: *SbrScratch)
    {
        let slots = 2 * .timeSlots
        let low   = ref scratch.low
        Memory.copy(ref low.re[0, 0], ref channel.lowRe[0, 0], #sizeof(channel.lowRe))
        Memory.copy(ref low.im[0, 0], ref channel.lowIm[0, 0], #sizeof(channel.lowIm))
        for slot in QmfHistory
        {
            // The coded bands of the access unit before end where its replicated ones started.
            Memory.clear(ref low.re[slot, channel.first], (QmfStride - channel.first) * #sizeof(f32))
            Memory.clear(ref low.im[slot, channel.first], (QmfStride - channel.first) * #sizeof(f32))
        }

        channel.analysis.process(input[until .timeSlots * SlotSamples], low, QmfHistory)
        Memory.copy(ref channel.lowRe[0, 0], ref low.re[slots, 0], #sizeof(channel.lowRe))
        Memory.copy(ref channel.lowIm[0, 0], ref low.im[slots, 0], #sizeof(channel.lowIm))

        let isActive      = .frame.isPresent
        let previousFirst = channel.first
        let previousCount = channel.count
        let previousEnd   = 2 * channel.overhang
        channel.first    = 32
        channel.count    = 0
        channel.overhang = 0
        if isActive
        {
            let data = ref .frame.channels[index]
            Memory.clear(ref scratch.high, #sizeof(QmfGrid))
            channel.first = .bands.first
            channel.count = .bands.count
            let end = data.grid.borders[data.grid.envelopes]
            channel.overhang = end - .timeSlots
            channel.updateChirps(ref .bands, data)
            generate(low, ref scratch.high, ref .bands, ref channel.chirps, slots, 2 * data.grid.borders[0], 2 * end)
            .adjust(channel, index, ref scratch.high)
        }

        // The envelopes of the access unit before can go on into this one.
        let mixed = ref scratch.mixed
        Memory.clear(mixed, #sizeof(QmfGrid))
        for slot in slots
        {
            let isPrevious = slot < previousEnd
            let first      = isPrevious ? previousFirst : channel.first
            let count      = isPrevious ? previousCount : channel.count
            let highRe     = isPrevious ? cast([*] const f32, ref channel.highRe[slot, 0]) : cast([*] const f32, ref scratch.high.re[slot, 0])
            let highIm     = isPrevious ? cast([*] const f32, ref channel.highIm[slot, 0]) : cast([*] const f32, ref scratch.high.im[slot, 0])
            Memory.copy(ref mixed.re[slot, 0], ref low.re[slot + AdjustDelay, 0], first * #sizeof(f32))
            Memory.copy(ref mixed.im[slot, 0], ref low.im[slot + AdjustDelay, 0], first * #sizeof(f32))
            if count
            {
                Memory.copy(ref mixed.re[slot, first], highRe + first, count * #sizeof(f32))
                Memory.copy(ref mixed.im[slot, first], highIm + first, count * #sizeof(f32))
            }
        }

        // Parametric stereo filters the lowest bands ahead of the access unit.
        for slot in slots until slots + LeadColumns
        {
            Memory.copy(ref mixed.re[slot, 0], ref low.re[slot + AdjustDelay, 0], PsSplitBands * #sizeof(f32))
            Memory.copy(ref mixed.im[slot, 0], ref low.im[slot + AdjustDelay, 0], PsSplitBands * #sizeof(f32))
        }

        if isActive
        {
            Memory.copy(ref channel.highRe[0, 0], ref scratch.high.re[slots, 0], #sizeof(channel.highRe))
            Memory.copy(ref channel.highIm[0, 0], ref scratch.high.im[slots, 0], #sizeof(channel.highIm))
        }
    }
}

private impl SbrChannel
{
    // Derives how much of the tonality of the source each noise band loses, clause 4.6.18.6.2.
    mtd updateChirps(bands: *const SbrBands, data: *const SbrChannelData)
    {
        const Targets: [4, 4] f32 = [
            [0.0, 0.6, 0.9, 0.98],
            [0.6, 0.75, 0.9, 0.98],
            [0.0, 0.75, 0.9, 0.98],
            [0.0, 0.75, 0.9, 0.98]]
        for band in bands.noise.count
        {
            let mode     = data.inverseModes[band]
            let target   = Targets[.inverseModes[band], mode]
            let previous = .chirps[band]
            let chirp    = target < previous ? 0.75 * target + 0.25 * previous : 0.90625 * target + 0.09375 * previous
            .chirps[band]       = chirp < 0.015625 ? 0.0 : chirp
            .inverseModes[band] = mode
        }
    }
}

// Copies the coded bands up and filters out the tonality the chirps ask to remove, clause
// 4.6.18.6. Column `slot` of `high` comes from column `slot + AdjustDelay` of `low`.
private func generate(low: *const QmfGrid, high: *QmfGrid, bands: *const SbrBands, chirps: *const ([MaxNoiseBands] f32), slots, begin, end: s32)
{
    // Second-order linear prediction of every coded band, one vector of bands at a time.
    var firstRe, firstIm, secondRe, secondIm: [QmfStride] f32
    for group in (bands.first + 3) / 4
    {
        let at = 4 * group
        var phi01re, phi01im, phi02re, phi02im, phi12re, phi12im, phi11, phi22: Simd.F32x4
        for slot in slots + cast(s32, QmfHistory) - 2
        {
            let re0 = Simd.load(ref low.re[slot + 2, at])
            let im0 = Simd.load(ref low.im[slot + 2, at])
            let re1 = Simd.load(ref low.re[slot + 1, at])
            let im1 = Simd.load(ref low.im[slot + 1, at])
            let re2 = Simd.load(ref low.re[slot, at])
            let im2 = Simd.load(ref low.im[slot, at])
            phi01re += re0 * re1 + im0 * im1
            phi01im += im0 * re1 - re0 * im1
            phi02re += re0 * re2 + im0 * im2
            phi02im += im0 * re2 - re0 * im2
            phi12re += re1 * re2 + im1 * im2
            phi12im += im1 * re2 - re1 * im2
            phi11   += re1 * re1 + im1 * im1
            phi22   += re2 * re2 + im2 * im2
        }

        for lane in 4
        {
            let p01re  = cast(f64, phi01re[lane])
            let p01im  = cast(f64, phi01im[lane])
            let p02re  = cast(f64, phi02re[lane])
            let p02im  = cast(f64, phi02im[lane])
            let p12re  = cast(f64, phi12re[lane])
            let p12im  = cast(f64, phi12im[lane])
            let energy = cast(f64, phi11[lane])

            // The factor keeps the prediction of a pure tone stable.
            let determinant = cast(f64, phi22[lane]) * energy - (p12re * p12re + p12im * p12im) / 1.000001
            var second, first: [2] f64
            if determinant != 0
            {
                second = [(p01re * p12re - p01im * p12im - p02re * energy) / determinant,
                          (p01re * p12im + p01im * p12re - p02im * energy) / determinant]
            }

            if energy != 0
            {
                first = [-(p01re + second[0] * p12re + second[1] * p12im) / energy,
                         -(p01im + second[1] * p12re - second[0] * p12im) / energy]
            }

            let isStable = first[0] * first[0] + first[1] * first[1] < 16 and
                           second[0] * second[0] + second[1] * second[1] < 16
            if isStable
            {
                firstRe[at + lane]  = cast(f32, first[0])
                firstIm[at + lane]  = cast(f32, first[1])
                secondRe[at + lane] = cast(f32, second[0])
                secondIm[at + lane] = cast(f32, second[1])
            }
        }
    }

    for patch in bands.patches.count
    {
        let target    = bands.patches.borders[patch]
        let source    = bands.patchSources[patch]
        let count     = bands.patches.borders[patch + 1] - target
        var a0re, a0im, a1re, a1im: [QmfStride] f32
        var noiseBand = 0_s32
        for index in count
        {
            while target + index >= bands.noise.borders[noiseBand + 1]
            {
                noiseBand += 1
            }

            let chirp = (deref chirps)[noiseBand]
            a0re[index] = chirp * firstRe[source + index]
            a0im[index] = chirp * firstIm[source + index]
            a1re[index] = chirp * chirp * secondRe[source + index]
            a1im[index] = chirp * chirp * secondIm[source + index]
        }

        for slot in begin until end
        {
            let column = slot + AdjustDelay
            for group in (count + 3) / 4
            {
                let at   = 4 * group
                let from = source + at
                let re1  = Simd.load(ref low.re[column - 1, from])
                let im1  = Simd.load(ref low.im[column - 1, from])
                let re2  = Simd.load(ref low.re[column - 2, from])
                let im2  = Simd.load(ref low.im[column - 2, from])
                let b0re = Simd.load(ref a0re[at])
                let b0im = Simd.load(ref a0im[at])
                let b1re = Simd.load(ref a1re[at])
                let b1im = Simd.load(ref a1im[at])
                Simd.store(ref high.re[slot, target + at],
                           Simd.load(ref low.re[column, from]) + b0re * re1 - b0im * im1 + b1re * re2 - b1im * im2)
                Simd.store(ref high.im[slot, target + at],
                           Simd.load(ref low.im[column, from]) + b0re * im1 + b0im * re1 + b1re * im2 + b1im * re2)
            }
        }
    }

    // Vectors reach past the last range, where a dropped one leaves silence.
    for slot in begin until end
    {
        Simd.store(ref high.re[slot, bands.patches.last()], Simd.splat(0.0_f32))
        Simd.store(ref high.im[slot, bands.patches.last()], Simd.splat(0.0_f32))
    }
}

// The gains of the replicated bands during one envelope, by band above the first one.
private struct SbrGains
{
    gain:  [RowWidth] f32
    noise: [RowWidth] f32
    sine:  [RowWidth] f32     // Amplitude of the added tone, or zero.
    mask:  [RowWidth] f32     // Zero where no noise is added.
}

private impl SbrElement
{
    // Returns the energies one envelope and its noise floor ask for, clause 4.6.18.3.5.
    mtd const dequantize(index: u64, envelope, noise: s32, energies: *[MaxBandCount] f32, noises: *[MaxNoiseBands] f32)
    {
        #[Swag.Inline]
        func halfPower(exponent: s32)->f64 => g_HalfPowers[Math.clamp(exponent + 64, 0, 319)]

        let frame    = ref .frame
        let data     = ref frame.channels[frame.isCoupled ? 0 : index]
        let balance  = ref frame.channels[1]
        let isCoarse = frame.header.coarseLevels and not data.grid.isSteady
        let step     = isCoarse ? 2_s32 : 1
        let center   = isCoarse ? 12_s32 : 24
        let sign     = index ? -1_s32 : 1
        for band in (data.grid.isDetailed[envelope] ? .bands.high : .bands.low).count
        {
            let level = 64.0 * halfPower(step * data.levels[envelope, band])
            let share = frame.isCoupled ? 2.0 / (1.0 + halfPower(sign * step * (center - balance.levels[envelope, band]))) : 1.0
            (deref energies)[band] = cast(f32, level * share)
        }

        for band in .bands.noise.count
        {
            let level = halfPower(2 * (6 - data.noiseLevels[noise, band]))
            let share = frame.isCoupled ? 2.0 / (1.0 + halfPower(sign * 2 * (12 - balance.noiseLevels[noise, band]))) : 1.0
            (deref noises)[band] = cast(f32, level * share)
        }
    }

    // Gives the replicated bands of `high` the energy the envelopes ask for, and adds the noise
    // and the tones the source lacks, clause 4.6.18.7.
    mtd adjust(channel: *SbrChannel, index: u64, high: *QmfGrid)
    {
        #[Swag.Inline]
        func smooth(rows: *const ([SmoothSlots + QmfColumns, RowWidth] f32), row, at: s32)->Simd.F32x4
        {
            return Simd.load(ref (deref rows)[row, at]) * 0.33333333_f32 +
                   Simd.load(ref (deref rows)[row - 1, at]) * 0.30150283_f32 +
                   Simd.load(ref (deref rows)[row - 2, at]) * 0.21816950_f32 +
                   Simd.load(ref (deref rows)[row - 3, at]) * 0.11516383_f32 +
                   Simd.load(ref (deref rows)[row - 4, at]) * 0.03183050_f32
        }

        let data     = ref .frame.channels[index]
        let grid     = ref data.grid
        let first    = .bands.first
        let count    = .bands.count
        let begin    = 2 * grid.borders[0]
        let end      = 2 * grid.borders[grid.envelopes]
        let smooths  = not .header.skipsSmoothing
        let attackIn = channel.endsInAttack ? 0_s32 : -1
        if .frame.isReset
        {
            channel.noiseIndex = 0
        }

        var history = SmoothSlots
        var gains, noiseGains: [SmoothSlots + QmfColumns, RowWidth] f32
        var hasSine: [RowWidth] bool
        var noise   = 0_s32
        for envelope in grid.envelopes
        {
            if grid.borders[envelope] >= grid.noiseBorders[noise + 1]
            {
                noise += 1
            }

            let slotBegin = 2 * grid.borders[envelope]
            let slotEnd   = 2 * grid.borders[envelope + 1]
            let isAttack  = envelope == grid.attack or envelope == attackIn
            var current: SbrGains
            .computeGains(channel, index, envelope, noise, isAttack, high, ref current, ref hasSine)
            if not envelope
            {
                // The gains before the first envelope of a stream are taken to be the same.
                for slot in SmoothSlots
                {
                    gains[slot]      = .frame.isReset ? current.gain : channel.gains[slot]
                    noiseGains[slot] = .frame.isReset ? current.noise : channel.noiseGains[slot]
                }
            }

            for slot in slotBegin until slotEnd
            {
                gains[history]      = current.gain
                noiseGains[history] = current.noise
                let column  = slot
                let noiseRe = cast([*] const f32, ref g_NoiseRe[channel.noiseIndex + 1])
                let noiseIm = cast([*] const f32, ref g_NoiseIm[channel.noiseIndex + 1])
                for group in (count + 3) / 4
                {
                    let at     = 4 * group
                    let gain   = smooths and not isAttack ? smooth(ref gains, history, at) : Simd.load(ref current.gain[at])
                    let amount = (smooths and not isAttack ? smooth(ref noiseGains, history, at) : Simd.load(ref current.noise[at])) * Simd.load(ref current.mask[at])
                    let re     = ref high.re[column, first + at]
                    let im     = ref high.im[column, first + at]
                    Simd.store(re, Simd.load(re) * gain + amount * Simd.load(noiseRe + at))
                    Simd.store(im, Simd.load(im) * gain + amount * Simd.load(noiseIm + at))
                }

                // The tones turn by a quarter each column, the other way in every second band.
                let phase = channel.sineIndex & 3
                for band in count where current.sine[band] != 0
                {
                    let amplitude = phase & 2 ? -current.sine[band] : current.sine[band]
                    if phase & 1
                    {
                        high.im[column, first + band] += (first + band) & 1 ? -amplitude : amplitude
                    }
                    else
                    {
                        high.re[column, first + band] += amplitude
                    }
                }

                channel.sineIndex  += 1
                channel.noiseIndex = (channel.noiseIndex + cast(u32, count)) & 511
                history += 1
            }
        }

        // Vectors reach a few bands past the replicated range, which stay silent.
        for slot in begin until end
        {
            Simd.store(ref high.re[slot, first + count], Simd.splat(0.0_f32))
            Simd.store(ref high.im[slot, first + count], Simd.splat(0.0_f32))
        }

        for slot in SmoothSlots
        {
            channel.gains[slot]      = gains[history - SmoothSlots + slot]
            channel.noiseGains[slot] = noiseGains[history - SmoothSlots + slot]
        }

        let last = grid.envelopes - 1
        for band in MaxBandCount
        {
            channel.levels[band] = data.levels[last, band]
        }

        channel.isDetailed   = grid.isDetailed[last]
        channel.endsInAttack = grid.attack == grid.envelopes
        for band in MaxNoiseBands
        {
            channel.noiseLevels[band] = data.noiseLevels[grid.noises - 1, band]
        }

        Memory.clear(ref channel.hasSine, #sizeof(channel.hasSine))
        for band in count
        {
            channel.hasSine[first + band] = hasSine[band]
        }
    }

    // Computes the gains of one envelope, and marks in `hasSine` the bands that carry a tone.
    mtd const computeGains(channel: *const SbrChannel,
                           index: u64,
                           envelope,
                           noise: s32,
                           isAttack: bool,
                           high: *const QmfGrid,
                           result: *SbrGains,
                           hasSine: *[RowWidth] bool)
    {
        const LimiterGains: [4] f64 = [0.70795, 1.0, 1.41254, 1e10]
        const MaxBoost = 1.584893192_f64
        const Tiny     = 1e-12_f64

        let data  = ref .frame.channels[index]
        let grid  = ref data.grid
        let first = .bands.first
        let count = .bands.count
        var energies: [MaxBandCount] f32
        var noises:   [MaxNoiseBands] f32
        .dequantize(index, envelope, noise, ref energies, ref noises)

        // A tone starts with the transient, unless it goes on from the access unit before.
        Memory.clear(hasSine, #sizeof(deref hasSine))
        for band in .bands.high.count where data.hasSine[band]
        {
            let middle = (.bands.high.borders[band] + .bands.high.borders[band + 1]) / 2
            (deref hasSine)[middle - first] = envelope >= grid.attack or channel.hasSine[middle]
        }

        // Give every QMF band the values of the bands it belongs to.
        var wanted, floors, measured: [RowWidth] f64
        var isTonal: [RowWidth] bool
        let table = grid.isDetailed[envelope] ? ref .bands.high : ref .bands.low
        for band in table.count
        {
            var isMarked = false
            for at in table.borders[band] - first until table.borders[band + 1] - first
            {
                wanted[at] = energies[band]
                isMarked   = isMarked or (deref hasSine)[at]
            }

            for at in table.borders[band] - first until table.borders[band + 1] - first
            {
                isTonal[at] = isMarked
            }
        }

        for band in .bands.noise.count
        {
            for at in .bands.noise.borders[band] - first until .bands.noise.borders[band + 1] - first
            {
                floors[at] = noises[band]
            }
        }

        // Measure the energy of the copied bands, alone or over their scalefactor band.
        let slotBegin = 2 * grid.borders[envelope]
        let slotEnd   = 2 * grid.borders[envelope + 1]
        for group in (count + 3) / 4
        {
            var total = Simd.splat(0.0_f32)
            for slot in slotBegin until slotEnd
            {
                let re = Simd.load(ref high.re[slot, first + 4 * group])
                let im = Simd.load(ref high.im[slot, first + 4 * group])
                total += re * re + im * im
            }

            for lane in 4
            {
                measured[4 * group + lane] = cast(f64, total[lane]) / (slotEnd - slotBegin)
            }
        }

        if not .header.interpolates
        {
            for band in table.count
            {
                let begin = table.borders[band] - first
                let end   = table.borders[band + 1] - first
                var sum   = 0_f64
                for at in begin until end
                {
                    sum += measured[at]
                }

                for at in begin until end
                {
                    measured[at] = sum / (end - begin)
                }
            }
        }

        let limit = LimiterGains[.header.limiterGains]
        for band in .bands.limiter.count
        {
            let begin  = .bands.limiter.borders[band] - first
            let end    = .bands.limiter.borders[band + 1] - first
            var asked  = Tiny
            var source = Tiny
            for at in begin until end
            {
                asked  += wanted[at]
                source += measured[at]
            }

            // Limit the gains, then give back the energy that takes away.
            let largest = Math.min(limit * Math.sqrt(asked / source), 1e5)
            var reached = Tiny
            var gains, amounts, tones: [RowWidth] f64
            for at in begin until end
            {
                let share = wanted[at] / (1.0 + floors[at])
                let tone  = (deref hasSine)[at] ? Math.sqrt(share) : 0.0
                var gain  = share / (1.0 + measured[at])
                if isTonal[at]
                {
                    gain *= floors[at]
                }
                else if isAttack
                {
                    gain *= 1.0 + floors[at]
                }

                gain = Math.sqrt(gain)
                let amount = Math.sqrt(share * floors[at]) * (gain > largest ? largest / gain : 1.0)
                gains[at]   = Math.min(gain, largest)
                amounts[at] = amount
                tones[at]   = tone
                reached     += measured[at] * gains[at] * gains[at] + tone * tone
                if tone == 0 and not isAttack
                {
                    reached += amount * amount
                }
            }

            let boost = Math.min(Math.sqrt(asked / reached), MaxBoost)
            for at in begin until end
            {
                result.gain[at]  = cast(f32, gains[at] * boost)
                result.noise[at] = cast(f32, amounts[at] * boost)
                result.sine[at]  = cast(f32, tones[at] * boost)
                result.mask[at]  = tones[at] != 0 or isAttack ? 0.0 : 1.0
            }
        }
    }
}
