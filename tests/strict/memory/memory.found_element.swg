#global #[Swag.StrictSafety]
#global private
using Core

// A call gives an element of a list, a local goes in it, and the same element is read by an address that comes from the list itself and not from
// a call.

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
    for ref row in table.rows     // swc-expected-error {{strict_err_ended_view}}
    {
        sum += countOf(row)
    }

    return sum
}

// The list is in the call.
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

// Right: the element receives something that lasts.
func readsWhatLasts()->u64
{
    var table: Table
    var leaf:  Leaf
    fill(ref table)
    let found = firstRow(ref table.rows)
    if not found or table.rows.count == 0
    {
        return 0
    }

    found.leaf = ref leaf
    return countOf(ref table.rows[0])
}

// Right: nothing goes in the list.
func readsBoth(table: *Table)->u64
{
    let found = firstRow(ref table.rows)
    if not found or table.rows.count == 0
    {
        return 0
    }

    return countOf(found) + countOf(ref table.rows[0])
}

// The element that a call gave ends with the list, as the other one.
func readsAfterTheList(table: *Table)->u64
    where ends table.rows
{
    let found = firstRow(ref table.rows)
    table.rows.clear()
    return found ? countOf(found) : 0     // swc-expected-error {{strict_err_ended_view}}
}
