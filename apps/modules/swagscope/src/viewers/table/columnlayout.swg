#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Table

using Core

// How the columns of a table are presented: which ones, in what order, how wide, and how many
// stay in place. Columns are named by their index in the file throughout.
struct ColumnLayout
{
    order:  Array!{u32}      // Every column, in the order presented.
    hidden: Array!{bool}     // Whether each column is left out.
    widths: Array!{f32}      // Width chosen for each column; zero fits its content.
    frozen: u32              // Leading presented columns that stay in place.
}

impl ColumnLayout
{
    // Follows the number of columns of the file, a new column coming last.
    mtd resize(count: u64)
        where ends .hidden
        where ends .order
        where ends .widths
        where ends me
    {
        if count < .order.count
        {
            deref me = {}
        }

        for column in .order.count until count
        {
            .order.add(cast(u32, column))
        }

        .hidden.resize(count)
        .widths.resize(count)
    }

    // Returns the presented columns, in order.
    mtd const shown()->Array!{u32}
    {
        var result: #returntype
        for column in .order where not .hidden[column]
        {
            result.add(column)
        }

        return result
    }

    mtd const hiddenCount()->u64
    {
        var result: u64
        for hidden in .hidden where hidden
        {
            result += 1
        }

        return result
    }

    // Returns the place of `column` among the presented columns, or `Swag.U32.Max` when hidden.
    mtd const placeOf(column: u32)->u32
    {
        for shown, place in .shown() where shown == column
        {
            return cast(u32, place)
        }

        return Swag.U32.Max
    }

    // Reports whether every column stands where the file puts it.
    mtd const isNatural()->bool
    {
        for column, place in .order where column != place or .hidden[column]
        {
            return false
        }

        return true
    }

    // Shows or hides `column`, and reports whether that changed anything. One column always stays.
    mtd setShown(column: u32, shown: bool)->bool
    {
        if column >= .hidden.count or
           .hidden[column] != shown or
           (not shown and .hiddenCount() + 1 == .order.count)
        {
            return false
        }

        // A frozen column that leaves or returns takes its place in the frozen group with it.
        if not shown and .placeOf(column) < .frozen
        {
            .frozen -= 1
        }

        .hidden[column] = not shown
        if shown and .placeOf(column) < .frozen
        {
            .frozen += 1
        }

        return true
    }

    mtd showAll()->bool
    {
        var changed = false
        for column in .order
        {
            changed = .setShown(column, true) or changed
        }

        return changed
    }

    // Moves a presented column to `place` among the presented ones; past the last one is the end.
    mtd move(column, place: u32)->bool
        where ends .order
    {
        let shown = .shown()
        let from  = .placeOf(column)
        let goal  = Math.min(place, cast(u32, shown.count - 1))
        if from == Swag.U32.Max or from == goal
        {
            return false
        }

        // The hidden columns keep their neighbours: only the column now at `goal` gives way.
        let target = Slice.findLinear(.order.toSlice(), shown[goal])
        .order.removeAtOrdered(Slice.findLinear(.order.toSlice(), column))
        .order.insertAt(target, column)
        return true
    }

    mtd setFrozen(count: u32)->bool
    {
        let wanted  = Math.min(count, cast(u32, .order.count - .hiddenCount()))
        let changed = wanted != .frozen
        .frozen = wanted
        return changed
    }

    // Gives every column back its place and its fitted width.
    mtd reset()
        where ends .hidden
        where ends me
    {
        let count = .order.count
        deref me = {}
        .resize(count)
    }
}
