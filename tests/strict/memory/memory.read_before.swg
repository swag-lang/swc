#global #[Swag.StrictSafety]
#global private

using Core

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

// The place that the value leads to is only known at the end of the turn, and the next turn reads it.
func byLoop(count: u64)->u64
{
    var note: Note
    var some: Leaf
    if true
    {
        var leaf: Leaf
        var last: maybe *const Leaf = null
        for i in count
        {
            note.leaf = last
            last      = i > 3 ? ref leaf : ref some
        }
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

// It takes two turns to come to the note.
func byTwoTurns(count: u64)->u64
{
    var note: Note
    if true
    {
        var leaf:   Leaf
        var last:   maybe *const Leaf = null
        var before: maybe *const Leaf = null
        for _ in count
        {
            note.leaf = before
            before    = last
            last      = ref leaf
        }
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}
