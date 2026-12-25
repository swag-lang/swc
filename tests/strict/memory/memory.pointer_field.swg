#global #[Swag.StrictSafety]
#global private
using Core

// Each pointer field says if it owns, looks or points back.

struct Item
{
    value: u32
}

struct Unmarked
{
    item: maybe *Item     // swc-expected-error {{strict_err_unmarked_pointer}}
}

struct UnmarkedInside
{
    many: [4] maybe *Item     // swc-expected-error {{strict_err_unmarked_pointer}}
}

// Right.
struct Marked
{
    #[Swag.View]
    item: maybe *Item
    #[Swag.View]
    text: string
}

// Right: these own what they have.
struct Owner
{
    item:  Own!{Item}
    text:  String
    items: Array!{Item}
}

struct Counted
{
    count: u64
}
