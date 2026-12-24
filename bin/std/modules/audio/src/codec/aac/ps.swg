//! Format: MPEG-4 parametric stereo (HE-AAC v2).
//! Supported: Intensity, coherence and phase parameters in 10, 20 and 34 bands, for access units of 32 and 30 columns.
//! Not supported: The baseline decoder without phases and 30-column access units.
//! Role: This file owns the parameter syntax, the hybrid filterbank, the decorrelator and the stereo mix of ISO/IEC 14496-3 clause 8.6.4.
//
#global namespace Aac
#global internal

using Core, Core.Errors, Core.Math

const PsSplitBands = 5     // QMF bands the finest hybrid filterbank splits.

private const MaxPsEnvelopes = 5      // Four a frame can state, and the rest of the access unit.
private const MaxPsBands     = 34     // Parameter bands.
private const HybridWidth    = 96     // Hybrid bands, padded to whole vectors.
private const FilterReach    = 6      // Columns a hybrid filter reads on both sides.
private const FilterTaps     = 2 * FilterReach + 1
private const LongDelay      = 14
private const AllpassWidth   = 52
private const AllpassStages  = 3
private const MaxAllpassLag  = 5
private const AllpassLags: [AllpassStages] s32 = [3, 4, 5]

// Hybrid rows of one access unit, after the ones the delays reach back to.
private struct HybridRows!{History: u64}
{
    re: [History + QmfSlots, HybridWidth] f32
    im: [History + QmfSlots, HybridWidth] f32
}

// The constants of one hybrid layout. The first one serves 10 and 20 parameter bands.
private struct PsLayout
{
    bands:         s32     // Parameter bands.
    hybridBands:   s32
    splitBands:    s32     // QMF bands that are split.
    subbands:      s32     // Hybrid bands they are split into.
    allpassBands:  s32     // Hybrid bands with an all-pass decorrelator.
    longDelayEnd:  s32     // First hybrid band with the short delay.
    firstMirrored: s32     // Hybrid bands of negative frequency.
    endMirrored:   s32
    map:           [HybridWidth] u8     // Parameter band of each hybrid band.
    sources:       [32] u8     // QMF band each split band comes from.
    filterRe:      [32, FilterTaps] f32
    filterIm:      [32, FilterTaps] f32
    phaseRe:       [AllpassWidth] f32
    phaseIm:       [AllpassWidth] f32
    stageRe:       [AllpassStages, AllpassWidth] f32
    stageIm:       [AllpassStages, AllpassWidth] f32
    stageGain:     [AllpassStages, AllpassWidth] f32
}

private var g_PsLayouts: [2] PsLayout
private var g_PsTrees:   [10] HuffTree

func initializePsTables()
{
    g_PsTrees[0].build(PsIidFrequency)
    g_PsTrees[1].build(PsIidTime)
    g_PsTrees[2].build(PsFineIidFrequency)
    g_PsTrees[3].build(PsFineIidTime)
    g_PsTrees[4].build(PsIccFrequency)
    g_PsTrees[5].build(PsIccTime)
    g_PsTrees[6].build(PsIpdFrequency)
    g_PsTrees[7].build(PsIpdTime)
    g_PsTrees[8].build(PsOpdFrequency)
    g_PsTrees[9].build(PsOpdTime)

    with g_PsLayouts[0]
    {
        .bands         = 20
        .hybridBands   = 71
        .splitBands    = 3
        .subbands      = 10
        .allpassBands  = 30
        .longDelayEnd  = 42
        .firstMirrored = 0
        .endMirrored   = 2
        Memory.copy(ref .map[0], ref PsBandMap20[0], PsBandMap20.count)

        // The outer parts of the first band are added in pairs.
        const Targets: [8] u8 = [2, 3, 4, 5, 5, 4, 0, 1]
        for part in 8
        {
            .addFilter(Targets[part], 0, 0, cast(f64, part) + 0.5, 8, true)
        }

        .addFilter(7, 1, 1, 0, 2, false)
        .addFilter(6, 1, 1, 1, 2, false)
        .addFilter(8, 2, 1, 0, 2, false)
        .addFilter(9, 2, 1, 1, 2, false)
        .initDecorrelator([-3, -1, 1, 3, 5, 7, 10, 14, 18, 22], 8, 7, 10)
    }

    with g_PsLayouts[1]
    {
        .bands         = 34
        .hybridBands   = 91
        .splitBands    = 5
        .subbands      = 32
        .allpassBands  = 50
        .longDelayEnd  = 62
        .firstMirrored = 9
        .endMirrored   = 12
        Memory.copy(ref .map[0], ref PsBandMap34[0], PsBandMap34.count)

        const Parts: [5] u8 = [12, 8, 4, 4, 4]
        var target = 0_u64
        for band in 5
        {
            for part in Parts[band]
            {
                .addFilter(target, band, Math.min(band, 2) + 2, cast(f64, part) + 0.5, Parts[band], true)
                target += 1
            }
        }

        .initDecorrelator([2, 6, 10, 14, 18, 22, 26, 30, 34, -10, -6, -2, 51, 57, 15, 21, 27, 33, 39, 45, 54, 66, 78, 42, 102, 66, 78, 90, 102, 114, 126, 90],
                          24,
                          27,
                          32)
    }
}

