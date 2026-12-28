//! Format: Monkey's Audio prediction.
//! Supported: The adaptive filters of every compression level and the predictor behind them, as of version 3.99.
//! Not supported: The predictors of earlier versions.
//! Role: This file turns the residuals of one channel into its samples.
//
#global #[Swag.StrictSafety]
#global namespace Ape
#global internal

using Core

// Past samples a filter keeps before it moves them back to the start. No filter is longer.
private const HistoryWindow = 2048_u64

// A long filter on the past samples, whose weights move with the sign of every residual.
private struct Filter
{
    order:   u64
    shift:   u32
    weights: Array!{s16}
    inputs:  Array!{s16}     // Past samples, then room for `HistoryWindow` more.
    steps:   Array!{s16}     // What each past sample moves its weight by.
    at:      u64
    average: s32
}

private impl Filter
{
    mtd open(order: u64, shift: u32)
    {
        .order   = order
        .shift   = shift
        .at      = order
        .average = 0
        .weights.clear()
        .inputs.clear()
        .steps.clear()
        .weights.resize(order)
        .inputs.resize(order + HistoryWindow)
        .steps.resize(order + HistoryWindow)
    }

    // Returns the sum of the past samples times their weights, then moves the weights.
    #[Swag.Safety(.Overflow, false)]
    mtd weigh(residual: s32)->s32
    {
        let weights = .weights.toSlice()
        let inputs  = .inputs.toSlice()[.at - .order to]
        let steps   = .steps.toSlice()[.at - .order to]
        var sum     = Math.Simd.splatWide(0_s32)
        var index   = 0_u64
        while index < .order
        {
            let weight = Slice.loadAt!{Math.Simd.S16x16}(weights, index)
            let step   = Slice.loadAt!{Math.Simd.S16x16}(steps, index)
            sum += Math.Simd.mulAddPairs(Slice.loadAt!{Math.Simd.S16x16}(inputs, index), weight)
            if residual > 0
            {
                Slice.storeAt(weights, index, weight - step)
            }
            else if residual < 0
            {
                Slice.storeAt(weights, index, weight + step)
            }

            index += 16
        }

        return Math.Simd.sum(sum)
    }

    #[Swag.Safety(.Overflow, false)]
    mtd restore(residual: s32, isWide: bool, overflows: *bool)->s32
    {
        let predicted = .weigh(residual)
        let rounded   = cast(s64, predicted) + (1_s64 << (.shift - 1))
        let narrow    = cast(s64, cast #wrap(s32, rounded))
        if rounded != narrow
        {
            deref overflows = true
        }

        let result = residual + cast #wrap(s32, (isWide ? rounded : narrow) >> .shift)
        let size   = result == Swag.S32.Min ? Swag.S32.Max : Math.abs(result)

        // Loud samples move the weights more.
        var step = 0_s32
        if size
        {
            step = size > cast(s64, .average) * 3 ? 32 : size > cast(s64, .average) * 4 / 3 ? 16 : 8
            step = result > 0 ? -step : step
        }

        .average += (size - .average) / 16
        let inputs = .inputs.toSlice()
        let steps  = .steps.toSlice()
        inputs[.at] = cast(s16, Math.clamp(result, -32_768, 32_767))
        steps[.at]  = cast(s16, step)
        for back in [1_u64, 2, 8]
        {
            steps[.at - back] >>= 1
        }

        .at += 1
        if .at == .order + HistoryWindow
        {
            Slice.copy(inputs[until .order], inputs[HistoryWindow until HistoryWindow + .order])
            Slice.copy(steps[until .order], steps[HistoryWindow until HistoryWindow + .order])
            .at = .order
        }

        return result
    }
}

struct Predictor
{
    filters:     [3] Filter
    filterCount: u32

    ownPast:     [4] s64     // Last sample, then differences between the ones before.
    otherPast:   [5] s64     // The same of the other channel.
    ownWeight:   [4] s32
    otherWeight: [5] s32
    last:        s64
    lastOutput:  s64
    lastOther:   s64
}

#[Swag.Inline]
private func signOf(value: s64)->s32 => value > 0 ? 1 : value < 0 ? -1 : 0

impl Predictor
{
    // Sets the state every frame starts from.
    mtd open(level: u32)
        where ends me
    {
        const Orders: [6, 3] u64 = [[0, 0, 0], [0, 0, 0], [16, 0, 0], [64, 0, 0], [32, 256, 0], [16, 256, 1280]]
        const Shifts: [6, 3] u32 = [[0, 0, 0], [0, 0, 0], [11, 0, 0], [11, 0, 0], [10, 13, 0], [11, 13, 15]]
        let step = level / 1000
        .filterCount = 0
        for index in 3_u32 where Orders[step, index] != 0
        {
            .filters[index].open(Orders[step, index], Shifts[step, index])
            .filterCount += 1
        }

        Slice.clear(Slice.asMutableBytes(.ownPast))
        Slice.clear(Slice.asMutableBytes(.otherPast))
        Slice.clear(Slice.asMutableBytes(.otherWeight))
        .ownWeight  = [360, 317, -109, 98]
        .last       = 0
        .lastOutput = 0
        .lastOther  = 0
    }

    // Returns the sample of a residual. `other` is the latest sample of the other channel, or zero.
    //
    // `isWide` keeps the sums of the predictions in 64 bits, as some writers of 24-bit files did, and
    // not in 32. `overflows` is set once the two differ.
    #[Swag.Safety(.Overflow, false)]
    mtd restore(coded, other: s32, isWide: bool, overflows: *bool)->s32
    {
        var residual = coded
        for index in .filterCount
        {
            residual = .filters[index].restore(residual, isWide, overflows)
        }

        .ownPast[3] = .ownPast[2]
        .ownPast[2] = .ownPast[1]
        .ownPast[1] = .last - .ownPast[0]
        .ownPast[0] = .last
        let otherNow = other - ((.lastOther * 31) >> 5)
        .lastOther    = other
        .otherPast[4] = .otherPast[3]
        .otherPast[3] = .otherPast[2]
        .otherPast[2] = .otherPast[1]
        .otherPast[1] = otherNow - .otherPast[0]
        .otherPast[0] = otherNow

        let direction = signOf(residual)
        var fromOwn:   s64
        var fromOther: s64
        for index in 4
        {
            fromOwn += .ownPast[index] * .ownWeight[index]
            .ownWeight[index] += signOf(.ownPast[index]) * direction
        }

        for index in 5
        {
            fromOther += .otherPast[index] * .otherWeight[index]
            .otherWeight[index] += signOf(.otherPast[index]) * direction
        }

        let wide   = fromOwn + (fromOther >> 1)
        let narrow = cast(s64, cast #wrap(s32, cast(s64, cast #wrap(s32, fromOwn)) + (cast #wrap(s32, fromOther) >> 1)))
        if wide != narrow
        {
            deref overflows = true
        }

        .last       = isWide ? residual + (wide >> 10) : cast(s64, cast #wrap(s32, residual + (narrow >> 10)))
        .lastOutput = .last + ((.lastOutput * 31) >> 5)
        return cast #wrap(s32, .lastOutput)
    }
}
