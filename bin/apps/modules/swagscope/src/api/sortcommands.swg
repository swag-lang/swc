#global internal
#global namespace Viewer

using Core, Gui

// Named values a command that sorts by a column reads.
struct SortOptions
{
    #[CommandLine.ArgParams(help: "Number of the column, from 1.")]
    column: u32

    #[CommandLine.ArgParams(help: "Sort from the largest to the smallest. Without it, the order of a sorted column is reversed.")]
    descending: bool
}

func sortColumnArguments(arguments: [..] const string, count: u64, current: u32, descending: bool)->{column: u32, descending: bool}
{
    var options: SortOptions
    let parsed = catch CommandLine.parse(ref options, arguments) { return {Swag.U32.Max, false}; }
    if not options.column or options.column > count
    {
        return {Swag.U32.Max, false}
    }

    let column = options.column - 1
    return {column, parsed.isSet(ref options.descending) ? options.descending : column == current and not descending}
}

func describeColumnSort(entries: *LensEntries, id: WndId, name: string, index: u64, selected, descending: bool)
{
    let texts  = appStrings()
    let column = Format.toString("--column=%", index + 1)
    let up     = Format.toString("% · %", name, texts.cmd_SortAscending)
    let down   = Format.toString("% · %", name, texts.cmd_SortDescending)
    entries.addInvocation(id, [column.toString(), "--descending=false"], up, .Sort, checked: selected and not descending)
    entries.addInvocation(id, [column.toString(), "--descending=true"], down, .Sort, checked: selected and descending)
}
