//! Format: The prediction tools of the AAC Main and AAC LTP object types.
//! Supported: Backward-adaptive prediction, clause 4.6.6 of ISO/IEC 14496-3, and long-term prediction, clause 4.6.7, of 1024-sample frames.
//! Not supported: Long-term prediction of short windows, 960-sample frames, and low-delay frames.
//! Role: This file reads what a channel says about its prediction, and keeps the memory both tools predict from.
//
#global namespace Aac
#global internal

using Core, Core.Errors

private const PredictorCount        = 672_u64     // Lines below the last predicted band, at any rate.
private const ResetGroups           = 30_u32
private const MaxLongTermBands      = 40_u32
private const MaxPredictedBands     = 41_u64
private const LongTermHistoryFrames = 2 * FrameSamples

// Bands that AAC Main predicts at each rate, table 4.147.
private const PredictedBands: [12] u32 = [33, 33, 38, 40, 40, 40, 41, 41, 37, 37, 37, 34]

// Gains of long-term prediction, table 4.151.
private const LongTermGains: [8] f32 = [0.570829, 0.696616, 0.813004, 0.911304, 0.984900, 1.067894, 1.194601, 1.369533]

// What an access unit says about the prediction of one channel.
struct PredictionData
{
    isPresent:  bool
    resetGroup: u32     // Group of predictors to start again, from one, or zero.
    lag:        s32
    gain:       f32
    isUsed:     [MaxPredictedBands] bool     // One for each scalefactor band.
}

impl PredictionData
{
    // Reads the side information of AAC Main, table 4.6.
    func readMain(reader: *BitReader, rateIndex, maxSfb: s32)->PredictionData fail
    {
        var result = PredictionData{isPresent: true}
        if reader.get1()
        {
            result.resetGroup = reader.get(5)
            if not result.resetGroup or result.resetGroup > ResetGroups
            {
                fail InvalidFormatError{"AAC prediction resets a group that does not exist"}
            }
        }

        for band in Math.min(cast(u32, maxSfb), PredictedBands[rateIndex])
        {
            result.isUsed[band] = reader.get1() != 0
        }

        return result
    }

    // Reads the side information of long-term prediction, table 4.55, after the bit that announces it.
    func readLongTerm(reader: *BitReader, maxSfb: s32)->PredictionData
    {
        var result = PredictionData{isPresent: true}
        result.lag  = cast(s32, reader.get(11))
        result.gain = LongTermGains[reader.get(3)]
        for band in Math.min(cast(u32, maxSfb), MaxLongTermBands)
        {
            result.isUsed[band] = reader.get1() != 0
        }

        return result
    }
}

// The backward-adaptive predictor of one line: a lattice of two stages.
private struct LinePredictor
{
    delay:       [2] f32
    correlation: [2] f32
    variance:    [2] f32 = [1.0, 1.0]
}

// The predictors of one channel of AAC Main.
struct MainPredictor
{
    lines: [PredictorCount] LinePredictor
}

impl MainPredictor
{
    // Adds the prediction to the bands that use it, and adapts every predictor to the result.
    //
    // `books` tells the bands that hold noise, which has nothing to predict.
    mtd process(data: *const PredictionData, ics: *const Ics, rateIndex: s32, books: [*] const s32, spectrum: [*] f32)
    {
        if ics.windowSequence == 2
        {
            deref me = {}
            return
        }

        let offsets = swbLong(rateIndex)
        for band in PredictedBands[rateIndex]
        {
            let isCoded = cast(s32, band) < ics.maxSfb
            let isNoise = isCoded and books[band] == NoiseBook
            let isUsed  = data.isPresent and isCoded and data.isUsed[band]
            for line in offsets[band] until offsets[band + 1]
            {
                if isNoise
                {
                    .lines[line] = {}
                }
                else
                {
                    spectrum[line] = .lines[line].predict(spectrum[line], isUsed)
                }
            }
        }

        if data.isPresent and data.resetGroup
        {
            var line = cast(u64, data.resetGroup - 1)
            while line < PredictorCount
            {
                .lines[line] = {}
                line         += ResetGroups
            }
        }
    }
}

private impl LinePredictor
{
    // Returns the reconstructed line, whose prediction is added when `isUsed`.
    //
    // The state keeps the upper 16 bits of each value, as the encoder does: any other rounding would
    // drift away from it.
    #[Swag.Inline]
    mtd predict(coded: f32, isUsed: bool)->f32
    {
        const Attenuation = 0.953125_f32
        const Adaptation  = 0.90625_f32
        let first    = .correlation[0] * inverseVariance(.variance[0])
        let second   = .correlation[1] * inverseVariance(.variance[1])
        let estimate = first * .delay[0]
        let result   = isUsed ? coded + roundUpper(estimate + second * .delay[1]) : coded
        let residual = result - estimate
        let delay    = .delay
        .correlation[0] = cutUpper(Adaptation * .correlation[0] + delay[0] * result)
        .correlation[1] = cutUpper(Adaptation * .correlation[1] + delay[1] * residual)
        .variance[0]    = cutUpper(Adaptation * .variance[0] + 0.5 * (delay[0] * delay[0] + result * result))
        .variance[1]    = cutUpper(Adaptation * .variance[1] + 0.5 * (delay[1] * delay[1] + residual * residual))
        .delay[0]       = cutUpper(Attenuation * result)
        .delay[1]       = cutUpper(Attenuation * (delay[0] - first * result))
        return result
    }
}

// Keeps the upper 16 bits of a value.
#[Swag.Inline]
private func cutUpper(value: f32)->f32 => cast #bit(f32, cast #bit(u32, value) & 0xFFFF_0000)

// Rounds a value to its upper 16 bits, a half away from zero.
#[Swag.Inline]
private func roundUpper(value: f32)->f32 => cast #bit(f32, (cast #bit(u32, value) + 0x8000) & 0xFFFF_0000)

// Returns the attenuation of the predictor over a variance, rounded to 16 bits, a half to even.
//
// The standard reads the inverse of the exponent in a table, which is zero for a variance below two.
#[Swag.Inline]
private func inverseVariance(variance: f32)->f32
{
    if variance < 2
    {
        return 0
    }

    let bits = cast #bit(u32, 0.953125_f32 / variance)
    return cast #bit(f32, (bits + 0x7FFF + ((bits >> 16) & 1)) & 0xFFFF_0000)
}

// The sound that long-term prediction repeats, for one channel.
struct LongTermPredictor
{
    history: [LongTermHistoryFrames] f32     // The last samples decoded.
}

impl LongTermPredictor
{
    // Writes the sound to transform, before its window: the one `lag` samples earlier, at the gain of `data`.
    //
    // `overlap` is the end of the previous frame, windowed but without the start of this one. Nothing
    // is known after it.
    mtd const estimate(data: *const PredictionData, overlap: [*] const f32, output: [*] f32)
    {
        const HistoryFrames = cast(s32, LongTermHistoryFrames)
        let known = Math.min(FrameSamples + data.lag, 2 * FrameSamples)
        for index in known
        {
            let source = index - data.lag
            output[index] = data.gain * (source < 0 ? .history[HistoryFrames + source] : overlap[source])
        }

        for index in known until 2 * FrameSamples
        {
            output[index] = 0
        }
    }

    // Remembers one more frame.
    mtd add(samples: [*] const f32)
    {
        const Kept = LongTermHistoryFrames - FrameSamples
        Memory.copy(ref .history[0], ref .history[FrameSamples], Kept * #sizeof(f32))
        Memory.copy(ref .history[Kept], samples, FrameSamples * #sizeof(f32))
    }
}
