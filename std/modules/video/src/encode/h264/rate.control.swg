//! Format: H.264 software rate-control preparation.
//! Supported: Fractional per-picture budgets, a bounded virtual reservoir, a size model learnt from predicted pictures, and bounded QP changes.
//! Not supported: A hard output-size guarantee or lookahead.
//! Role: This private helper estimates the next quantizer from observed picture sizes.
//
#global #[Swag.StrictSafety]
#global namespace H264
#global internal

using Core, Core.Errors, Core.Math

// The reservoir is a planning signal, not a cap on encoded pictures. In particular,
// an I_PCM picture can exceed its entire capacity and is still accepted as feedback.
internal struct RateControl
{
    internal
    {
        targetBitsPerSecond: u64
        reservoirBits:       u64
        ticksPerSecond:      u32
        minQp:               u32
        maxQp:               u32
        fullnessBits:        u64
        fractionalBits:      u64
        nextQp:              u32
        lastQp:              u32
        hasObservation:      bool
        complexity:          f64     // Smoothed bits a predicted picture would take at QP 0; zero before the first one.
    }
}

impl RateControl
{
    internal func create(targetBitsPerSecond, reservoirBits: u64, ticksPerSecond, minQp, maxQp: u32)->RateControl fail
    {
        if not targetBitsPerSecond or
           not reservoirBits or
           not ticksPerSecond or
           minQp > maxQp or
           maxQp > 51
        {
            fail BadParameterError{"H.264 rate control needs a positive rate, reservoir, timescale and QP range"}
        }

        return {targetBitsPerSecond: targetBitsPerSecond,
                reservoirBits: reservoirBits,
                ticksPerSecond: ticksPerSecond,
                minQp: minQp,
                maxQp: maxQp,
                fullnessBits: reservoirBits / 2,
                nextQp: minQp + (maxQp - minQp) / 2}
    }

    // Checks the budget arithmetic before a frame is encoded, preserving retryable encoder state.
    internal mtd validateDuration(durationTicks: u32) fail
    {
        if not durationTicks
        {
            fail BadParameterError{"H.264 rate-control feedback needs a positive duration"}
        }

        let ticks     = cast(u64, durationTicks)
        let timebase  = cast(u64, .ticksPerSecond)
        let wholeRate = .targetBitsPerSecond / timebase
        if wholeRate > Swag.U64.Max / ticks
        {
            fail OverflowError{"H.264 rate-control budget overflows"}
        }

        let wholeBudget = wholeRate * ticks
        let fractional  = (.targetBitsPerSecond % timebase) * ticks + .fractionalBits
        if fractional / timebase > Swag.U64.Max - wholeBudget
        {
            fail OverflowError{"H.264 rate-control budget overflows"}
        }
    }

    // A query has no side effects. Repeated queries before feedback return the same QP.
    // Key pictures and scene cuts request up to two more QP steps, but never bypass
    // the two-step limit relative to the last picture actually encoded.
    internal mtd const chooseQp(isKeyFrame, sceneCut: bool)->u32
    {
        var result = .nextQp
        if isKeyFrame and result < .maxQp
        {
            result += 1
        }

        if sceneCut and result < .maxQp
        {
            result += 1
        }

        if .hasObservation and result > .lastQp and result - .lastQp > 2
        {
            result = .lastQp + 2
        }

        return result
    }

    // Report a completed picture, in bytes, with its exact duration in timebase ticks. A key
    // picture spends from the reservoir but says nothing about the size of those that follow.
    // Validate all arithmetic before changing state so a rejected observation can retry.
    internal mtd observe(packetBytes: u64, durationTicks, usedQp: u32, isKeyFrame = false) fail
    {
        if not durationTicks or
           usedQp < .minQp or
           usedQp > .maxQp or
           (.hasObservation and
            ((usedQp > .lastQp and usedQp - .lastQp > 2) or
             (usedQp < .lastQp and .lastQp - usedQp > 2)))
        {
            fail BadParameterError{"H.264 rate-control feedback has invalid duration or QP"}
        }

        if packetBytes > Swag.U64.Max / 8
        {
            fail OverflowError{"H.264 rate-control picture size overflows bits"}
        }

        try .validateDuration(durationTicks)

        let ticks       = cast(u64, durationTicks)
        let timebase    = cast(u64, .ticksPerSecond)
        let wholeRate   = .targetBitsPerSecond / timebase
        let wholeBudget = wholeRate * ticks

        // Both remainders are smaller than a u32 timebase. Their product plus the
        // carried remainder fits u64 even when durationTicks is U32.Max.
        let fractional  = (.targetBitsPerSecond % timebase) * ticks + .fractionalBits
        let extraBudget = fractional / timebase
        if extraBudget > Swag.U64.Max - wholeBudget
        {
            fail OverflowError{"H.264 rate-control budget overflows"}
        }

        let budget      = wholeBudget + extraBudget
        let encodedBits = packetBytes * 8

        var fullness = .fullnessBits
        if encodedBits >= budget
        {
            let deficit = encodedBits - budget
            fullness = deficit >= fullness ? 0 : fullness - deficit
        }
        else
        {
            let surplus = budget - encodedBits
            fullness = surplus >= .reservoirBits - fullness ? .reservoirBits : fullness + surplus
        }

        // Six QP steps halve the size of a picture. Averaging over a few pictures keeps one odd
        // picture from moving the quantizer of the next.
        var complexity = .complexity
        if not isKeyFrame
        {
            let measured = cast(f64, encodedBits) * Math.pow(2.0, cast(f64, usedQp) / 6)
            complexity = complexity ? (complexity + measured) / 2 : measured
        }

        // The next pictures spend their budget, less or more as the reservoir is under or over
        // half full. Correcting at once, rather than when the reservoir runs dry, is what avoids
        // swinging from one end of the QP range to the other.
        let half   = cast(f64, .reservoirBits) / 2
        let wanted = cast(f64, budget) * (1 + (cast(f64, fullness) - half) / half / 2)
        var next   = cast(f64, usedQp)
        if complexity and wanted > 0
        {
            next = Math.round(6 * Math.log2(complexity / wanted))
        }
        else if not isKeyFrame
        {
            next -= 2
        }

        next = Math.clamp(next, cast(f64, usedQp) - 2, cast(f64, usedQp) + 2)
        next = Math.clamp(next, cast(f64, .minQp), cast(f64, .maxQp))

        .fractionalBits = fractional % timebase
        .fullnessBits   = fullness
        .lastQp         = usedQp
        .nextQp         = cast(u32, next)
        .complexity     = complexity
        .hasObservation = true
    }
}
