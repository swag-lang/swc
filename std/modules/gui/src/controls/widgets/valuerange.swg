#global #[Swag.StrictSafety]
#global internal

using Core

// The one or two values a sliding control edits, stored as ratios of its value-space bounds.
//
// The owning control keeps the presentation: it paints, notifies and reads its own flags. A setter
// returns whether the value changed, so the control knows when to signal.
struct ValueRange
{
    lowerRatio:    f32         // Lower value normalized to the closed range 0 through 1.
    upperRatio:    f32 = 1     // Upper value normalized to the closed range 0 through 1.
    min:           f32         // Inclusive value-space minimum.
    max:           f32 = 1     // Inclusive value-space maximum.
    steps:         f32         // Configured step normalized to the value range, or zero.
    hasLowerValue: bool        // Whether the lower value was established.
    hasUpperValue: bool        // Whether the upper value was established.
}

impl ValueRange
{
    // Returns the value-space position of `ratio`.
    mtd const valueAt(ratio: f32)->f32 => .min + (.max - .min) * ratio

    // Returns the value that `ratio` stands for: a whole number exactly, when the values are integers.
    mtd const readAt(ratio: f32, integer: bool)->f32
    {
        let value = .valueAt(ratio)
        return integer and .steps == 0 ? Math.clamp(Math.round(value), .min, .max) : value
    }

    // Returns the ratio of a value-space `value`, outside 0 through 1 when it is out of bounds.
    mtd const ratioOf(value: f32)->f32 => (value - .min) / (.max - .min)

    // Returns whether both values stand at the end of the track, where only the lower one can move.
    mtd const isUpperBlocked()->bool => .lowerRatio >= 1

    // Clamps `ratio` to the track and snaps it to the configured step, or to an integer value.
    mtd const snapped(ratio: f32, integer: bool)->f32
    {
        let normalized = Math.clamp(ratio, 0, 1)
        if .steps > 0
        {
            let stepIndex = cast(s32, ((normalized / .steps) + 0.5))
            return Math.clamp(stepIndex * .steps, 0, 1)
        }

        return integer ? Math.clamp(.ratioOf(Math.round(.valueAt(normalized))), 0, 1) : normalized
    }

    // Stores the snapped lower `ratio`, kept at or below the upper one when `range` is set.
    mtd storeLower(ratio: f32, range, integer: bool)->bool
    {
        let snapped = .snapped(ratio, integer)
        let next    = range ? Math.min(snapped, .upperRatio) : snapped
        if next == .lowerRatio and .hasLowerValue
        {
            return false
        }

        .hasLowerValue = true
        .lowerRatio    = next
        return true
    }

    // Stores the snapped upper `ratio`, kept at or above the lower one when `range` is set.
    mtd storeUpper(ratio: f32, range, integer: bool)->bool
    {
        let snapped = .snapped(ratio, integer)
        let next    = range ? Math.max(snapped, .lowerRatio) : snapped
        if next == .upperRatio and .hasUpperValue
        {
            return false
        }

        .hasUpperValue = true
        .upperRatio    = next
        return true
    }

    // Stores both value-space endpoints at once.
    mtd storeBoth(lower, upper: f32, integer: bool)->bool
    {
        Swag.assert(lower <= upper)
        let newLower = .snapped(.ratioOf(lower), integer)
        let newUpper = .snapped(.ratioOf(upper), integer)
        Swag.assert(newLower <= newUpper)

        let changed = not .hasLowerValue or
                      not .hasUpperValue or
                      newLower != .lowerRatio or
                      newUpper != .upperRatio
        .hasLowerValue, .hasUpperValue = true
        .lowerRatio = newLower
        .upperRatio = newUpper
        return changed
    }

    // Replaces the bounds and the value-space `step`, leaving both ratios where they are.
    mtd storeBounds(min, max, step: f32)
    {
        Swag.assert(min < max)
        Swag.assert(step >= 0 and step <= (max - min))
        .min   = min
        .max   = max
        .steps = step / (max - min)
    }
}
