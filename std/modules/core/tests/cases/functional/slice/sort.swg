#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var backing: [2] s32 = [7, 9]
    let empty = backing[until 0]
    Slice.sort(empty)
    Slice.sort(empty, func(lhs, rhs: s32)->s32 => rhs <=> lhs)
    Swag.require(Slice.isSorted(empty) and backing == [7, 9])

    var single: [1] s32 = [42]
    Slice.sort(single)
    Slice.sort(single, descending: true)
    Swag.require(single[0] == 42 and Slice.isSorted(single))
}

#test
{
    let backing: [1] s32 = [42]
    let empty = backing[until 0]

    Swag.require(Slice.isSorted(empty))
    Swag.require(Slice.isSorted(empty, func(lhs, rhs: s32)->s32 => rhs <=> lhs))
}

#test
{
    let values: [1] s32 = [7]

    Swag.require(Slice.isSorted(values))
    Swag.require(Slice.isSorted(values, func(lhs, rhs: s32)->s32 => rhs <=> lhs))
}

#test
{
    let sorted:     [5] s32 = [1, 2, 2, 3, 5]
    let unsorted:   [5] s32 = [1, 3, 2, 4, 5]
    let descending: [5] s32 = [9, 7, 4, 4, 1]

    Swag.require(Slice.isSorted(sorted))
    Swag.require(not Slice.isSorted(unsorted))
    Swag.require(Slice.isSorted(descending, func(lhs, rhs: s32)->s32 => rhs <=> lhs))
}

#test
{
    var values: [5] s32 = [5, 1, 4, 2, 3]
    Slice.sort(values)

    let expected: [5] s32 = [1, 2, 3, 4, 5]
    Swag.require(Slice.equals(values, expected))
    Swag.require(Slice.isSorted(values))

    Slice.reverse(values)
    let reversed: [5] s32 = [5, 4, 3, 2, 1]
    Swag.require(Slice.equals(values, reversed))
    Swag.require(Slice.isSorted(values, func(lhs, rhs: s32)->s32 => rhs <=> lhs))
}

#test
{
    var values: [12] s32 = [9, 4, 7, 3, 8, 2, 6, 1, 5, 0, 11, 10]
    Slice.sort(values, descending: true)

    let expected: [12] s32 = [11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]
    Swag.require(Slice.equals(values, expected))
    Swag.require(Slice.isSorted(values, func(lhs, rhs: s32)->s32 => rhs <=> lhs))
}

#test
{
    var values: [4] string = ["pear", "x", "fig", "ok"]
    Slice.sort(values, func(left, right: string)->s32 => left.count <=> right.count)

    let expected: [4] string = ["x", "ok", "fig", "pear"]
    Swag.require(Slice.equals(values, expected))
}

// Number of comparisons Slice.sort needs for 'values', which the sort must leave ordered.
func countedSortCompares(values: [..] s32)->u64
{
    var compares = 0_u64
    Slice.sort(values, func|counter = ref compares|(x, y: s32)->s32
    {
        deref counter += 1
        return x <=> y
    })

    Swag.require(Slice.isSorted(values))
    return compares
}

// An input that is already ordered, or exactly reversed, must not cost the quadratic case.
// Both are what a caller produces by re-sorting a list it sorted a moment ago.
#test
{
    const Count       = 2000_u64
    const MaxCompares = 20 * Count

    var ascending: Core.Array!{s32}
    var reversed:  Core.Array!{s32}
    var equal:     Core.Array!{s32}
    for i in Count
    {
        ascending.add(cast(s32, i))
        reversed.add(cast(s32, (Count - i)))
        equal.add(7)
    }

    Swag.require(countedSortCompares(ascending.toSlice()) < MaxCompares)
    Swag.require(countedSortCompares(reversed.toSlice()) < MaxCompares)
    Swag.require(countedSortCompares(equal.toSlice()) < MaxCompares)
}

// A rotated ordered range can skew successive partitions. An organ pipe exercises the heap
// fallback and checks that equal keys survive the move.
#test
{
    const Count       = 4096_u64
    const MaxCompares = 48 * Count

    for rotated in [true, false]
    {
        var values: Core.Array!{s32}
        for index in Count
        {
            let value = rotated ? (index + Count / 2) % Count : Core.Math.min(index, Count - index)
            values.add(cast(s32, value))
        }

        Swag.require(countedSortCompares(values.toSlice()) < MaxCompares)
        for value, index in values
        {
            let expected = rotated ? index : (index + 1) / 2
            Swag.require(value == cast(s32, expected))
        }
    }
}

// Random inputs with many equal keys, at lengths around the insertion-run cut and across
// several partition rounds, must come out ordered with every value kept. Owning strings check
// that the values the sort moves are relocated, never copied or lost.
#test
{
    const Lengths = [0_u64, 1, 2, 3, 10, 11, 12, 13, 15, 16, 17, 18, 31, 32, 33, 64, 300]
    const Words   = ["a", "bb", "ccc", "dddd", "eeeee"]

    var seed = 0x2545F491_u32
    for length in Lengths
    {
        for distinct in [1_u32, 3, 5, 1000]
        {
            var ascending:  Core.Array!{s32}
            var descending: Core.Array!{s32}
            var words:      Core.Array!{Core.String}
            var counts:     [1000] u64
            var wordCounts: [5] u64
            for _ in length
            {
                seed *= #wrap 1664525
                seed += #wrap 1013904223
                let value = cast(s32, (seed >> 8) % distinct)
                ascending.add(value)
                descending.add(value)
                counts[value] += 1

                let word = cast(u64, value) % Words.count
                words.add(Core.String.from(Words[word]))
                wordCounts[word] += 1
            }

            Slice.sort(ascending.toSlice())
            Slice.sort(descending.toSlice(), descending: true)
            Slice.sort(words.toSlice(), func(left, right: Core.String)->s32 => left.count <=> right.count)

            Swag.require(Slice.isSorted(ascending.toSlice()))
            Swag.require(Slice.isSorted(descending.toSlice(), func(lhs, rhs: s32)->s32 => rhs <=> lhs))
            for i in length
            {
                Swag.require(ascending[i] == descending[length - 1 - i])
                counts[ascending[i]] -= 1

                let word = words[i].count - 1
                Swag.require(words[i] == Words[word])
                Swag.require(i == 0 or words[i - 1].count <= words[i].count)
                wordCounts[word] -= 1
            }

            for count in counts
            {
                Swag.require(count == 0)
            }

            for count in wordCounts
            {
                Swag.require(count == 0)
            }
        }
    }
}

