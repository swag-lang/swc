#global #[Swag.StrictSafety]
#global private
using Core

struct Grid
{
    prefix: Array!{u32}
    lists: [4] Array!{u32}
    others: [4] Array!{u32}
}

impl Grid
{
    // Wrong: a sibling array does not contain any of the lists that this operation can end.
    mtd clearsWrongClaim(index: u64)
        where ends .others
    {
        .lists[index].clear() // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: every possible list belongs to the field named by the clause.
    mtd clearAt(index: u64)
        where ends .lists
    {
        .lists[index].clear()
    }
}

// The index can select the element shown by this view.
func usesPossibleSibling(index: u64)
{
    var grid: Grid
    grid.lists[1].add(1)
    let contents = grid.lists[1].toSlice()
    grid.clearAt(index)
    discard contents.count // swc-expected-error {{strict_err_ended_view}}
}

// Right: the array in a different field cannot be reached by this index.
func usesUnrelatedField(index: u64)
{
    var grid: Grid
    grid.others[1].add(1)
    let contents = grid.others[1].toSlice()
    grid.clearAt(index)
    discard contents.count
}
