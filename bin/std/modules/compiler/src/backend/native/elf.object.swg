#global internal
#global namespace Elf

using Core

// Writes a relocatable object.
//
// Its sections are `.text`, `.rodata` for the constants of the code, and one section for the module
// data. The data is never split, since the code can go from any byte of it to any other.
func writeObject(program: *const Native.Program)->Array!{u8}
{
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

    var start = out.size()
    out.copy(code.text.storage(), code.text.count)
    discard out.endSection(Section{name: ".text", type: .Program, flags: .Allocated | .Instructions, align: 16}, start)

    out.align(16)
    start = out.size()
    out.copy(code.constants.storage(), code.constants.count * 8)
    discard out.endSection(Section{name: ".rodata", type: .Program, flags: .Allocated, align: 16}, start)

    out.align(16)
    start = out.size()
    let isConstant   = data.count and program.constantSize == data.count
    let hasAddresses = module.relocations.count != 0
    if not isConstant and not filledSize(module)
    {
        out.sections.add(Section{name: ".bss", type: .Zeros, flags: .Allocated | .Writable, offset: start, size: data.count, align: 16})
    }
    else
    {
        // Constants with addresses are written by the loader of a library, then protected.
        let isWritable = not isConstant or hasAddresses
        let name       = not isConstant ? ".data" : hasAddresses ? ".data.rel.ro" : ".rodata.data"
        out.copy(data.storage(), data.count)
        discard out.endSection(Section{name: name, type: .Program, flags: isWritable ? .Allocated | .Writable : .Allocated, align: 16}, start)
    }

    let symbols     = cast(u32, out.sections.count)
    let firstImport = out.symbols(program, Text, 0, [Text, Constants, Data])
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

    // An empty note tells the linker that no code runs on the stack.
    discard out.endSection(Section{name: ".note.GNU-stack", type: .Program}, out.size())
    out.finish(.Relocatable, 0, 0)
    return #move out.bytes
}