private impl PsLayout
{
    mtd addFilter(target, source, prototype: u64, part, parts: f64, isComplex: bool)
    {
        .sources[target] = cast(u8, source)
        for tap in FilterTaps
        {
            let angle  = 2 * Math.ConstF64.Pi * part / parts * (cast(f64, tap) - FilterReach)
            let weight = cast(f64, PsHybridFilters[prototype, tap])
            .filterRe[target, tap] += cast(f32, weight * Math.cos(angle))
            if isComplex
            {
                .filterIm[target, tap] += cast(f32, weight * Math.sin(angle))
            }
        }
    }

    // `centers` holds the frequency of each split band times `scale`. The ones above are half-way
    // between two QMF bands, `offset` hybrid bands before their own index.
    mtd initDecorrelator(centers: [..] const s16, scale: f64, offset, decayStart: s32)
    {
        const Gains:  [AllpassStages] f64 = [0.65143905753106, 0.56471812200776, 0.48954165955695]
        const Delays: [AllpassStages] f64 = [0.43, 0.75, 0.347]
        for band in .allpassBands
        {
            let center = band < cast(s32, centers.count) ? centers[band] / scale : cast(f64, band - offset) + 0.5
            let decay  = band > decayStart ? Math.max(1.0 - 0.05 * (band - decayStart), 0.0) : 1.0
            .phaseRe[band] = cast(f32, Math.cos(-Math.ConstF64.Pi * 0.39 * center))
            .phaseIm[band] = cast(f32, Math.sin(-Math.ConstF64.Pi * 0.39 * center))
            for stage in AllpassStages
            {
                .stageRe[stage, band]   = cast(f32, Math.cos(-Math.ConstF64.Pi * Delays[stage] * center))
                .stageIm[stage, band]   = cast(f32, Math.sin(-Math.ConstF64.Pi * Delays[stage] * center))
                .stageGain[stage, band] = cast(f32, Gains[stage] * decay)
            }
        }
    }
}

// Which parameters a stream carries, from the last header.
private struct PsConfig
{
    hasIntensity:  bool
    intensityMode: u32
    hasCoherence:  bool
    coherenceMode: u32
    hasExtension:  bool
}

private impl PsConfig
{
    const Bands:      [3] u8 = [10, 20, 34]
    const PhaseBands: [3] u8 = [5, 11, 17]

    mtd const usesFineLayout()->bool
    {
        return .hasIntensity and .intensityMode % 3 == 2 or .hasCoherence and .coherenceMode % 3 == 2
    }
}

private alias PsValues = [MaxPsBands] s32

// The parameters of one access unit.
private struct PsFrame
{
    isPresent:   bool
    envelopes:   s32
    borders:     [MaxPsEnvelopes] s32     // Last column of each envelope.
    hasPhases:   bool
    intensities: [MaxPsEnvelopes] PsValues
    coherences:  [MaxPsEnvelopes] PsValues
    phases:      [MaxPsEnvelopes] PsValues
    offsets:     [MaxPsEnvelopes] PsValues
}

// How the two outputs mix the signal and its decorrelated copy, for one parameter band: left from
// the signal, right from the signal, left from the copy, right from the copy.
private struct PsMix
{
    re: [4] f32
    im: [4] f32
}

