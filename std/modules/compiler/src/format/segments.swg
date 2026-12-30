#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Sorts texts that are ranges of pieces, such as statements or list items.
//
// Each position keeps the gap before it and what separates it from the next one, so line breaks and
// commas do not move.
struct SegmentSorter
{
    ranges: Array!{PieceRange}
    keys:   Array!{TextSpan}

    private
    {
        order:  Array!{u32}
        pieces: Array!{Piece}
        gaps:   Array!{Gap}
    }
}

impl SegmentSorter
{
    mtd clear()
        where ends .keys
        where ends .ranges
    {
        .ranges.clear()
        .keys.clear()
    }

    // Sorts the ranges by key. Equal keys keep their order.
    mtd sort(model: *Model, ignoreCase: bool)
        where ends .gaps
        where ends .order
        where ends .pieces
        where ends model
    {
        .order.clear()
        var isSorted = true
        for i in cast(u32, .ranges.count)
        {
            var at = .order.count
            while at != 0 and compareKeys(model.view(.keys[.order[at - 1]]), model.view(.keys[i]), ignoreCase) > 0
            {
                at       -= 1
                isSorted = false
            }

            .order.insertAt(at, i)
        }

        if not isSorted
        {
            .move(model)
            model.computeBrackets()
        }
    }

    private mtd move(model: *Model)
    {
        let first = .ranges[0].first
        .pieces.clear()
        .gaps.clear()
        for i in first until .ranges.back().last + 1
        {
            .pieces.add(model.pieces[i])
            .gaps.add(model.gaps[i])
        }

        var write = first
        for source, position in .order
        {
            let range = .ranges[source]
            for i in range.first until range.last + 1
            {
                let gap = i == range.first ? .ranges[position].first : i
                model.pieces[write] = .pieces[i - first]
                model.gaps[write]   = .gaps[gap - first]
                write += 1
            }

            if position + 1 == .order.count
            {
                break
            }

            for i in .ranges[position].last + 1 until .ranges[position + 1].first
            {
                model.pieces[write] = .pieces[i - first]
                model.gaps[write]   = .gaps[i - first]
                write += 1
            }
        }
    }
}

private func compareKeys(left, right: string, ignoreCase: bool)->s32
{
    for i in Math.min(left.count, right.count)
    {
        let a = ignoreCase ? Latin1.toLower(left[i]) : left[i]
        let b = ignoreCase ? Latin1.toLower(right[i]) : right[i]
        if a != b
        {
            return a <=> b
        }
    }

    return left.count <=> right.count
}
