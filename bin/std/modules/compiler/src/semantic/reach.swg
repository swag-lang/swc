#global internal
#global namespace Semantic

using Core

// Tells where each value of the module data starts, and which words hold an address.
struct DataMap
{
    starts:    Array!{u64}     // Offset of each value, in ascending order
    addresses: Array!{u64}     // One bit for each 8 bytes: an address or a distance starts there
    distances: Array!{u64}     // One bit for each 4 bytes: a distance is there
    marks:     Array!{u32}     // Number of the last search that found each value
    search:    u32             // Number of the last search
}

// Holds the data that some functions can reach.
struct ReachedData
{
    parts:     Array!{IrVariable}       // Values
    addresses: Array!{IrRelocation}     // Addresses that they hold
    far:       Array!{IrRelocation}     // Addresses that they hold of what is left out
}

// Added to the address of what is too far to be given to an evaluation, so that nothing can access it there.
const FarAway = 1_u64 << 60

impl DataMap
{
    // Forgets every value.
    mtd clear()
    {
        .starts.clear()
        .addresses.clear()
        .distances.clear()
        .marks.clear()
        .search = 0
    }

    // Notes that the data holds an address at `offset`.
    mtd noteAddress(offset: u64) { mark(ref .addresses, offset / 8) }

    // Notes that the data holds at `offset` a distance to other data.
    mtd noteDistance(offset: u64)
    {
        mark(ref .addresses, offset / 8)
        mark(ref .distances, offset / 4)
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

// Finds the values of the module data that some functions refer to, those that these refer to, and so on.
//
// `sources` gives the function of the program that each one comes from, or `NoValue`. What is after `limit` is
// not a value of the program. Past `depth` addresses, what they refer to is left out.
func reachData(program: *Program, reached: *ReachedData, functions: [..] const IrFunction, sources: [..] const u32, limit: u64, depth = Swag.U32.Max)
{
    let map = ref program.dataMap
    reached.parts.clear()
    reached.addresses.clear()
    reached.far.clear()
    map.marks.resize(map.starts.count)
    map.search += 1

    var waiting, next: Array!{u32}
    var rest = depth
    for ref function, i in functions
    {
        // What compares the types that it knows needs all of them.
        let isSearch = sources[i] != NoValue and looksForTypes(program, program.owners[sources[i]])
        rest = isSearch ? Swag.U32.Max : rest
        for ref inst in function.code where inst.op == .GlobalAddress and (inst.imm < limit or sources[i] != NoValue)
        {
            if not isSearch or not program.infos.types.contains(inst.imm)
            {
                reach(program, ref waiting, inst.imm)
            }
        }
    }

    // The compiler reads it.
    let place = contextPlace(program, "__messageKind")
    if place != Swag.U64.Max
    {
        reach(program, ref waiting, place)
    }

    while not waiting.isEmpty() or not next.isEmpty()
    {
        if waiting.isEmpty()
        {
            waiting = #move next
            rest    -= 1
        }

        let index = waiting.popBack()
        let start = map.starts[index]
        let end   = index + 1 < map.starts.count ? map.starts[index + 1] : program.module.data.count
        reached.parts.add(IrVariable{start, end - start})
        readAddresses(program, reached, ref waiting, rest == Swag.U32.Max ? ref waiting : rest != 0 ? ref next : null, start, end)
    }

    if depth != Swag.U32.Max
    {
        var kept = 0_u64
        for address in reached.addresses
        {
            if address.isFunction or map.marks[map.indexOf(address.target)] == map.search
            {
                reached.addresses[kept] = address
                kept += 1
            }
            else
            {
                reached.far.add(address)
            }
        }

        reached.addresses.resize(kept)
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

// Adds one value, then what its distances refer to to `waiting`, and what its addresses refer to to `next`.
private func readAddresses(program: *Program, reached: *ReachedData, waiting: *Array!{u32}, next: maybe *Array!{u32}, start, end: u64)
{
    let map  = ref program.dataMap
    var word = start / 8
    while word * 8 < end and word / 64 < map.addresses.count
    {
        let rest = map.addresses[word / 64] >> cast(u32, word % 64)
        if rest == 0
        {
            word = (word / 64 + 1) * 64
            continue
        }

        word += Swag.trailingZeros(rest)
        for offset in word * 8 until word * 8 + 8 where offset >= start and offset < end
        {
            let known = program.relocationAt(offset)
            if known != null
            {
                reached.addresses.add(deref known)
                if next and not known.isFunction
                {
                    reach(program, next, known.target)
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

        word += 1
    }
}
