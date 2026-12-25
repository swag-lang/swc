#global #[Swag.StrictSafety]
#global private
using Core

// A call gives back a variable. What goes, through this result, in a list that the variable owns is in the list of the variable, and ends
// there too. The checker ties the two lists, but not yet what was put in one to the other.

struct Leaf
{
    items: Array!{u64}
    size:  u64
}

struct Run
{
    #[Swag.View]
    list: Array!{*Leaf}
}

struct Row
{
    #[Swag.View]
    leaf: maybe *Leaf
    key:  u64
}

struct Table
{
    rows: Array!{Row}
}

func same(run: *Run)->*Run
    where result from run => run

func sameTable(table: *Table)->*Table
    where result from table => table

func addressInAList()->u64
{
    var first: Run
    let found = same(ref first)
    if true
    {
        var leaf: Leaf
        found.list.add(ref leaf)
    }

    return first.list.count != 0 ? first.list[0].size : 0     // swc-expected-error {{strict_err_ended_view}}
}

func fieldOfARow()->u64
{
    var first: Table
    first.rows.add({null, 1})
    let found = sameTable(ref first)
    if true
    {
        var leaf: Leaf
        if found.rows.count != 0
        {
            found.rows[0].leaf = ref leaf
        }
    }

    if first.rows.count == 0
    {
        return 0
    }

    let shown = first.rows[0].leaf     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.size : 0
}
