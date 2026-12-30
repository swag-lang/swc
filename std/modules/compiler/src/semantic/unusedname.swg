#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Holds a name declared for nothing, reported before the views of its function are judged.
struct SpareName
{
    function: u32     // In the module
    unused:   UnusedName
}

// Holds the names of the functions that have no other mistake: the ones that they do not use, and the `maybe` that
// nothing needs.
//
// A view that outlives what it shows hides them: its correction can need the name.
struct SpareNames
{
    items: Array!{SpareName}
}

impl SpareNames
{
    mtd add(function: u32, unused: *const Array!{UnusedName})
        where ends .items
    {
        for item in deref unused
        {
            .items.add({function, item})
        }
    }

    // Marks the functions that have one.
    mtd const mark(functions: *Array!{bool}, isMarked: bool)
    {
        for ref item in .items
        {
            functions[item.function] = isMarked
        }
    }
}

// Takes back what was reported for the names of a function, when one of its views is wrong.
func retractUnused(program: *Program, function: u32)
    where ends any DiagnosticList.items
{
    for ref item in program.spare.items where item.function == function
    {
        let unused = item.unused
        let start  = program.units[unused.unit].syntax.tokens.items[unused.token].start
        let list   = program.units[unused.unit].diagnostics()
        for i in reversed(list.items.count) where list.items[i].id == unused.id and list.items[i].start == start
        {
            list.items.removeAt(i)
            list.errorCount -= 1
            program.errors  -= 1
        }
    }
}