struct SortKeyed
{
    key:   s32
    index: u64
}

// Every length on both sides of the 16-value insertion run, in each input shape that reaches a
// different path: already ordered, reversed, all equal, and an organ pipe whose smallest values
// sit at both ends. Natural orders and a caller's comparison on a field must agree, and the
// final pass must never shift a value past the start of the slice.
#test
{
    for length in 41
    {
        for shape in 4
        {
            var values: Core.Array!{s32}
            var keyed:  Core.Array!{SortKeyed}
            for i in length
            {
                var value: s32
                switch shape
                {
                case 0:  value = cast(s32, i)
                case 1:  value = cast(s32, length - i)
                case 2:  value = 3
                default: value = cast(s32, i < length / 2 ? i : length - i)
                }

                values.add(value)
                keyed.add(SortKeyed{key: value, index: i})
            }

            var descending: Core.Array!{s32}
            descending.add(values.toSlice())

            Slice.sort(values.toSlice())
            Slice.sort(descending.toSlice(), descending: true)
            Slice.sort(keyed.toSlice(), func(left, right: SortKeyed)->s32 => right.key <=> left.key)

            Swag.require(Slice.isSorted(values.toSlice()))
            for i in length
            {
                Swag.require(descending[i] == values[length - 1 - i])
                Swag.require(keyed[i].key == descending[i])
            }

            // Each original position survives once: the sort moves values, it never duplicates them.
            var seen: [41] bool
            for item in keyed
            {
                Swag.require(not seen[item.index])
                seen[item.index] = true
            }
        }
    }
}

struct SortRow
{
    cells: [5] u32
}

struct SortNames
{
    key:   u32
    names: [5] Core.String
}

struct SortGrid
{
    key:   u32
    names: [2] [2] Core.String
}

// An element that is an array, or holds one, is moved whole by the sort, at lengths that take the insertion pass alone and the partitions
// too. An element of more than four values is a long array, whose own values the strict checker does not tell apart.
#test
{
    for length in [12_u64, 100]
    {
        var rows:   Core.Array!{#type [5] u32}
        var bytes:  Core.Array!{#type [32] u8}
        var grids:  Core.Array!{#type [2] [5] u64}
        var boxed:  Core.Array!{SortRow}
        var owners: Core.Array!{#type [5] Core.String}
        var named:  Core.Array!{SortNames}
        var tables: Core.Array!{SortGrid}
        for i in length
        {
            let key = cast(u32, (i * 37) % length)

            var row: [5] u32 = [0, 1, 2, key, 4]
            rows.add(row)

            var buffer: [32] u8
            buffer[31] = cast(u8, key)
            bytes.add(buffer)

            var grid: [2] [5] u64
            grid[1][4] = key
            grids.add(grid)

            boxed.add(SortRow{cells: row})

            var texts: [5] Core.String
            for _ in key
            {
                texts[4].append("a")
            }

            owners.add(#move texts)

            var item: SortNames
            item.key = key
            for _ in key
            {
                item.names[4].append("a")
            }

            named.add(#move item)

            var table: SortGrid
            table.key = key
            for _ in key
            {
                table.names[1][1].append("a")
            }

            tables.add(#move table)
        }

        Slice.sort(rows.toSlice(), func(a, b: [5] u32)->s32 => a[3] <=> b[3])
        bytes.sort(func(a, b: [32] u8)->s32 => a[31] <=> b[31])
        Slice.sort(grids.toSlice(), func(a, b: [2] [5] u64)->s32 => a[1][4] <=> b[1][4])
        Slice.sort(boxed.toSlice(), func(a, b: SortRow)->s32 => a.cells[3] <=> b.cells[3])
        Slice.sort(owners.toSlice(), func(a, b: [5] Core.String)->s32 => a[4].count <=> b[4].count)
        named.sort(func(a, b: SortNames)->s32 => a.key <=> b.key)
        Slice.sort(tables.toSlice(), func(a, b: SortGrid)->s32 => a.key <=> b.key)

        Swag.require(Slice.isSorted(rows.toSlice(), func(a, b: [5] u32)->s32 => a[3] <=> b[3]))
        for i in length
        {
            Swag.require(rows[i][3] == cast(u32, i) and rows[i][4] == 4)
            Swag.require(bytes[i][31] == cast(u8, i))
            Swag.require(grids[i][1][4] == i)
            Swag.require(boxed[i].cells[3] == cast(u32, i))
            Swag.require(owners[i][4].count == i)
            Swag.require(named[i].key == cast(u32, i) and named[i].names[4].count == i)
            Swag.require(tables[i].key == cast(u32, i) and tables[i].names[1][1].count == i)
        }
    }
}
