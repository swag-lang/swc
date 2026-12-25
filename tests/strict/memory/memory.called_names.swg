#global #[Swag.StrictSafety]
#global private
using Core

// A call reads what each name of an object received, also when the views are in the object itself, when several calls found it one after
// the other, and only in the part that it receives.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Row
{
    #[Swag.View]
    leaf: maybe *Leaf
}

struct Pair
{
    first, second: Row
}

func countOf(row: *const Row)->u64
{
    let leaf = row.leaf
    return leaf ? leaf.count : 0
}

func countIn(rows: *const Array!{Row})->u64 => rows.count != 0 ? countOf(ref rows[0]) : 0

func same(row: *Row)->*Row
    where result from row => row

func pick(rows: *Array!{Row})->*Row
    where result from rows => ref rows[0]

func secondOf(pair: *Pair)->*Row
    where result from pair.second => ref pair.second

func byVariable()->u64
{
    var row: Row
    let other = same(ref row)
    if true
    {
        var leaf: Leaf
        row.leaf = ref leaf
    }

    return countOf(other)     // swc-expected-error {{strict_err_ended_view}}
}

func byResult()->u64
{
    var row: Row
    let other = same(ref row)
    if true
    {
        var leaf: Leaf
        other.leaf = ref leaf
    }

    return countOf(ref row)     // swc-expected-error {{strict_err_ended_view}}
}

func byElement()->u64
{
    var rows: Array!{Row}
    rows.add({})
    let other = pick(ref rows)
    if true
    {
        var leaf: Leaf
        other.leaf = ref leaf
    }

    return countIn(ref rows)     // swc-expected-error {{strict_err_ended_view}}
}

func twice()->u64
{
    var row: Row
    let other = same(same(ref row))
    if true
    {
        var leaf: Leaf
        row.leaf = ref leaf
    }

    return countOf(other)     // swc-expected-error {{strict_err_ended_view}}
}

func inPair()->u64
{
    var pair: Pair
    let other = same(secondOf(ref pair))
    if true
    {
        var leaf: Leaf
        pair.second.leaf = ref leaf
    }

    return countOf(other)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the call receives the other part.
func otherPart()->u64
{
    var pair: Pair
    let other = secondOf(ref pair)
    if true
    {
        var leaf: Leaf
        other.leaf = ref leaf
    }

    return countOf(ref pair.first)
}

func otherName()->u64
{
    var pair: Pair
    let other = secondOf(ref pair)
    if true
    {
        var leaf: Leaf
        pair.first.leaf = ref leaf
    }

    return countOf(other)
}
