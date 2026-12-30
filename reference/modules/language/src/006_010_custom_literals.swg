#global #[Swag.StrictSafety]
#global private

/**
# User-Defined Literals

User-defined literals extend literal meaning so custom types can be initialized
directly with unit-like suffixes (e.g., `4_ms`). This example defines a 'Duration'
type that stores seconds and accepts seconds, milliseconds, minutes, and hours.

# Literal Suffixes
A literal suffix follows a numeric literal after an underscore to indicate a unit or type,
e.g., `4_ms` means 4 milliseconds. Built-in numeric types use the same form: `4_u32`.

To support user-defined literals, provide:

1. A type, such as 'Duration'.
2. Methods to convert the numeric value according to the suffix.
*/

// Represents a delay, expressed in seconds.
struct Duration
{
    timeInSeconds: f32
}

/**
Use the operator overload hook 'opSetLiteral' to convert a value plus suffix.
*/
impl Duration
{
    // Handle literals like `5_s`, `500_ms`, `2_min`, `1_h`.
    #[Swag.ConstExpr, Swag.Implicit, Swag.Inline]
    mtd opSetLiteral!{suffix: string}(value: s32)
    {
        #static switch suffix
        {
        case "s":   me.timeInSeconds = value
        case "ms":  me.timeInSeconds = value / 1000.0
        case "min": me.timeInSeconds = value * 60.0
        case "h":   me.timeInSeconds = value * 3600.0
        default:    #error("invalid duration literal suffix '", suffix, "'")
        }
    }
}

/**
You can then place the suffix right after the numeric literal when the type is 'Duration'.
*/

func toto(x: Duration) => Swag.assert(x.timeInSeconds > 0)

#test
{
    let delaySeconds:      Duration = 5_s
    let delayMilliseconds: Duration = 500_ms
    let delayMinutes:      Duration = 2_min
    let delayHours:        Duration = 1_h

    Swag.require(delaySeconds.timeInSeconds == 5.0)
    Swag.require(delayMilliseconds.timeInSeconds == 0.5)
    Swag.require(delayMinutes.timeInSeconds == 120.0)
    Swag.require(delayHours.timeInSeconds == 3600.0)

    // Use the 'Duration' type in functions
    toto(5_ms)
    toto(1_h)
}
