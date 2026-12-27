#global #[Swag.StrictSafety]
#global internal
using Core

// An object that lives for one call shows two parameters, and the call ends a part of what each of them has. The parameters themselves stay.

struct Tokens
{
    items: Array!{u32}
}

struct Messages
{
    items: Array!{String}
}

struct Walker
{
    #[Swag.View]
    tokens:   *Tokens
    #[Swag.View]
    messages: *Messages
    count:    u32
}

impl Walker
{
    mtd run()
        where ends .tokens.items
        where ends .messages.items
    {
        .messages.items.add(String.from("zero"))
        .tokens.items.add(3)
        .count += 1
    }
}

// Right: the walker and the two parameters live after the call.
func walk(tokens: *Tokens, messages: *Messages)
    where ends tokens.items
    where ends messages.items
{
    tokens.items.clear()
    var walker = Walker{tokens, messages}
    walker.run()
    walker.run()
    tokens.items.resize(walker.count)
}

// Wrong: the call ends the list that the view shows.
func walkWithView(tokens: *Tokens, messages: *Messages)->u32
    where ends tokens.items
    where ends messages.items
{
    let view   = tokens.items.toSlice()
    var walker = Walker{tokens, messages}
    walker.run()
    return view.count ? view[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}
