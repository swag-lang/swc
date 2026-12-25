#global #[Swag.StrictSafety]
#global private
using Core

// What a function puts off to its end runs after its result is made.

struct Box { name: String }

func givesDeferred(box: *Box)->string
    where result from box
    where ends box.name
{
    defer box.name.clear()
    return box.name.toString()     // swc-expected-error {{strict_err_ended_view}}
}

func givesByABlock(box: *Box)->string
    where result from box
    where ends box.name
{
    if box.name.length > 3
    {
        defer { box.name.clear() }
        return box.name.toString()     // swc-expected-error {{strict_err_ended_view}}
    }

    return ""
}

func givesAPointer(all: *Array!{u32})->*u32
    where result from all
    where ends all.buffer
{
    defer all.clear()
    return ref all[0]     // swc-expected-error {{strict_err_ended_view}}
}

struct Pair { text: string, count: u32 }

func givesAStruct(box: *Box)->Pair
    where result from box
    where ends box.name
{
    defer box.name.clear()
    return Pair{box.name.toString(), 1}     // swc-expected-error {{strict_err_ended_view}}
}

// Right: ended before the result is made.
func givesAfter(box: *Box)->string
    where result from box
    where ends box.name
{
    box.name.clear()
    return box.name.toString()
}

// Right: the result shows something else.
func givesAnother(box: *Box, text: string)->string
    where result from text
    where ends box.name
{
    defer box.name.clear()
    return text
}
