#global internal
#global namespace Semantic

using Core

// Tells where each value of the module data starts, and which words hold an address.
struct DataMap
{
    starts:    Array!{u64}     // Offset of each value, in ascending order
    addresses: Array!{u64}     // One bit for each 8 bytes: an address or a distance starts there
    links:     Array!{u64}     // The same, for the addresses alone
    distances: Array!{u64}     // One bit for each 4 bytes: a distance is there
    marks:     Array!{u32}     // Number of the last search that found each value
    search:    u32             // Number of the last search
}

impl DataMap
{
    // Forgets every value.
    mtd clear()
    {
        .starts.clear()
        .addresses.clear()
        .links.clear()
        .distances.clear()
        .marks.clear()
        .search = 0
    }

    // Notes that the data holds an address at `offset`.
    mtd noteAddress(offset: u64)
        where ends .addresses
        where ends .links
    {
        mark(ref .addresses, offset / 8)
        mark(ref .links, offset / 8)
    }

    // Notes that the data holds at `offset` a distance to other data.
    mtd noteDistance(offset: u64)
        where ends .addresses
        where ends .distances
    {
        mark(ref .addresses, offset / 8)
        mark(ref .distances, offset / 4)
    }

    // Returns the first multiple of 8 from `offset` on where an address or a distance can start in the 8 bytes,
    // or `U64.Max`. It can give any larger number when there is none before `end`.
    mtd const nextWord(offset, end: u64)->u64 => nextMark(ref .addresses, offset, end)

    // Returns the same for an address alone.
    mtd const nextLink(offset, end: u64)->u64 => nextMark(ref .links, offset, end)

    private func nextMark(bits: *const Array!{u64}, offset, end: u64)->u64
    {
        var word = offset / 8
        while word < end / 8 + 1 and word / 64 < bits.count
        {
            let rest = bits[word / 64] >> cast(u32, word % 64)
            if rest != 0
            {
                return (word + Swag.trailingZeros(rest)) * 8
            }

            word = (word / 64 + 1) * 64
        }

        return Swag.U64.Max
    }

    // Returns the index of the value that holds byte `offset`.
    mtd const indexOf(offset: u64)->u32
    {
        var first, last = 0_u64
        last = .starts.count
        while last - first > 1
        {
            let middle = (first + last) / 2
            if .starts[middle] <= offset
            {
                first = middle
            }
            else
            {
                last = middle
            }
        }

        return cast(u32, first)
    }

    private func mark(bits: *Array!{u64}, index: u64)
    {
        if index / 64 >= bits.count
        {
            bits.resize(index / 64 + 1)
        }

        bits[index / 64] |= 1_u64 << cast(u32, index % 64)
    }
}

impl Program
{
    // Returns where the first address of the module data starts from `offset` on, or `end` without one before it.
    mtd const nextAddress(offset, end: u64)->u64
    {
        var word = .dataMap.nextLink(offset, end)
        while word < end
        {
            for place in Math.max(word, offset) until Math.min(word + 8, end) where .relocationAt(place) != null
            {
                return place
            }

            word = .dataMap.nextLink(word + 8, end)
        }

        return end
    }
}

// Finds the values of the module data that some functions refer to, those that these refer to, and so on.
//
// `sources` gives the function of the program that each one comes from, or `NoValue`. What is after `limit` is
// not a value of the program. It gives the addresses that these values hold. Unless `withTypes` is set, what a function that
// looks for a type names does not count, as it compares the addresses of the types without reading them.
func reachData(program: *Program, reached: *Array!{IrRelocation}, functions: [..] *const IrFunction, sources: [..] const u32, limit: u64, withTypes = false)
    where ends program.dataMap.marks
    where ends reached
{
    let map = ref program.dataMap
    reached.clear()
    map.marks.resize(map.starts.count)
    map.search += 1

    var waiting: Array!{u32}
    for function, i in functions
    {
        let isSearch = not withTypes and sources[i] != NoValue and looksForTypes(program, program.owners[sources[i]])
        for ref inst in function.code where inst.op == .GlobalAddress and (inst.imm < limit or sources[i] != NoValue)
        {
            if not isSearch or not program.infos.types.contains(inst.imm)
            {
                reach(program, ref waiting, inst.imm)
            }
        }
    }

    while not waiting.isEmpty()
    {
        let index = waiting.popBack()
        let start = map.starts[index]
        let end   = index + 1 < map.starts.count ? map.starts[index + 1] : program.module.data.count
        readAddresses(program, reached, ref waiting, start, end)
    }
}

// Adds a value to those whose addresses must be read, once.
private func reach(program: *Program, waiting: *Array!{u32}, offset: u64)
{
    let map   = ref program.dataMap
    let index = map.indexOf(offset)
    if map.marks[index] != map.search
    {
        map.marks[index] = map.search
        waiting.add(index)
    }
}

private func readAddresses(program: *Program, reached: *Array!{IrRelocation}, waiting: *Array!{u32}, start, end: u64)
{
    let map  = ref program.dataMap
    var word = map.nextWord(start, end)
    while word < end
    {
        for offset in Math.max(word, start) until Math.min(word + 8, end)
        {
            let known = program.relocationAt(offset)
            if known != null
            {
                reached.add(deref known)
                if not known.isFunction
                {
                    reach(program, waiting, known.target)
                }

                break
            }

            let half = offset / 4
            if offset % 4 == 0 and
               half / 64 < map.distances.count and
               (map.distances[half / 64] >> cast(u32, half % 64)) & 1 != 0
            {
                let distance = cast #wrap (s32, program.readData(offset, 4))
                reach(program, waiting, cast #wrap (u64, cast(s64, offset + 4) + distance))
            }
        }

        word = map.nextWord(word + 8, end)
    }
}
