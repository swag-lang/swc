#global internal
#global namespace Semantic

using Core

// Gives a trap to the runtime, as for the checks written in the code, once a program has the runtime.
//
// The trap stops the program when nothing looks at it, so that its report is the same with and without a runtime.
const TrapText = """
namespace Swag
{
    struct __TrapSource
    {
        first, path, pathCount, lines, lineCount: u32
    }
    struct __TrapSources
    {
        count, end: u32
    }
    struct __TrapTables
    {
        sources:  maybe *const __TrapSources
        texts:    maybe [..] const string
    }
    var __trapTables: __TrapTables

    #[Swag.Safety(.All, false)]
    func __readTrapNumber(from: [*] const u8, number: *u32)->[*] const u8
    {
        var at    = from
        var shift = 0_u32
        while true
        {
            let byte = at[0]
            deref number |= (cast(u32, byte) & 127) << shift
            shift += 7
            at    += 1
            if byte < 128 { return at }
        }
    }

    #[Swag.Safety(.All, false), Swag.NoInline]
    func __trapped(code, position: u32)
    {
        defer if let forget = __forgetBorrows { forget() }
        let context = Swag.getContext()
        if context.panic == null { return; }

        let sources  = __trapTables.sources
        let texts    = __trapTables.texts
        if sources == null or texts == null { return; }
        var loc: SourceCodeLocation
        if position < sources.end
        {
            let bytes   = cast([*] const u8, sources)
            let records = cast([*] const __TrapSource, bytes + #sizeof(__TrapSources))
            var index   = 0_u32
            while index + 1 < sources.count and position >= records[index + 1].first { index += 1 }

            let source = records[index]
            let place  = position - source.first
            var at     = bytes + source.lines
            var line, start = 0_u32
            for source.lineCount
            {
                var number, distance = 0_u32
                at = __readTrapNumber(at, ref number)
                at = __readTrapNumber(at, ref distance)
                if start + distance > place { break }
                line  += number
                start += distance
            }

            loc.fileName = Swag.makeString(bytes + source.path, source.pathCount)
            loc.lineStart, loc.lineEnd = line + 1
            loc.colStart, loc.colEnd = place - start + 1
        }

        __callHook(texts[code], loc)
    }
}
"""

// A source that [[packSources]] writes.
private struct PackedSource
{
    source: u32            // Its index
    first:  u32            // Position of its first byte
    asked:  u32            // Its first position asked for
    count:  u32            // Number of lines written
    lines:  Array!{u8}     // These lines
}

// Returns the paths of the sources and where their lines start, for what finds a position when a program stops.
//
// It starts with the number of sources and the position after the last one, in 32 bits each. Each source then has
// five numbers: the position of its first byte, the place of its path, its length, the place of its lines, their
// number. The places count from the start of the table. A line is two numbers, what it adds to the index of the
// previous one and to its place in the source, by groups of 7 bits, the lowest first, where the highest bit of a byte
// tells that another one follows.
//
// Unless it is null, `positions` holds in ascending order the only ones that can be asked for. Without it, `isUsed`
// tells which sources they can be in, or is empty for all. At most `workers` threads take part, or one per processor when
// it is zero.
func packSources(sources: [..] const LoweringSource, positions: maybe [..] const u32 = null, isUsed: [..] const bool = [], workers = 0_u32)->Array!{u8}
{
    const HeadSize   = 8_u64
    const RecordSize = 20_u64

    #[Swag.Macro]
    func addNumber(rest: *Array!{u8}, number: u32)
    {
        var left = number
        while left >= 128
        {
            rest.add(cast(u8, left & 127 | 128))
            left >>= 7
        }

        rest.add(cast(u8, left))
    }

    // Finds the sources first, since the places depend on their number.
    var known: Array!{PackedSource}
    var first = 0_u32
    var next  = 0_u32
    for ref source, i in sources
    {
        let end   = first + cast(u32, source.file.count()) + 1
        let start = next
        if positions != null
        {
            while next < positions.count and positions[next] < end
            {
                next += 1
            }
        }

        let isKept = positions == null ? isUsed.count == 0 or isUsed[i] : next != start
        if isKept
        {
            known.add({source: cast(u32, i), first: first, asked: start})
        }

        first = end
    }

    Driver.forEachIndex(known.count, workers, func|ref known, sources, positions|(i: u64)
    {
        let it       = ref known[i]
        let source   = ref sources[it.source]
        let lines    = indexLines(source.file)
        var previous = 0_u32
        var next     = it.asked
        for line, k in lines
        {
            if positions != null
            {
                let end   = k + 1 < lines.count ? it.first + lines[k + 1] : it.first + cast(u32, source.file.count()) + 1
                let start = next
                while next < positions.count and positions[next] < end
                {
                    next += 1
                }

                if next == start
                {
                    continue
                }
            }

            addNumber(ref it.lines, cast(u32, k) - previous)
            addNumber(ref it.lines, line - (it.count ? lines[previous] : 0))
            previous = cast(u32, k)
            it.count += 1
        }
    })

    var result, rest: Array!{u8}
    let base = cast(u32, HeadSize + known.count * RecordSize)
    result.addLittleEndian(cast(u32, known.count))
    result.addLittleEndian(known.isEmpty() ? 0_u32 : first)
    for ref it in known
    {
        let path  = sources[it.source].file.path.toString()
        let place = base + cast(u32, rest.count)
        rest.add(it.lines.toSlice())
        result.addLittleEndian(it.first)
        result.addLittleEndian(base + cast(u32, rest.count))
        result.addLittleEndian(cast(u32, path.count))
        result.addLittleEndian(place)
        result.addLittleEndian(it.count)
        rest.add(cast([..] const u8, path))
    }

    result.add(rest.toSlice())
    return result
}

