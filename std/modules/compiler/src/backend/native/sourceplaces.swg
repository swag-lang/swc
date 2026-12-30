#global #[Swag.StrictSafety]
#global internal
#global namespace Native

using Core

// Tells where a byte of the code comes from.
struct Place
{
    file:   u32     // From one, or zero for no source
    line:   u32
    column: u32
}

// Finds the places of the code in the sources, for the debug information.
struct SourcePlaces
{
    #[Swag.View]
    program: *const Native.Program
    firsts:  Array!{u32}             // Position of the first byte of each source
    lines:   Array!{Array!{u32}}     // Offset of each line of each source
}

impl SourcePlaces
{
    func of(program: *const Native.Program)->SourcePlaces
        where result from program
    {
        var result = SourcePlaces{program: program}
        var first  = 0_u32
        for ref source in program.sources
        {
            result.firsts.add(first)
            result.lines.add(indexLines(source.file))
            first += cast(u32, source.file.count()) + 1
        }

        return result
    }

    mtd const placeOf(position: u32)->Place
    {
        // Returns the last value that is not above `wanted`.
        func search(values: *const Array!{u32}, wanted: u32)->u32
        {
            return cast(u32, Swag.max(countFirst(values.toSlice(), deref it <= wanted), 1) - 1)
        }

        if position == NoValue or .firsts.isEmpty()
        {
            return {}
        }

        let source = search(ref .firsts, position)
        let offset = position - .firsts[source]
        if offset > .program.sources[source].file.count()
        {
            return {}
        }

        let line = search(ref .lines[source], offset)
        return Place{source + 1, line + 1, offset - .lines[source][line] + 1}
    }

    // Returns the rows of a function.
    mtd const rowsOf(range: Native.Range)->[..] const Native.LineRow
        where result from .program.code.map.lines
    {
        let rows = ref .program.code.map.lines

        func find(rows: *const Array!{Native.LineRow}, at: u32)->u64
        {
            return countFirst(rows.toSlice(), it.at < at)
        }

        let first = find(rows, range.start)
        let end   = find(rows, range.start + range.size)
        return rows.toSlice()[first until end]
    }

    // Returns the place of the first row of a function that has one.
    mtd const startOf(range: Native.Range)->Place
    {
        for ref row in .rowsOf(range)
        {
            let place = .placeOf(row.position)
            if place.file
            {
                return place
            }
        }

        return {}
    }
}
