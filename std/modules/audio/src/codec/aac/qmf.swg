//! Format: Complex quadrature mirror filterbanks of MPEG-4 spectral band replication.
//! Supported: The 32-band analysis bank and the 64-band and 32-band synthesis banks of ISO/IEC 14496-3 clause 4.6.18.4.
//! Not supported: The real-valued banks of the low-power decoder.
//! Role: This file owns the filterbank state and the modulation tables it reads.
//
#global #[Swag.StrictSafety]
#global namespace Aac
#global internal

using Core, Core.Math

const QmfSlots   = 32     // Most columns one access unit fills: each holds one sample of every band.
const QmfHistory = 8      // Columns kept from the access unit before.
const QmfColumns = QmfHistory + QmfSlots
const QmfStride  = 68     // Bands of a stored column, padded for whole vectors that start at any band.

private const AnalysisBands = 32
private const AnalysisTail  = 288
private const SynthesisTail = 9 * 128
private const WindowTaps    = 5

// The columns of one access unit and those before it, as complex band samples.
struct QmfGrid
{
    re: [QmfColumns, QmfStride] f32
    im: [QmfColumns, QmfStride] f32
}

impl QmfGrid
{
    mtd clear()
    {
        Slice.clear(Slice.asMutableBytes(.re))
        Slice.clear(Slice.asMutableBytes(.im))
    }
}

// Cosines and sines of `π / bands · (band + 1/2) · sample`, for half the bands: the other half
// mirrors it, with a sign that alternates with the sample.
private struct QmfModulation!{Bands: u64}
{
    cos:      [Bands + 1, Bands / 2] f32
    sin:      [Bands + 1, Bands / 2] f32
    phaseCos: [Bands] f32
    phaseSin: [Bands] f32
}

private impl QmfModulation
{
    // Both synthesis banks and the analysis bank differ by a phase per band only.
    mtd init(phaseStep, gain: f64)
    {
        for sample in Bands + 1
        {
            for band in Bands / 2
            {
                let angle = Math.ConstF64.Pi / Bands * (cast(f64, band) + 0.5) * cast(f64, sample)
                .cos[sample, band] = cast(f32, Math.cos(angle))
                .sin[sample, band] = cast(f32, Math.sin(angle))
            }
        }

        for band in Bands
        {
            let angle = phaseStep * (cast(f64, band) + 0.5)
            .phaseCos[band] = cast(f32, gain * Math.cos(angle))
            .phaseSin[band] = cast(f32, gain * Math.sin(angle))
        }
    }
}

private var g_AnalysisModulation:    QmfModulation!{32}
private var g_SynthesisModulation:   QmfModulation!{64}
private var g_DownsampledModulation: QmfModulation!{32}
private var g_HalfWindow:            [320] f32     // Every second value of the prototype window.

#init
{
    g_AnalysisModulation.init(-Math.ConstF64.Pi / 128, 2)
    g_SynthesisModulation.init(-255 * Math.ConstF64.Pi / 128, 1.0 / 64)
    g_DownsampledModulation.init(-255 * Math.ConstF64.Pi / 128, 1.0 / 64)
    for index in g_HalfWindow.count
    {
        g_HalfWindow[index] = SbrWindow[2 * index]
    }
}

#[Swag.Inline]
private func dotRow(values, row: [..] const f32, count: u64)->f32
{
    var total = Simd.splat(0.0_f32)
    for group in count / 4
    {
        total += Slice.loadAt!{Simd.F32x4}(values, 4 * group) * Slice.loadAt!{Simd.F32x4}(row, 4 * group)
    }

    return Simd.sum(total)
}

// Splits the samples of a channel into 32 bands.
struct AnalysisBank
{
    tail: [AnalysisTail] f32     // Last samples of the access unit before.
}

impl AnalysisBank
{
    // Writes one column of `output` for every 32 samples of `samples`, from column `firstColumn`.
    mtd process(samples: [..] const f32, output: *QmfGrid, firstColumn: u64)
    {
        var line: [AnalysisTail + QmfSlots * AnalysisBands] f32
        Slice.copy(line[until AnalysisTail], .tail)
        Slice.copy(line[AnalysisTail until AnalysisTail + samples.count], samples)
        for slot in samples.count / AnalysisBands
        {
            // The newest sample is at `end - 1`, and the window runs back in time from it.
            let end = AnalysisTail + AnalysisBands * (slot + 1)
            var folded: [64] f32
            for index in cast(u32, folded.count)
            {
                var total = 0_f32
                for tap in WindowTaps
                {
                    let offset = index + 64 * cast(u64, tap)
                    total += line[end - 1 - offset] * g_HalfWindow[offset]
                }

                folded[index] = total
            }

            modulate(ref folded, output.re[firstColumn + slot], output.im[firstColumn + slot])
        }

        Slice.copy(.tail, line[samples.count until samples.count + AnalysisTail])
    }

