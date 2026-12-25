//! Format: The 960-sample frames of MPEG-4 AAC, ISO/IEC 14496-3 clause 4.6.11.
//! Supported: The bands, the windows and the transforms of 960-sample blocks and of eight 120-sample ones.
//! Not supported: The band replication of HE-AAC.
//! Role: This file owns what the shorter frames of digital radio change to the decoder.
//
#global namespace Aac
#global internal

using Core, Core.Math

const ShortFrameSamples         = 960
private const ShortBlockSamples = ShortFrameSamples / 8

// An inverse transform of a block whose length is not a power of two.
private struct ShortFrameImdct
{
    fft:    CompositeFft
    cosine: Array!{f32}
    sine:   Array!{f32}
}

private impl ShortFrameImdct
{
    // Prepares the transform of `lines` lines to twice as many samples.
    func create(lines: u32)->ShortFrameImdct
    {
        var result: #returntype
        let points = lines / 2
        result.fft = CompositeFft.create(points)
        for index in points
        {
            let angle = Math.ConstF64.Pi * (cast(f64, index) + 0.125) / cast(f64, lines)
            result.cosine.add(cast(f32, Math.cos(angle)))
            result.sine.add(cast(f32, Math.sin(angle)))
        }

        return result
    }

    mtd const inverse(spectrum: [*] const f32, output: [*] f32)
    {
        let points = .fft.n
        let half   = points / 2
        let order  = .fft.order.storage()
        let cosine = .cosine.storage()
        let sine   = .sine.storage()
        let scale  = 1.0_f32 / cast(f32, 2 * points)

        var buffer: [ShortFrameSamples / 2] Simd.F32x4
        for index in points
        {
            let first  = spectrum[2 * index]
            let second = spectrum[2 * points - 1 - 2 * index]
            let re     = first * cosine[index] + second * sine[index]
            let im     = second * cosine[index] - first * sine[index]
            buffer[order[index]] = cast(Simd.F32x4, [re, im, 0_f32, 0])
        }

        .fft.transform(ref buffer[0])

        // Rotate the points again and unfold them to the four quarters of the block.
        for index in points
        {
            let point = buffer[index]
            let re    = (point[0] * cosine[index] + point[1] * sine[index]) * scale
            let im    = (point[1] * cosine[index] - point[0] * sine[index]) * scale
            if index >= half
            {
                let at = 2 * (index - half)
                output[at] = re
                output[points - 1 - at + points] = -re
                output[2 * points + at]          = im
                output[4 * points - 1 - at]      = im
            }
            else
            {
                let at = 2 * index
                output[points - 1 - at]     = -im
                output[points + at]         = im
                output[3 * points - 1 - at] = -re
                output[3 * points + at]     = -re
            }
        }
    }
}

private var g_LongImdct:    ShortFrameImdct
private var g_BlockImdct:   ShortFrameImdct
private var g_LongRises:    [2, ShortFrameSamples] f32
private var g_BlockRises:   [2, ShortBlockSamples] f32
private var g_LongOffsets:  [SampleRates.count, 52] u16
private var g_BlockOffsets: [SampleRates.count, 16] u16
private var g_LongBands:    [SampleRates.count] u8

#init
{
    g_LongImdct  = ShortFrameImdct.create(ShortFrameSamples)
    g_BlockImdct = ShortFrameImdct.create(ShortBlockSamples)
    initializeWindows(ref g_LongRises[0, 0], ref g_LongRises[1, 0], 4.0, ShortFrameSamples)
    initializeWindows(ref g_BlockRises[0, 0], ref g_BlockRises[1, 0], 6.0, ShortBlockSamples)

    // The bands are those of the longer blocks, cut where the shorter ones end.
    for rate in cast(u32, SampleRates.count)
    {
        for offset, index in swbLong(rate)
        {
            g_LongOffsets[rate, index] = cast(u16, Math.min(offset, cast(u16, ShortFrameSamples)))
            if offset < ShortFrameSamples
            {
                g_LongBands[rate] = cast(u8, index + 1)
            }
        }

        for offset, index in swbShort(rate)
        {
            g_BlockOffsets[rate, index] = cast(u16, Math.min(offset, cast(u16, ShortBlockSamples)))
        }
    }
}

// Returns the bounds of the bands of a long block. The bands past the last one are empty.
func shortFrameLongOffsets(rateIndex: u32)->[..] const u16 => g_LongOffsets[rateIndex][to]

func shortFrameBlockOffsets(rateIndex: u32)->[..] const u16 => g_BlockOffsets[rateIndex][to]

func shortFrameLongBands(rateIndex: u32)->u32 => g_LongBands[rateIndex]

// Transforms a frame, adds the end of the previous one, and keeps its own end in `history`.
func transformShortFrame(ics: *const Ics, previousShape: s32, spectrum: [*] const f32, history: [*] f32, output: [*] f32)
{
    const Flat = (ShortFrameSamples - ShortBlockSamples) / 2
    var time: [2 * ShortFrameSamples] f32
    if ics.windowSequence == 2
    {
        for window in 8
        {
            var block: [2 * ShortBlockSamples] f32
            g_BlockImdct.inverse(spectrum + ShortBlockSamples * window, ref block[0])
            let start = Flat + ShortBlockSamples * window
            let left  = window ? ics.windowShape : previousShape
            for index in ShortBlockSamples
            {
                time[start + index] += block[index] * g_BlockRises[left, index]
                time[start + ShortBlockSamples + index] = block[ShortBlockSamples + index] * g_BlockRises[ics.windowShape, ShortBlockSamples - 1 - index]
            }
        }
    }
    else
    {
        func rise(shape, index: s32, isShort: bool)->f32
        {
            if not isShort
            {
                return g_LongRises[shape, index]
            }

            return index < Flat ? 0 : index < Flat + ShortBlockSamples ? g_BlockRises[shape, index - Flat] : 1
        }

        g_LongImdct.inverse(spectrum, ref time[0])
        for index in cast(s32, ShortFrameSamples)
        {
            time[index] *= rise(previousShape, index, ics.windowSequence == 3)
            time[2 * ShortFrameSamples - 1 - index] *= rise(ics.windowShape, index, ics.windowSequence == 1)
        }
    }

    for index in ShortFrameSamples
    {
        output[index]  = time[index] + history[index]
        history[index] = time[ShortFrameSamples + index]
    }
}