// Rebuilds two channels from the bands of one and the parameters beside them.
struct PsDecoder
{
    frame:     PsFrame
    hasConfig: bool
    config:    PsConfig
    intensity: PsValues     // Last values, the base of differences in time.
    coherence: PsValues
    phase:     PsValues
    offset:    PsValues
    layout:    u64
    mixes:     [MaxPsBands] PsMix
    phases:    [2] PsValues     // Phases of the last two envelopes, in parameter bands of the layout.
    offsets:   [2] PsValues
    tailRe:    [PsSplitBands, FilterReach] f32
    tailIm:    [PsSplitBands, FilterReach] f32
    delayRe:   [LongDelay, HybridWidth] f32
    delayIm:   [LongDelay, HybridWidth] f32
    allpassRe: [AllpassStages, MaxAllpassLag, AllpassWidth] f32
    allpassIm: [AllpassStages, MaxAllpassLag, AllpassWidth] f32
    peaks:     [MaxPsBands] f32
    energies:  [MaxPsBands] f32
    excesses:  [MaxPsBands] f32
}

impl PsDecoder
{
    // Reads the parameters of an access unit of `slots` columns, table 8.9.
    mtd read(reader: *BitReader, slots: s32) fail
    {
        if reader.get1()
        {
            with var config: PsConfig
            {
                .hasIntensity  = reader.get1() != 0
                .intensityMode = .hasIntensity ? reader.get(3) : 0
                .hasCoherence  = reader.get1() != 0
                .coherenceMode = .hasCoherence ? reader.get(3) : 0
                .hasExtension  = reader.get1() != 0
                if .intensityMode > 5 or .coherenceMode > 5
                {
                    fail InvalidFormatError{"AAC parametric stereo mode is invalid"}
                }
            }

            .config    = config
            .hasConfig = true
        }
        else if not .hasConfig
        {
            // Nothing can be read before the first header.
            fail InvalidFormatError{"AAC parametric stereo has no header"}
        }

        const Envelopes: [2, 4] s32 = [[0, 1, 2, 4], [1, 2, 3, 4]]
        let frame      = ref .frame
        let hasBorders = reader.get1()
        frame.envelopes = Envelopes[hasBorders, reader.get(2)]
        for index in frame.envelopes
        {
            frame.borders[index] = hasBorders ? Math.min(cast(s32, reader.get(5)), slots - 1) : slots * (index + 1) / frame.envelopes - 1
        }

        let isFine     = .config.intensityMode >= 3
        let largest    = isFine ? 15_s32 : 7
        let iidBands   = .config.hasIntensity ? PsConfig.Bands[.config.intensityMode % 3] : 0
        let iccBands   = .config.hasCoherence ? PsConfig.Bands[.config.coherenceMode % 3] : 0
        let phaseBands = .config.hasIntensity ? PsConfig.PhaseBands[.config.intensityMode % 3] : 0

        // Values that hold under a new header can be out of the range of its grid.
        for band in .intensity.count
        {
            .intensity[band] = Math.clamp(.intensity[band], -largest, largest)
        }

        for index in frame.envelopes where iidBands
        {
            try readValues(reader, ref .intensity, iidBands, isFine ? 2 : 0, isFine ? 30 : 14, -largest, largest)
            frame.intensities[index] = .intensity
        }

        for index in frame.envelopes where iccBands
        {
            try readValues(reader, ref .coherence, iccBands, 4, 7, 0, 7)
            frame.coherences[index] = .coherence
        }

        frame.hasPhases = false
        if .config.hasExtension
        {
            try .readExtension(reader, phaseBands)
        }

        // The last values hold until the end of the access unit, also under a new header.
        if not iidBands
        {
            Memory.clear(ref .intensity, #sizeof(.intensity))
            Memory.clear(ref frame.intensities, #sizeof(frame.intensities))
        }

        if not iccBands
        {
            Memory.clear(ref .coherence, #sizeof(.coherence))
            Memory.clear(ref frame.coherences, #sizeof(frame.coherences))
        }

        if not frame.hasPhases
        {
            Memory.clear(ref .phase, #sizeof(.phase))
            Memory.clear(ref .offset, #sizeof(.offset))
        }

        let last = frame.envelopes
        if not last or frame.borders[last - 1] < slots - 1
        {
            frame.borders[last]     = slots - 1
            frame.intensities[last] = .intensity
            frame.coherences[last]  = .coherence
            frame.phases[last]      = .phase
            frame.offsets[last]     = .offset
            frame.envelopes         += 1
        }

        frame.isPresent = true
    }

    private mtd readExtension(reader: *BitReader, phaseBands: u64) fail
    {
        const PhaseData = 0_u32
        var size = reader.get(4)
        if size == 15
        {
            size += reader.get(8)
        }

        let end = cast(s64, reader.left()) - 8 * size
        while cast(s64, reader.left()) - end > 7 and not reader.overrun
        {
            if reader.get(2) != PhaseData
            {
                break
            }

            if reader.get1()
            {
                .frame.hasPhases = true
                for index in .frame.envelopes
                {
                    try readValues(reader, ref .phase, phaseBands, 6, 0, 0, -1)
                    try readValues(reader, ref .offset, phaseBands, 8, 0, 0, -1)
                    .frame.phases[index]  = .phase
                    .frame.offsets[index] = .offset
                }
            }

            discard reader.get1()
        }

        let unread = cast(s64, reader.left()) - end
        if unread < 0
        {
            fail InvalidFormatError{"AAC parametric stereo extension is truncated"}
        }

        for unread
        {
            discard reader.get1()
        }
    }

    // Reads one envelope of one parameter over the values of the envelope before.
    //
    // Phases, which have no range, wrap instead.
    private func readValues(reader: *BitReader, values: *PsValues, count, tree: u64, bias, lowest, highest: s32) fail
    {
        let isTimeCoded = reader.get1()
        let codes       = ref g_PsTrees[tree + isTimeCoded]
        var level       = 0_s32
        for band in count
        {
            let symbol = codes.decode(reader)
            if symbol < 0
            {
                fail InvalidFormatError{"AAC parametric stereo code is invalid"}
            }

            level = (isTimeCoded ? (deref values)[band] : level) + symbol - bias
            level = lowest > highest ? level & 7 : Math.clamp(level, lowest, highest)
            (deref values)[band] = level
        }

        // A header can leave fewer bands than before.
        for band in count until (deref values).count
        {
            (deref values)[band] = 0
        }
    }

    // Splits `left`, the bands of the coded channel, into the two channels it stands for.
    //
    // `left` also holds the lowest bands of the columns that follow the access unit. Bands from
    // `bandEnd` are silent.
    mtd process(left, right: *QmfGrid, slots: u64, bandEnd: s32)
    {
        if not .hasConfig
        {
            Memory.copy(right, left, #sizeof(QmfGrid))
            return
        }

        let layout = .config.usesFineLayout() ? 1_u64 : 0
        if layout != .layout
        {
            .switchLayout(layout)
        }

        let tables = ref g_PsLayouts[layout]
        var signal: HybridRows!{LongDelay}
        var copy:   HybridRows!{0}
        .split(tables, left, ref signal, slots)
        .decorrelate(tables, ref signal, ref copy, slots, bandEnd)
        .mix(tables, ref signal, ref copy, cast(s32, slots))
        join(tables, ref signal.re[LongDelay, 0], ref signal.im[LongDelay, 0], left, slots)
        join(tables, ref copy.re[0, 0], ref copy.im[0, 0], right, slots)
    }

    private mtd switchLayout(layout: u64)
    {
        let previous = .mixes
        for band in g_PsLayouts[layout].bands
        {
            for part in 4
            {
                var re, im: f32
                var count = 0_f32
                for index in layout ? 2_u64 : 4
                {
                    let source = layout ? PsSpread[band, index] : PsGather[band, index]
                    if source >= 0
                    {
                        re    += previous[source].re[part]
                        im    += previous[source].im[part]
                        count += 1
                    }
                }

                .mixes[band].re[part] = re / count
                .mixes[band].im[part] = im / count
            }
        }

        .layout = layout
        Memory.clear(ref .phases, #sizeof(.phases))
        Memory.clear(ref .offsets, #sizeof(.offsets))
        Memory.clear(ref .delayRe, #sizeof(.delayRe))
        Memory.clear(ref .delayIm, #sizeof(.delayIm))
        Memory.clear(ref .allpassRe, #sizeof(.allpassRe))
        Memory.clear(ref .allpassIm, #sizeof(.allpassIm))
        Memory.clear(ref .peaks, #sizeof(.peaks))
        Memory.clear(ref .energies, #sizeof(.energies))
        Memory.clear(ref .excesses, #sizeof(.excesses))
    }

    // Splits the lowest bands further, clause 8.6.4.3.
    private mtd split(tables: *const PsLayout, input: *const QmfGrid, output: *HybridRows!{LongDelay}, slots: u64)
    {
        var lineRe, lineIm: [PsSplitBands, 2 * FilterReach + QmfSlots] f32
        for band in PsSplitBands
        {
            Memory.copy(ref lineRe[band, 0], ref .tailRe[band, 0], FilterReach * #sizeof(f32))
            Memory.copy(ref lineIm[band, 0], ref .tailIm[band, 0], FilterReach * #sizeof(f32))
            for slot in slots + FilterReach
            {
                lineRe[band, FilterReach + slot] = input.re[slot, band]
                lineIm[band, FilterReach + slot] = input.im[slot, band]
            }

            Memory.copy(ref .tailRe[band, 0], ref lineRe[band, slots], FilterReach * #sizeof(f32))
            Memory.copy(ref .tailIm[band, 0], ref lineIm[band, slots], FilterReach * #sizeof(f32))
        }

        for target in tables.subbands
        {
            let source = tables.sources[target]
            for group in (slots + 3) / 4
            {
                var re, im: Simd.F32x4
                for tap in FilterTaps
                {
                    let at       = 4 * group + cast(u64, FilterTaps - 1 - tap)
                    let inRe     = Simd.load(ref lineRe[source, at])
                    let inIm     = Simd.load(ref lineIm[source, at])
                    let filterRe = Simd.splat(tables.filterRe[target, tap])
                    let filterIm = Simd.splat(tables.filterIm[target, tap])
                    re += filterRe * inRe - filterIm * inIm
                    im += filterRe * inIm + filterIm * inRe
                }

                for lane in 4
                {
                    output.re[LongDelay + 4 * group + lane, target] = re[lane]
                    output.im[LongDelay + 4 * group + lane, target] = im[lane]
                }
            }
        }

        let rest = (64 - tables.splitBands) * #sizeof(f32)
        for slot in slots
        {
            Memory.copy(ref output.re[LongDelay + slot, tables.subbands], ref input.re[slot, tables.splitBands], rest)
            Memory.copy(ref output.im[LongDelay + slot, tables.subbands], ref input.im[slot, tables.splitBands], rest)
        }
    }

    // Derives a copy of the signal that sounds alike and does not correlate with it, clause 8.6.4.5.
    private mtd decorrelate(tables: *const PsLayout, signal: *HybridRows!{LongDelay}, copy: *HybridRows!{0}, slots: u64, bandEnd: s32)
    {
        const PeakDecay = 0.76592833836465_f32
        const Smoothing = 0.25_f32
        const Threshold = 1.5_f32

        // The delays of silent bands forget what a wider range left there.
        for band in bandEnd - tables.splitBands + tables.subbands until tables.hybridBands
        {
            for row in LongDelay
            {
                .delayRe[row, band] = 0
                .delayIm[row, band] = 0
            }

            for stage in AllpassStages where band < tables.allpassBands
            {
                for row in MaxAllpassLag
                {
                    .allpassRe[stage, row, band] = 0
                    .allpassIm[stage, row, band] = 0
                }
            }
        }

        Memory.copy(ref signal.re[0, 0], ref .delayRe[0, 0], #sizeof(.delayRe))
        Memory.copy(ref signal.im[0, 0], ref .delayIm[0, 0], #sizeof(.delayIm))
        Memory.copy(ref .delayRe[0, 0], ref signal.re[slots, 0], #sizeof(.delayRe))
        Memory.copy(ref .delayIm[0, 0], ref signal.im[slots, 0], #sizeof(.delayIm))

        var lineRe, lineIm: [AllpassStages, MaxAllpassLag + QmfSlots, AllpassWidth] f32
        for stage in AllpassStages
        {
            Memory.copy(ref lineRe[stage, 0, 0], ref .allpassRe[stage, 0, 0], #sizeof(.allpassRe) / AllpassStages)
            Memory.copy(ref lineIm[stage, 0, 0], ref .allpassIm[stage, 0, 0], #sizeof(.allpassIm) / AllpassStages)
        }

        let allpassGroups = (tables.allpassBands + 3) / 4
        for slot in cast(s32, slots)
        {
            let row = LongDelay + slot

            // Transients would smear in the copy, so a falling energy ducks it.
            var power: [MaxPsBands] f32
            for band in tables.hybridBands
            {
                let re = signal.re[row, band]
                let im = signal.im[row, band]
                power[tables.map[band]] += re * re + im * im
            }

            var duck: [MaxPsBands] f32
            for band in tables.bands
            {
                .peaks[band]    = Math.max(PeakDecay * .peaks[band], power[band])
                .energies[band] += Smoothing * (power[band] - .energies[band])
                .excesses[band] += Smoothing * (.peaks[band] - power[band] - .excesses[band])
                let excess = Threshold * .excesses[band]
                duck[band] = excess > .energies[band] ? .energies[band] / excess : 1.0
            }

            for group in allpassGroups
            {
                let at      = 4 * group
                let inRe    = Simd.load(ref signal.re[row - 2, at])
                let inIm    = Simd.load(ref signal.im[row - 2, at])
                let phaseRe = Simd.load(ref tables.phaseRe[at])
                let phaseIm = Simd.load(ref tables.phaseIm[at])
                var re      = inRe * phaseRe - inIm * phaseIm
                var im      = inRe * phaseIm + inIm * phaseRe
                for stage in AllpassStages
                {
                    let past    = MaxAllpassLag + slot - AllpassLags[stage]
                    let pastRe  = Simd.load(ref lineRe[stage, past, at])
                    let pastIm  = Simd.load(ref lineIm[stage, past, at])
                    let stageRe = Simd.load(ref tables.stageRe[stage, at])
                    let stageIm = Simd.load(ref tables.stageIm[stage, at])
                    let gain    = Simd.load(ref tables.stageGain[stage, at])
                    let turnRe  = pastRe * stageRe - pastIm * stageIm
                    let turnIm  = pastRe * stageIm + pastIm * stageRe
                    let nextRe  = re + gain * turnRe
                    let nextIm  = im + gain * turnIm
                    Simd.store(ref lineRe[stage, MaxAllpassLag + slot, at], nextRe)
                    Simd.store(ref lineIm[stage, MaxAllpassLag + slot, at], nextIm)
                    re = turnRe - gain * nextRe
                    im = turnIm - gain * nextIm
                }

                Simd.store(ref copy.re[slot, at], re)
                Simd.store(ref copy.im[slot, at], im)
            }

            for band in tables.allpassBands until tables.hybridBands
            {
                let past = row - (band < tables.longDelayEnd ? cast(s32, LongDelay) : 1)
                copy.re[slot, band] = signal.re[past, band]
                copy.im[slot, band] = signal.im[past, band]
            }

            for band in tables.hybridBands
            {
                copy.re[slot, band] *= duck[tables.map[band]]
                copy.im[slot, band] *= duck[tables.map[band]]
            }
        }

        for stage in AllpassStages
        {
            Memory.copy(ref .allpassRe[stage, 0, 0], ref lineRe[stage, slots, 0], #sizeof(.allpassRe) / AllpassStages)
            Memory.copy(ref .allpassIm[stage, 0, 0], ref lineIm[stage, slots, 0], #sizeof(.allpassIm) / AllpassStages)
        }
    }

    // Mixes the signal and its copy into the two channels, clause 8.6.4.6. The left channel takes
    // the place of the signal, and the right one that of the copy.
    private mtd mix(tables: *const PsLayout, signal: *HybridRows!{LongDelay}, copy: *HybridRows!{0}, slots: s32)
    {
        // Goes from one mix to the next over the columns of an envelope.
        func run(tables: *const PsLayout, signal: *HybridRows!{LongDelay}, copy: *HybridRows!{0}, before, after: *const ([MaxPsBands] PsMix), first, end: s32)
        {
            if first >= end
            {
                return
            }

            var re, im, stepRe, stepIm: [4, HybridWidth] f32
            for band in tables.hybridBands
            {
                let source = ref (deref before)[tables.map[band]]
                let target = ref (deref after)[tables.map[band]]
                let sign   = band >= tables.firstMirrored and band < tables.endMirrored ? -1.0_f32 : 1.0
                for part in 4
                {
                    re[part, band]     = source.re[part]
                    im[part, band]     = source.im[part] * sign
                    stepRe[part, band] = (target.re[part] - source.re[part]) / (end - first)
                    stepIm[part, band] = (target.im[part] - source.im[part]) / (end - first) * sign
                }
            }

            for slot in first until end
            {
                let row = LongDelay + slot
                for group in (tables.hybridBands + 3) / 4
                {
                    let at = 4 * group
                    var gainRe, gainIm: [4] Simd.F32x4
                    for part in 4
                    {
                        gainRe[part] = Simd.load(ref re[part, at]) + Simd.load(ref stepRe[part, at])
                        gainIm[part] = Simd.load(ref im[part, at]) + Simd.load(ref stepIm[part, at])
                        Simd.store(ref re[part, at], gainRe[part])
                        Simd.store(ref im[part, at], gainIm[part])
                    }

                    let signalRe = Simd.load(ref signal.re[row, at])
                    let signalIm = Simd.load(ref signal.im[row, at])
                    let copyRe   = Simd.load(ref copy.re[slot, at])
                    let copyIm   = Simd.load(ref copy.im[slot, at])
                    Simd.store(ref signal.re[row, at], gainRe[0] * signalRe - gainIm[0] * signalIm + gainRe[2] * copyRe - gainIm[2] * copyIm)
                    Simd.store(ref signal.im[row, at], gainRe[0] * signalIm + gainIm[0] * signalRe + gainRe[2] * copyIm + gainIm[2] * copyRe)
                    Simd.store(ref copy.re[slot, at], gainRe[1] * signalRe - gainIm[1] * signalIm + gainRe[3] * copyRe - gainIm[3] * copyIm)
                    Simd.store(ref copy.im[slot, at], gainRe[1] * signalIm + gainIm[1] * signalRe + gainRe[3] * copyIm + gainIm[3] * copyRe)
                }
            }
        }

        var column = 0_s32
        for envelope in .frame.isPresent ? .frame.envelopes : 0
        {
            let previous = .mixes
            .computeMixes(tables, envelope)
            let end = .frame.borders[envelope] + 1
            if end <= column
            {
                continue
            }

            run(tables, signal, copy, ref previous, ref .mixes, column, end)
            column = end
        }

        run(tables, signal, copy, ref .mixes, ref .mixes, column, slots)
    }

    // Turns the parameters of one envelope into the mix of every parameter band.
    private mtd computeMixes(tables: *const PsLayout, envelope: s32)
    {
        // Returns the direction of three phases in steps of 45 degrees, the last one counting most.
        func smooth(oldest, previous, current: s32)->f64
        {
            const Step = Math.ConstF64.PiBy4
            let re = 0.25 * Math.cos(oldest * Step) + 0.5 * Math.cos(previous * Step) + Math.cos(current * Step)
            let im = 0.25 * Math.sin(oldest * Step) + 0.5 * Math.sin(previous * Step) + Math.sin(current * Step)
            return Math.atan2(im, re)
        }

        // Gives every band of the layout its value, from 10, 20 or 34 of them.
        func spread(values: *const PsValues, mode: u32, bands: s32)->PsValues
        {
            var result = deref values
            if mode == 0
            {
                for band in 20
                {
                    result[band] = (deref values)[band / 2]
                }
            }

            if mode == 2 or bands == 20
            {
                return result
            }

            let source = result
            for band in MaxPsBands
            {
                let second = PsSpread[band, 1]
                result[band] = source[PsSpread[band, 0]]
                if second >= 0
                {
                    result[band] = (result[band] + source[second]) / 2
                }
            }

            return result
        }

        const Levels:     [15] f64 = [-25, -18, -14, -10, -7, -4, -2, 0, 2, 4, 7, 10, 14, 18, 25]
        const FineLevels: [31] f64 = [-50, -45, -40, -35, -30, -25, -22, -19, -16, -13, -10, -8, -6, -4, -2, 0, 2, 4, 6, 8, 10, 13, 16, 19, 22, 25,
                                      30, 35, 40, 45, 50]
        const Correlations: [8] f64 = [1, 0.937, 0.84118, 0.60092, 0.36764, 0, -0.589, -1]

        let isFine      = .config.intensityMode >= 3
        let mode        = .config.intensityMode % 3
        let intensities = spread(ref .frame.intensities[envelope], mode, tables.bands)
        let coherences  = spread(ref .frame.coherences[envelope], .config.coherenceMode % 3, tables.bands)
        for band in tables.bands
        {
            let level = isFine ? FineLevels[intensities[band] + 15] : Levels[intensities[band] + 7]
            let ratio = Math.pow(10.0, level / 20.0)
            let rho   = Correlations[coherences[band]]
            let gains = .config.coherenceMode >= 3 ? rotateByEnergy(ratio, rho) : rotateByAngle(ratio, rho)
            for part in 4
            {
                .mixes[band].re[part] = cast(f32, gains[part])
                .mixes[band].im[part] = 0
            }
        }

        if not .frame.hasPhases
        {
            return
        }

        let phases  = spread(ref .frame.phases[envelope], mode, tables.bands)
        let offsets = spread(ref .frame.offsets[envelope], mode, tables.bands)
        for band in tables.bands
        {
            let offset = smooth(.offsets[0][band], .offsets[1][band], offsets[band])
            let phase  = offset - smooth(.phases[0][band], .phases[1][band], phases[band])
            for part in 4
            {
                let angle = part & 1 ? phase : offset
                let gain  = cast(f64, .mixes[band].re[part])
                .mixes[band].re[part] = cast(f32, gain * Math.cos(angle))
                .mixes[band].im[part] = cast(f32, gain * Math.sin(angle))
            }
        }

        .phases[0]  = .phases[1]
        .phases[1]  = phases
        .offsets[0] = .offsets[1]
        .offsets[1] = offsets
    }

    private func rotateByAngle(ratio, rho: f64)->[4] f64
    {
        let right = Math.sqrt(2.0 / (1.0 + ratio * ratio))
        let left  = right * ratio
        let alpha = 0.5 * Math.acos(rho)
        let beta  = alpha * (right - left) / Math.sqrt(2.0_f64)
        return [left * Math.cos(alpha + beta), right * Math.cos(beta - alpha), left * Math.sin(alpha + beta), right * Math.sin(beta - alpha)]
    }

    private func rotateByEnergy(ratio, correlation: f64)->[4] f64
    {
        let rho   = Math.max(correlation, 0.05)
        var alpha = Math.ConstF64.PiBy4
        if ratio != 1
        {
            alpha = 0.5 * Math.atan(2 * ratio * rho / (ratio * ratio - 1))
            if alpha < 0
            {
                alpha += Math.ConstF64.PiBy2
            }
        }

        let total = ratio + 1 / ratio
        let share = Math.sqrt(1 + (4 * rho * rho - 4) / (total * total))
        let gamma = Math.atan(Math.sqrt(Math.max((1 - share) / (1 + share), 0.0)))
        let scale = Math.sqrt(2.0_f64)
        return [scale * Math.cos(alpha) * Math.cos(gamma), scale * Math.sin(alpha) * Math.cos(gamma),
                -scale * Math.sin(alpha) * Math.sin(gamma), scale * Math.cos(alpha) * Math.sin(gamma)]
    }

    // Adds the split bands back together.
    private func join(tables: *const PsLayout, re, im: [*] const f32, output: *QmfGrid, slots: u64)
    {
        let rest = (64 - tables.splitBands) * #sizeof(f32)
        for slot in slots
        {
            let rowRe = re + slot * HybridWidth
            let rowIm = im + slot * HybridWidth
            for band in tables.splitBands
            {
                output.re[slot, band] = 0
                output.im[slot, band] = 0
            }

            for band in tables.subbands
            {
                output.re[slot, tables.sources[band]] += rowRe[band]
                output.im[slot, tables.sources[band]] += rowIm[band]
            }

            Memory.copy(ref output.re[slot, tables.splitBands], rowRe + tables.subbands, rest)
            Memory.copy(ref output.im[slot, tables.splitBands], rowIm + tables.subbands, rest)
        }
    }
}

// Which of 20 parameter bands each of 34 averages, and the reverse. Negative entries are unused.
private const PsSpread: [34, 2] s8 = [
    [0, -1], [0, 1], [1, -1], [2, -1], [2, 3], [3, -1], [4, -1], [4, -1], [5, -1], [5, -1], [6, -1], [7, -1],
    [8, -1], [8, -1], [9, -1], [9, -1], [10, -1], [11, -1], [12, -1], [13, -1], [14, -1], [14, -1], [15, -1],
    [15, -1], [16, -1], [16, -1], [17, -1], [17, -1], [18, -1], [18, -1], [18, -1], [18, -1], [19, -1], [19, -1]]
private const PsGather: [20, 4] s8 = [
    [0, 0, 1, -1], [1, 2, 2, -1], [3, 3, 4, -1], [4, 5, 5, -1], [6, 7, -1, -1], [8, 9, -1, -1], [10, -1, -1, -1],
    [11, -1, -1, -1], [12, 13, -1, -1], [14, 15, -1, -1], [16, -1, -1, -1], [17, -1, -1, -1], [18, -1, -1, -1],
    [19, -1, -1, -1], [20, 21, -1, -1], [22, 23, -1, -1], [24, 25, -1, -1], [26, 27, -1, -1], [28, 29, 30, 31],
    [32, 33, -1, -1]]