    private func modulate(folded: *const ([64] f32), re, im: [..] f32)
    {
        #[Swag.Inline]
        func rotate(re, im: [..] f32, band: u64, cos, sin: f32)
        {
            let phaseCos = g_AnalysisModulation.phaseCos[band]
            let phaseSin = g_AnalysisModulation.phaseSin[band]
            re[band] = cos * phaseCos - sin * phaseSin
            im[band] = cos * phaseSin + sin * phaseCos
        }

        const Half = AnalysisBands / 2
        let tables = ref g_AnalysisModulation

        // Samples `n` and `64 - n` share their cosine up to its sign, and their sine.
        var even, odd: [2, Half] f32
        for sample in AnalysisBands + 1
        {
            let first  = (deref folded)[sample]
            let mirror = sample ? (deref folded)[64 - sample] : 0.0
            let isEdge = sample == AnalysisBands
            let real   = Simd.splat(isEdge ? 0.0 : first - mirror)
            let imag   = Simd.splat(isEdge ? first : first + mirror)
            let sums   = sample & 1 ? odd[to] : even[to]
            for group in Half / 4
            {
                let at  = 4 * group
                let cos = sums[0][at to]
                let sin = sums[1][at to]
                Slice.storeAt(cos, 0, Slice.loadAt!{Simd.F32x4}(cos, 0) + real * Slice.loadAt!{Simd.F32x4}(tables.cos[sample], at))
                Slice.storeAt(sin, 0, Slice.loadAt!{Simd.F32x4}(sin, 0) + imag * Slice.loadAt!{Simd.F32x4}(tables.sin[sample], at))
            }
        }

        for band in Half
        {
            let mirror = AnalysisBands - 1 - band
            rotate(re, im, band, even[0, band] + odd[0, band], odd[1, band] + even[1, band])
            rotate(re, im, mirror, even[0, band] - odd[0, band], odd[1, band] - even[1, band])
        }
    }
}

// Rebuilds the samples of a channel from its bands.
struct SynthesisBank
{
    tail: [SynthesisTail] f32     // Modulated columns the window still covers, newest first.
}

impl SynthesisBank
{
    // Writes `Bands` samples for each of the first `slots` columns of `input`.
    mtd process!{Bands: u64}(input: *const QmfGrid, slots: u64, output: [..] f32)
    {
        const Step = 2 * Bands
        const Tail = 9 * Step
        var line: [Tail + QmfSlots * Step] f32
        Slice.copy(line[slots * Step until slots * Step + Tail], .tail[until Tail])
        for slot in slots
        {
            // Columns go down in memory, so the window reads from the newest to the oldest.
            let newest = line[(slots - 1 - slot) * Step to]
            modulate!{Bands}(input.re[slot], input.im[slot], newest)

            let samples = output[slot * Bands to]
            let window  = Bands == 64 ? SbrWindow[to] : g_HalfWindow[to]
            for group in Bands / 4
            {
                let at    = 4 * group
                var total = Simd.splat(0.0_f32)
                for tap in WindowTaps
                {
                    let column = newest[cast(u64, 2 * tap) * Step + at to]
                    let weight = window[cast(u64, tap) * Step + at to]
                    total += Slice.loadAt!{Simd.F32x4}(column, 0) * Slice.loadAt!{Simd.F32x4}(weight, 0)
                    total += Slice.loadAt!{Simd.F32x4}(column, 3 * Bands) * Slice.loadAt!{Simd.F32x4}(weight, Bands)
                }

                Slice.storeAt(samples, at, total)
            }
        }

        Slice.copy(.tail[until Tail], line[until Tail])
    }

    private func modulate!{Bands: u64}(re, im: [..] const f32, output: [..] f32)
    {
        const Half = Bands / 2
        #static if Bands == 64
        {
            let tables = ref g_SynthesisModulation
        }
        else
        {
            let tables = ref g_DownsampledModulation
        }

        // Fold the bands onto the half the tables hold, once for even samples and once for odd ones.
        var evenCos, evenSin, oddCos, oddSin: [Half] f32
        for band in Half
        {
            let mirror     = Bands - 1 - band
            let real       = re[band] * tables.phaseCos[band] - im[band] * tables.phaseSin[band]
            let imag       = re[band] * tables.phaseSin[band] + im[band] * tables.phaseCos[band]
            let mirrorReal = re[mirror] * tables.phaseCos[mirror] - im[mirror] * tables.phaseSin[mirror]
            let mirrorImag = re[mirror] * tables.phaseSin[mirror] + im[mirror] * tables.phaseCos[mirror]
            evenCos[band] = real + mirrorReal
            oddCos[band]  = real - mirrorReal
            evenSin[band] = imag - mirrorImag
            oddSin[band]  = imag + mirrorImag
        }

        for sample in Bands + 1
        {
            let isOdd = (sample & 1) != 0
            let cos   = dotRow(isOdd ? oddCos[to] : evenCos[to], tables.cos[sample], Half)
            let sin   = dotRow(isOdd ? oddSin[to] : evenSin[to], tables.sin[sample], Half)
            if sample < Bands
            {
                output[sample] = cos - sin
            }

            if sample
            {
                output[2 * Bands - sample] = -cos - sin
            }
        }
    }
}
