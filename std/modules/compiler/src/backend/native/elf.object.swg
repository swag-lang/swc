#global internal
#global namespace Elf

using Core

// Writes a relocatable object.
//
// Its sections are `.text`, `.rodata` for the constants of the code, and one section for the module
// data. The data is never split, since the code can go from any byte of it to any other.
func writeObject(program: *const Native.Program)->Array!{u8} fail
{
    // The linker only knows how to write a whole address.
    try Native.requireMoving(program.module, 0)

    // The symbols of the first sections have the same numbers as the sections.
    const Text      = 1_u32
    const Constants = 2_u32
    const Data      = 3_u32

    let code   = ref program.code
    let module = program.module
    let data   = ref module.data
    var out: Writer
    out.bytes.reserve(data.count + code.text.count + code.constants.count * 8 + 4096 +
                      (code.relocations.count + module.relocations.count) * RelaSize +
                      (code.functions.count + program.imports.count) * (SymbolSize + 32))
    out.zeros(HeaderSize)
    out.sections.add(Section{align: 0})

    out.align(Native.LinkedAlign)
    var start = out.size()
    out.copy(code.text.storage(), code.text.count)
    discard out.endSection(Section{name: ".text", type: .Program, flags: .Allocated | .Instructions, align: Native.LinkedAlign}, start)

    out.align(16)
    start = out.size()
    out.copy(code.constants.storage(), code.constants.count * 8)
    discard out.endSection(Section{name: ".rodata", type: .Program, flags: .Allocated, align: 16}, start)

    out.align(module.dataAlign)
    start = out.size()
    let isConstant   = data.count and program.constantSize == data.count
    let hasAddresses = module.relocations.count != 0
    if not isConstant and not filledSize(module)
    {
        out.sections.add(Section{name: ".bss", type: .Zeros, flags: .Allocated | .Writable, offset: start, size: data.count, align: module.dataAlign})
    }
    else
    {
        // Constants with addresses are written by the loader of a library, then protected.
        let isWritable = not isConstant or hasAddresses
        let name       = not isConstant ? ".data" : hasAddresses ? ".data.rel.ro" : ".rodata.data"
        out.copy(data.storage(), data.count)
        discard out.endSection(Section{name: name, type: .Program, flags: isWritable ? .Allocated | .Writable : .Allocated, align: module.dataAlign}, start)
    }

    // The debug sections follow each other: the abbreviations, the functions, the lines, then the ranges.
    let frames = cast(u32, out.sections.count)
    var table: Dwarf.FrameTable
    if program.hasUnwind
    {
        table = Dwarf.buildFrames(code)
        out.align(8)
        start = out.size()
        out.copy(table.bytes.storage(), table.bytes.count)
        discard out.endSection(Section{name: ".eh_frame", type: .Program, flags: .Allocated, align: 8}, start)
    }

    let abbreviations = cast(u32, out.sections.count)
    var debug: Dwarf.DebugInfo
    var named: Array!{u32}
    named.add([Text, Constants, Data])
    if program.sources.count
    {
        debug = out.debugInfo(program, 0, 0)
        named.add([abbreviations, abbreviations + 2])
        if not debug.ranges.isEmpty()
        {
            named.add(abbreviations + 3)
        }
    }

    let symbols     = cast(u32, out.sections.count)
    let firstImport = out.symbols(program, Text, 0, named.toSlice())
    if code.relocations.count
    {
        out.align(8)
        start = out.size()
        for ref it in code.relocations
        {
            switch it.kind
            {
            case .Constants: out.rela(it.offset, Constants, .Distance, it.addend)
            case .Data:      out.rela(it.offset, Data, .Distance, it.addend)
            case .Import:    out.rela(it.offset, firstImport + it.target, .SlotDistance, it.addend)
            case .Image, .Loaded, .Protected, .ProtectedLimit, .Linked, .FixedData, .FixedCode: unreachable
            }
        }

        discard out.endSection(Section{name: ".rela.text", type: .Rela, flags: .InfoIsLink, link: symbols, info: Text, align: 8, entry: RelaSize}, start)
    }

    if hasAddresses
    {
        out.align(8)
        start = out.size()
        for ref it in module.relocations
        {
            let target = it.isFunction ? cast(u64, code.functions[it.target].start) : it.target
            out.rela(it.offset, it.isFunction ? Text : Data, .Address, cast(s64, target))
        }

        discard out.endSection(Section{name: ".rela.data", type: .Rela, flags: .InfoIsLink, link: symbols, info: Data, align: 8, entry: RelaSize}, start)
    }

    func addSection(out: *Writer, name: string, symbols, target: u32, start: u64)
    {
        discard out.endSection(Section{name: name, type: .Rela, flags: .InfoIsLink, link: symbols, info: target, align: 8, entry: RelaSize}, start)
    }

    // Adds a list that holds one function.
    func addCalled(out: *Writer, name, fields: string, type: SectionType, symbols: u32, function: u64)
    {
        out.align(8)
        var start = out.size()
        out.zeros(8)
        let list = cast(u32, out.sections.count)
        discard out.endSection(Section{name: name, type: type, flags: .Allocated | .Writable, align: 8, entry: 8}, start)
        start = out.size()
        out.rela(0, Text, .Address, cast(s64, function))
        discard out.endSection(Section{name: fields, type: .Rela, flags: .InfoIsLink, link: symbols, info: list, align: 8, entry: RelaSize}, start)
    }

    if program.hasUnwind
    {
        out.align(8)
        start = out.size()
        for ref it in table.fields
        {
            out.rela(it.offset, Text, .Distance, it.target)
        }

        addSection(ref out, ".rela.eh_frame", symbols, frames, start)
    }

    if program.sources.count
    {
        const Abbreviations = 4_u32
        const Lines         = 5_u32
        const Ranges        = 6_u32

        for i in 2_u32
        {
            out.align(8)
            start = out.size()
            for ref it in i ? debug.lineFields : debug.infoFields
            {
                const Targets: [Dwarf.DebugTarget] u32 = [Text, Abbreviations, Lines, Ranges, Data]
                let isAddress = it.target == .Code or it.target == .Data
                out.rela(it.offset, Targets[it.target], isAddress ? .Address : .Offset, it.addend)
            }

            addSection(ref out, i ? ".rela.debug_line" : ".rela.debug_info", symbols, abbreviations + 1 + i, start)
        }
    }

    // Whoever holds the object calls these, before its own code and at its end.
    if program.initialize != NoValue
    {
        addCalled(ref out, ".init_array", ".rela.init_array", .Constructors, symbols, code.functions[program.initialize].start)
    }

    if program.finalize != NoValue
    {
        addCalled(ref out, ".fini_array", ".rela.fini_array", .Destructors, symbols, code.functions[program.finalize].start)
    }

    // An empty note tells the linker that no code runs on the stack.
    discard out.endSection(Section{name: ".note.GNU-stack", type: .Program}, out.size())
    out.finish(.Relocatable, 0, 0)
    return #move out.bytes
}
