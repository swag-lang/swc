#global internal
#global namespace Semantic

using Core

// Text of an assertion that does not hold.
struct TrapMessage
{
    position: u32     // Position of the trap
    text:     u32     // Place of the text in the module data
    count:    u32
}

// Gives a trap to the runtime, as `swc` does for the checks it writes, once a program has the runtime.
//
// The trap stops the program when nothing looks at it, so that its report is the same with and without a runtime.
const TrapText = """
namespace Swag
{
    struct __TrapSource
    {
        first, path, pathCount, lines, lineCount: u32
    }
    struct __TrapMessage
    {
        text:     string
        position: u64
    }
    struct __TrapTables
    {
        sources:  maybe [..] const __TrapSource
        messages: maybe [..] const __TrapMessage
        texts:    maybe [..] const string
        end:      u64
    }
    var __trapTables: __TrapTables

    #[Swag.Safety(.All, false), Swag.NoInline]
    func __trapped(code, position: u32)
    {
        let context = Swag.getContext()
        if context.panic == null { return; }

        let sources  = __trapTables.sources
        let messages = __trapTables.messages
        let texts    = __trapTables.texts
        if sources == null or texts == null { return; }
        var message = texts[code]
        if messages != null
        {
            for item in messages
            {
                if item.position == position { message = item.text; break }
            }
        }

        var loc: SourceCodeLocation
        for source in sources
        {
            if position < source.first or position >= __trapTables.end { break }
            let bytes = cast([*] const u8, sources.buffer)
            let lines = cast([*] const u32, bytes + source.lines)
            let place = position - source.first
            var low   = 0_u32
            var high  = source.lineCount
            while high - low > 1
            {
                let middle = (low + high) / 2
                if lines[middle] <= place { low = middle }
                else { high = middle }
            }

            loc.fileName = Swag.makeString(bytes + source.path, source.pathCount)
            loc.lineStart, loc.lineEnd = low + 1
            loc.colStart, loc.colEnd = place - lines[low] + 1
        }

        __callHook(message, loc)
    }
}
"""

// Keeps the text of an assertion, which is given where the trap that follows stops. Returns false when only the
// running program knows it.
func noteMessage(body: *Body, message: Operand)->bool
{
    if message.kind != .Data
    {
        return false
    }

    body.program.messages.add({body.builder.position, cast(u32, message.bits), cast(u32, message.count)})
    return true
}

// Stops with a text that only the running program knows.
func panicWith(body: *Body, message: Operand, node: NodeId)
{
    let program = body.program
    discard loadProcess(program)
    let host = Operand.value(Native.U64, hostContext(body))
    let text = convert(body, message, program.types.withFlags(Native.String, .Maybe), node)
    discard callLibrary(body, "__panic", [host, text, expressionLocation(body, node)], node)
}

// Returns the paths of the sources and where their lines start, for what finds a position when a program stops.
//
// Each source has five numbers of 32 bits: the position of its first byte, the place of its path, its length, the
// place of its lines, their number. The places count from the first record. A source that the code of `module` does
// not come from has a single line.
func packSources(module: *const IrModule, sources: [..] const LoweringSource)->Array!{u8}
{
    const RecordSize = 20_u32

    let isUsed = findUsedSources(module, sources)
    var result, rest: Array!{u8}
    var first  = 0_u32
    for ref source, i in sources
    {
        var lines: Array!{u32}
        if isUsed[i]
        {
            lines = indexLines(source.file)
        }
        else
        {
            lines.add(0_u32)
        }

        let base = cast(u32, sources.count) * RecordSize
        result.addLittleEndian(first)
        result.addLittleEndian(cast(u32, base + rest.count + lines.count * 4))
        result.addLittleEndian(cast(u32, source.file.path.count))
        result.addLittleEndian(cast(u32, base + rest.count))
        result.addLittleEndian(cast(u32, lines.count))
        for line in lines
        {
            rest.addLittleEndian(line)
        }

        rest.add(cast([..] const u8, source.file.path.toString()))
        rest.resize((rest.count + 3) & ~3_u64)
        first += cast(u32, source.file.count()) + 1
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

// Writes what [[TrapText]] reads, once the whole program is known, and gives the function to the module.
func linkTraps(program: *Program, sources: [..] const LoweringSource)
{
    let symbol = program.find(runtimeScope(program), program.names.intern("__trapTables"))
    resolveSymbol(program, symbol)
    let table = program.symbols[symbol].value.bits
    let bytes = packSources(ref program.module, sources)
    let first = program.addData(bytes.count, 8)
    Memory.copy(program.module.data.storage() + first, bytes.storage(), bytes.count)

    var base = 0_u64
    for ref source in sources
    {
        base += source.file.count() + 1
    }

    program.module.sources = first + 1
    program.relocate(table, first)
    program.writeData(table + 8, 8, sources.count)
    program.writeData(table + 48, 8, base)
    let messages = addTable(program, table + 16, program.messages.count, 24)
    for item, i in program.messages
    {
        let place = messages + i * 24
        program.relocate(place, item.text)
        program.writeData(place + 8, 8, item.count)
        program.writeData(place + 16, 8, item.position)
    }

    // The number of a trap is the place of its text.
    let texts = addTable(program, table + 32, #typeof(IrTrap).values!.count, 16)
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
