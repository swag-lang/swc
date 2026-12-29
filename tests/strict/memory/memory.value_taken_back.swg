#global #[Swag.StrictSafety]
#global private
using Core

// A value that is relocated out of the block of a parameter into a variable, and back into the block, stays with the block: nothing that
// its owner has ends, so that the views of the elements stay good. An insertion sort does this. Any other way out of the variable ends
// what the block showed, as before.

struct Thing
{
    text: String
    view: maybe string
}

func make()->Thing
{
    var result: Thing
    result.text.append("abc")
    return result
}

// Gives an element a view of the block of another one, so that the elements of a `Thing` can show each other.
func direct(values: [..] Thing)
{
    if values.count > 1
    {
        values[0].view = values[1].text.toString()
    }
}

// The variable is released while it has the value.
func released(values: [..] Thing)
    where values keeps values
    where drops Thing
{
    if values.count > 1
    {
        let seen = values[0].text.toString()
        if values.count > 2
        {
            var value = #relocate values[0]     // swc-expected-error {{strict_err_ended_view}}
            values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
        }

        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It goes back on one path only.
func maybePutBack(values: [..] Thing, keep: bool, at: u64)
    where values keeps values
    where drops Thing
{
    if values.count > 1 and at < values.count
    {
        let seen = values[0].text.toString()
        if values.count > 2
        {
            var value = #relocate values[0]     // swc-expected-error {{strict_err_ended_view}}
            values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
            if keep
            {
                values[at] = #relocate value     // swc-expected-error {{strict_err_ended_view}}
            }
        }

        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It goes to the block of another parameter.
func toOtherBlock(values: [..] Thing, other: [..] Thing)
    where drops Thing
{
    if values.count != 0 and other.count != 0
    {
        let seen = values[0].text.toString()
        var value = #relocate values[0]     // swc-expected-error {{strict_err_ended_view}}
        other[0] = #relocate value     // swc-expected-error {{strict_err_missing_clause}}
        values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
        other[0] = make()     // swc-expected-error {{strict_err_ended_view}}
        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It comes from the block of another parameter.
func fromOtherBlock(values: [..] Thing, other: [..] Thing)
    where drops Thing
{
    if values.count != 0 and other.count != 0
    {
        let seen = other[0].text.toString()
        values[0] = #relocate other[0]     // swc-expected-error {{strict_err_ended_view}} {{strict_err_missing_clause}}
        other[0]  = make()     // swc-expected-error {{strict_err_moved_value}}
        values[0] = make()
        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It goes to the result.
func take(values: [..] Thing)->Thing
{
    var value = #relocate values[0]
    values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
    return #move value     // swc-expected-error {{strict_err_ended_view}}
}

func returned(values: [..] Thing)
    where drops Thing
{
    if values.count != 0
    {
        let seen = values[0].text.toString()
        if values.count > 2
        {
            var got = take(values)     // swc-expected-error {{strict_err_ended_view}} {{strict_err_missing_clause}}
        }

        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It goes to the block of a variable.
func toLocalBlock(values: [..] Thing)
    where drops Thing
{
    if values.count != 0
    {
        let seen = values[0].text.toString()
        if values.count > 2
        {
            var keep: [1] Thing
            keep[0] = #relocate values[0]
            values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
        }

        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// It goes to a function that keeps it.
func sink(value: #move Thing)
{
    discard value
}

func toSink(values: [..] Thing)
    where drops Thing
{
    if values.count > 1
    {
        let seen = values[0].text.toString()
        var value = #relocate values[0]     // swc-expected-error {{strict_err_ended_view}}
        sink(#move value)
        values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
        discard seen.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// The variable gets another content before the value goes back: the block that it had ends.
func changed(values: [..] Thing)
{
    if values.count > 1
    {
        var value = #relocate values[1]
        value.text.append("a long text that makes the block of this string move somewhere else")
        values[1] = #relocate value     // swc-expected-error {{strict_err_ended_view}}
    }
}

// A place that is left without a value is still refused.
func hole(values: [..] Thing)
{
    if values.count > 1
    {
        var value = #relocate values[1]
        values[1] = #relocate values[0]     // swc-expected-error {{strict_err_ended_view}} {{strict_err_moved_value}}
    }
}

// Right: an element moves down one place through a variable.
func exchange(values: [..] Thing, at: u64)
    where values keeps values
{
    if at != 0 and at < values.count
    {
        var value = #relocate values[at]
        values[at] = #relocate values[at - 1]
        values[at - 1] = #relocate value
    }
}

// Right: an insertion sort, which also reads the value that it has out of the block.
func insertion!{T}(values: [..] T, compare: func||(T, T)->s32)
    where values keeps values
{
    for var i = 1_u64; i < values.count; i += 1
    {
        var value = #relocate values[i]
        var j     = i
        while j > 0 and compare(value, values[j - 1]) < 0
        {
            values[j] = #relocate values[j - 1]
            j         -= 1
        }

        values[j] = #relocate value
    }
}

// Right: the block that one element shows is still there after the sort.
func sorted(values: [..] Thing)
{
    insertion!{Thing}(values, func(x, y: Thing)->s32 => cast(s32, x.text.length) - cast(s32, y.text.length))
}

// Right: a variable that is emptied receives the default values of its fields, which own nothing.
struct Weighted
{
    name:   String
    weight: u16  = 400
    fixed:  bool = true
}

func weighted(values: [..] Weighted)
{
    insertion!{Weighted}(values, func(x, y: Weighted)->s32 => cast(s32, x.weight) - cast(s32, y.weight))
}

// Right: an inline function takes an array by value as a copy of its bytes, which it only reads.
#[Swag.Inline]
func shorter(x, y: [2] String)->bool => x[0].length < y[0].length

func sortPairs(values: [..] [2] String)
    where values keeps values
{
    for var i = 1_u64; i < values.count; i += 1
    {
        var value = #relocate values[i]
        var j     = i
        while j > 0 and shorter(value, values[j - 1])
        {
            values[j] = #relocate values[j - 1]
            j         -= 1
        }

        values[j] = #relocate value
    }
}
