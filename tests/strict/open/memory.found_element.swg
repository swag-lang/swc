#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a call gives an element of a list, a local goes in it, and another function reads the same element, whose address
// comes from the list itself and not from a call.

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

struct Table
{
    rows:  Array!{Row}
    count: u64
}

func fill(table: *Table)
{
    table.count = 1
}

func firstRow(rows: *Array!{Row})->maybe *Row
    where result from rows
{
    if rows.count == 0
    {
        return null
    }

    return ref rows[0]
}

func countOf(row: *const Row)->u64
{
    let leaf = row.leaf
    return leaf ? leaf.count : 0
}

func readByAddress()->u64
{
    var table: Table
    fill(ref table)
    let found = firstRow(ref table.rows)
    if not found or table.rows.count == 0
    {
        return 0
    }

    let same = ref table.rows[0]
    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    return countOf(same)     // swc-expected-error {{strict_err_ended_view}}
}

func readByLoop()->u64
{
    var table: Table
    fill(ref table)
    let found = firstRow(ref table.rows)
    if not found
    {
        return 0
    }

    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    var sum = 0_u64
    for ref row in table.rows
    {
        sum += countOf(row)     // swc-expected-error {{strict_err_ended_view}}
    }

    return sum
}

// Refused today: the list is in the call.
func readInCall()->u64
{
    var table: Table
    fill(ref table)
    let found = firstRow(ref table.rows)
    if not found or table.rows.count == 0
    {
        return 0
    }

    if true
    {
        var leaf: Leaf
        found.leaf = ref leaf
    }

    return countOf(ref table.rows[0])     // swc-expected-error {{strict_err_ended_view}}
}
