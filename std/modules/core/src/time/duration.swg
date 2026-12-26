#global public
#global namespace Time
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Represents a non-negative duration in seconds.
struct Duration
{
    public readonly seconds: f64     // Duration in seconds.
}

impl Duration
{
    // Creates a duration from an integer literal and its unit suffix.
    #[ConstExpr, Implicit, Inline]
    mtd opSetLiteral!{suffix: string}(value: s32)
    {
        Swag.assert(value >= 0)
        #static switch suffix
        {
        case "s":   .seconds = value
        case "ms":  .seconds = value / 1000.0
        case "min": .seconds = value * 60.0
        case "h":   .seconds = value * 3600.0
        default:    #error("invalid duration literal suffix '", suffix, "'")
        }
    }

    #[Inline]
    {
        // Returns whether a bounded wait accepts this value: finite, nonnegative, and representable
        // as a u64 millisecond count.
        internal mtd const isValidTimeout()->bool => .seconds >= 0 and .seconds < 18_446_744_073_709_550.0

        // Returns the duration rounded to the nearest whole millisecond.
        //
        // Panics when the value is negative, non-finite, or too large for a u64 millisecond count.
        mtd const milliseconds()->u64
        {
            Swag.assert(.seconds >= 0 and Math.isFinite(.seconds), "duration is invalid")
            let value = Math.round(.seconds * 1000)
            Swag.assert(value < cast(f64, Swag.U64.Max), "duration is too large in milliseconds")
            return cast(u64, value)
        }

        // Returns whole milliseconds rounded up, so waiting at least this duration cannot end early.
        internal mtd const millisecondsCeiling()->u64
        {
            Swag.assert(.seconds >= 0 and Math.isFinite(.seconds), "duration is invalid")
            let value = Math.ceil(.seconds * 1000)
            Swag.assert(value < cast(f64, Swag.U64.Max), "duration is too large in milliseconds")
            return cast(u64, value)
        }

        // Creates a duration from seconds.
        func fromSeconds(value: f64)->Duration
        {
            Swag.assert(value >= 0 and Math.isFinite(value))
            return {seconds: value}
        }

        // Creates a duration from milliseconds.
        func fromMilliseconds(value: u64)->Duration => {value / 1000.0}
    }
}
