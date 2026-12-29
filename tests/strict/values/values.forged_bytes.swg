#global #[Swag.StrictSafety]
#global private
using Core

// A boolean and a closed enumeration have fewer values than their bytes, so that bytes written over one need trust.

enum Color: u8 { Red = 5, Green }
enum Answer: u8 { No, Yes }

#[Swag.EnumFlags]
enum Marks: u8 { Left, Right }

// Wrong: nine is no member.
internal func fills()->Color
{
    var colors: [2] Color
    Swag.memset(ref colors, 9, #sizeof(colors))     // swc-expected-error {{strict_err_untrusted_operation}}
    return colors[0]
}

// Wrong: neither is zero.
internal func clears()->Color
{
    var color: Color
    Swag.memset(ref color, 0, #sizeof(color))     // swc-expected-error {{strict_err_untrusted_operation}}
    return color
}

// Wrong: the bytes of numbers can be anything.
internal func copies(value: u8)->Color
{
    var color:  Color
    var number = value
    Swag.memcpy(ref color, ref number, 1)     // swc-expected-error {{strict_err_untrusted_operation}}
    return color
}

internal func fillsFlag()->bool
{
    var flag: bool
    Swag.memset(ref flag, 9, 1)     // swc-expected-error {{strict_err_untrusted_operation}}
    return flag
}

internal func fillsThroughCore()->Color
{
    var colors: [2] Color
    Memory.set(ref colors, 9, #sizeof(colors))     // swc-expected-error {{strict_err_untrusted_operation}}
    return colors[0]
}

internal func copiesThroughCore(values: [2] u8)->Color
{
    var colors: [2] Color
    Memory.copy(ref colors, ref values, #sizeof(colors))     // swc-expected-error {{strict_err_untrusted_operation}}
    return colors[0]
}

// Right: the values of the same type, zeros where zero is a value, and any byte in flags and numbers.
internal func right(from: [2] Color)->u32
{
    var colors: [2] Color
    Swag.memcpy(ref colors, ref from, #sizeof(colors))
    Memory.copy(ref colors, ref from, #sizeof(colors))

    var answers: [2] Answer
    var flags:   [2] bool
    var marks:   [2] Marks
    var numbers: [2] u8
    Swag.memset(ref answers, 0, #sizeof(answers))
    Swag.memset(ref flags, 0, #sizeof(flags))
    Memory.clear(ref answers, #sizeof(answers))
    Swag.memset(ref marks, 9, #sizeof(marks))
    Swag.memset(ref numbers, 9, #sizeof(numbers))
    return cast(u32, colors[0]) + cast(u32, answers[0]) + cast(u32, marks[0]) + numbers[0]
}