// Tells which sources the code of a module comes from.
private func findUsedSources(module: *const IrModule, sources: [..] const LoweringSource)->Array!{bool}
{
    var result: #returntype
    var starts: Array!{u32}
    var next = 0_u32
    for ref source in sources
    {
        starts.add(next)
        next += cast(u32, source.file.count()) + 1
    }

    starts.add(next)
    result.resize(sources.count)

    // The code of a function comes from one source, with a few exceptions.
    var first, last = 0_u32
    for ref function in module.functions
    {
        for ref inst in function.code where (inst.position < first or inst.position >= last) and inst.position < next
        {
            var low  = 0_u64
            var high = sources.count
            while high - low > 1
            {
                let middle = (low + high) / 2
                if starts[middle] <= inst.position
                {
                    low = middle
                }
                else
                {
                    high = middle
                }
            }

            result[low] = true
            first       = starts[low]
            last        = starts[low + 1]
        }
    }

    return result
}

// Replaces the empty table of the sources by one that places what can stop the program, once nothing changes the
// code any more. The table goes before the rest of the data. With `hasFaults`, any instruction can.
func placeSources(module: *IrModule, sources: [..] const LoweringSource, hasFaults: bool, workers: u32)
{
    // The positions in each group of functions.
    let threads = workersFor(module, workers)
    var found: Array!{Array!{u32}}
    found.resize((module.functions.count + GroupSize - 1) / GroupSize)
    forEachGroup(module.functions.count, threads, func|module, ref found, hasFaults|(start, end: u64)
    {
        let list = ref found[start / GroupSize]
        var last = NoValue
        for ref function in module.functions[start until end]
        {
            for ref inst in function.code where (hasFaults or canStop(inst.op)) and inst.position != last and inst.position != NoValue
            {
                last = inst.position
                list.add(last)
            }
        }
    })

    var positions: Array!{u32}
    for ref list in found
    {
        positions.add(list.toSlice())
    }

    positions.sort()
    let bytes = packSources(sources, positions.toSlice(), workers: threads)
    let shift = addDataBefore(module, bytes.count, threads)
    let empty = module.sources - 1
    Memory.copy(module.data.storage(), bytes.storage(), bytes.count)

    // The optimizer can have computed the address of the second number.
    forEachGroup(module.functions.count, threads, func|module, empty|(start, end: u64)
    {
        for ref function in module.functions[start until end]
        {
            for ref inst in function.code where inst.op == .GlobalAddress and inst.imm - #wrap empty < 8
            {
                inst.imm -= empty
            }
        }
    })

    for ref it in module.relocations where not it.isFunction and it.target == empty
    {
        it.target = 0
    }

    module.sources = 1
    Swag.assert(shift >= bytes.count)
}

// Writes what [[TrapText]] reads, once the whole program is known, and gives the function to the module.
func linkTraps(program: *Program, sources: [..] const LoweringSource)
{
    let symbol = program.find(runtimeScope(program), program.names.intern("__trapTables"))
    resolveSymbol(program, symbol)
    let table = program.symbols[symbol].value.bits

    // A file gets its table from [[placeSources]]. The empty one is a variable, to be equal to nothing else.
    var isUsed: Array!{bool}
    if not program.isFile
    {
        isUsed = findUsedSources(ref program.module, sources)
    }

    let bytes = packSources(program.isFile ? [] : sources, isUsed: isUsed.toSlice())
    let first = program.addData(bytes.count, 8, isVariable: true)
    Memory.copy(program.module.data.storage() + first, bytes.storage(), bytes.count)

    program.module.sources = first + 1
    program.relocate(table, first)

    // The number of a trap is the place of its text.
    let texts = addTable(program, table + 8, #typeof(IrTrap).values!.count, 16)
    for kind in IrTrap
    {
        let place = texts + cast(u64, cast(u8, kind)) * 16
        let text  = trapText(kind)
        program.relocate(place, program.addText(text))
        program.writeData(place + 8, 8, text.count)
    }

    program.module.trapped = runtimeEntry(program, "__trapped")
}

// Reserves `count` records of `size` bytes, and writes their slice at `offset`.
private func addTable(program: *Program, offset, count, size: u64)->u64
{
    if count == 0
    {
        return 0
    }

    let result = program.addData(count * size, 8)
    program.relocate(offset, result)
    program.writeData(offset + 8, 8, count)
    return result
}
