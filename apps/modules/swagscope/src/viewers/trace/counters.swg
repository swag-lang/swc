#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Trace

using Core

enum CounterInterpolation
{
    Samples
    Linear
    Step
}

struct CounterBounds
{
    minimum: f64 = Swag.F64.Inf
    maximum: f64 = Swag.F64.NegInf
    count:   u64
}

impl CounterBounds
{
    mtd add(value: f64)
    {
        if Math.isFinite(value)
        {
            .minimum = Math.min(.minimum, value)
            .maximum = Math.max(.maximum, value)
            .count   += 1
        }
    }

    mtd merge(bounds: *const CounterBounds)
    {
        if bounds.count
        {
            .minimum = Math.min(.minimum, bounds.minimum)
            .maximum = Math.max(.maximum, bounds.maximum)
            .count   += bounds.count
        }
    }
}

struct CounterSeries
{
    field, unit:   String
    interpolation: CounterInterpolation
    unitConflict, interpolationSet, interpolationConflict: bool
    base:          u64
    envelopes:     Array!{CounterBounds}
}

struct CounterSeriesInfo
{
    track:             u32
    name, field, unit: String
    interpolation:     CounterInterpolation
}

struct CounterSeriesList
{
    series: Array!{CounterSeriesInfo}
}

struct CounterRangeReport
{
    series:           CounterSeriesInfo
    interval:         TraceInterval
    samples:          u64
    minimum, maximum: f64
}

private const SamplesPerBlock = 64_u64

impl Track
{
    mtd indexCounter() fail
        where ends .counter.envelopes
    {
        let blocks = (.events.count + SamplesPerBlock - 1) / SamplesPerBlock
        if not blocks
        {
            return
        }

        var base = 1_u64
        while base < blocks
        {
            base *= 2
        }

        .counter.base = base
        .counter.envelopes.resize(2 * base)
        for ref event, index in .events
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            .counter.envelopes[base + index / SamplesPerBlock].add(event.value)
        }

        for index in reversed(base) where index > 0
        {
            let bounds = ref .counter.envelopes[index]
            bounds.merge(ref .counter.envelopes[index * 2])
            bounds.merge(ref .counter.envelopes[index * 2 + 1])
        }
    }

    mtd const counterIndex(time: f64, after = false)->u64
    {
        var low  = 0_u64
        var high = .events.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let sample = ref .events[middle]
            if sample.start < time or (after and sample.start == time)
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    mtd const counterBounds(first, end: u64)->CounterBounds
    {
        var result: CounterBounds

        // At most two partial blocks need individual values. The rest are indexed envelopes.
        let alignedFirst = Math.min(end, ((first + SamplesPerBlock - 1) / SamplesPerBlock) * SamplesPerBlock)
        let alignedEnd   = Math.max(alignedFirst, (end / SamplesPerBlock) * SamplesPerBlock)
        for index in first until alignedFirst
        {
            result.add(.events[index].value)
        }

        for index in alignedEnd until end
        {
            result.add(.events[index].value)
        }

        var left  = alignedFirst / SamplesPerBlock + .counter.base
        var right = alignedEnd / SamplesPerBlock + .counter.base
        while left < right
        {
            if left & 1
            {
                result.merge(ref .counter.envelopes[left])
                left += 1
            }

            if right & 1
            {
                right -= 1
                result.merge(ref .counter.envelopes[right])
            }

            left  /= 2
            right /= 2
        }

        return result
    }

    mtd const inspectCounter(index: u32)->CounterSeriesInfo
    {
        return {index, .label, .counter.field, .counter.unit, .counter.interpolation}
    }
}

func counterValueText(value: f64, unit: string = "")->String
{
    if not Math.isFinite(value)
    {
        return String.from(texts().ui_CounterGap)
    }

    return unit.count ? Format.toString("%{g} %", value, unit) : Format.toString("%{g}", value)
}
