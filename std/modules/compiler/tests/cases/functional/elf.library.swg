#global private
#global #[Swag.StrictSafety]

using Core

const LibraryOptions = NativeOptions{
    output: .SharedLibrary,
    format: .Elf,
    libraryName: "libsample.so.1",
    constantSize: 32,
    initialize: 0,
    finalize: 1}

// Builds a library with addresses in its constants and in its variables, and one import.
func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(9000)
    module.data[40] = 2
    addHost(ref module, "getpid", null, .I32, [])
    module.relocations.add(IrRelocation{8, true, 1})
    module.relocations.add(IrRelocation{48, false, 5000})
    for name in ["start", "end"]
    {
        let b = IrWriter.start(ref module, name, .Void)
        b.retVoid()
    }

    let b       = IrWriter.start(ref module, "sum", .I32, [.I32])
    let process = b.call(.CallHost, .I32, 0)
    b.ret(b.op(.Add, .I32, 0, process))
    return module
}

// The loader finds what it needs: the symbols, the addresses to write and the functions to run.
#test
{
    let module  = buildSample()
    let exports = [NativeExport{2, "sample_sum"}, NativeExport{0}]
    let imports = [NativeImport{null, "libc.so.6"}]
    var options = LibraryOptions
    options.exports = exports
    options.imports = imports
    let bytes = expect buildNative(ref module, options)
    let elf   = ElfReader.open(bytes.toSlice(), 3)
    elf.requireSegments()
    Swag.require(elf.read!{u64}(24) == 0 and elf.find(".interp") == 0)

    let symbols = elf.symbols(".dynsym")
    let text    = elf.section(".text")
    Swag.require(symbols.count == 4 and elf.lookUp("missing") == 0)
    let sum    = ref symbols[elf.lookUp("sample_sum")]
    let start  = ref symbols[elf.lookUp("start")]
    let getpid = ref symbols[elf.lookUp("getpid")]
    Swag.require(sum.info == 0x12 and sum.section == elf.find(".text") and sum.size > 0)
    Swag.require(start.value == text.address and getpid.section == 0 and getpid.info == 0x10)

    let strings = elf.section(".dynstr")
    Swag.require(elf.text(strings.offset + elf.dynamic(14)) == "libsample.so.1")
    Swag.require(elf.text(strings.offset + elf.dynamic(1)) == "libc.so.6")
    Swag.require(elf.dynamic(12) == start.value)
    let end = elf.dynamic(13)
    Swag.require(end > start.value and end < sum.value)
    Swag.require(elf.dynamic(21) == Swag.U64.Max)

    // The addresses that need no symbol come first.
    let data        = elf.section(".data.rel.ro")
    let relocations = elf.relocations(".rela.dyn")
    Swag.require(relocations.count == 3 and elf.dynamic(0x6FFF_FFF9) == 2)
    Swag.require(relocations[0].type == 8 and
                 relocations[0].offset == data.address + 8 and
                 cast(u64, relocations[0].addend) == end)
    Swag.require(relocations[1].type == 8 and
                 relocations[1].offset == data.address + 48 and
                 cast(u64, relocations[1].addend) == data.address + 5000)
    Swag.require(relocations[2].type == 6 and symbols[relocations[2].symbol].name == "getpid")

    // The constants are protected with the slots, and the variables follow them on the next page.
    for ref it in elf.segments where it.type == 0x6474_E552
    {
        Swag.require(it.address <= relocations[2].offset and it.address <= data.address)
        Swag.require(it.address + it.size == data.address + 32)
    }

    Swag.require(data.size == 32 and elf.section(".data").address == data.address + 32)
}

// An import can come from the program that loads the library, and a library can have nothing at all.
#test
{
    var module = buildSample()
    let bytes  = expect buildNative(ref module, {output: .SharedLibrary, format: .Elf})
    let elf    = ElfReader.open(bytes.toSlice(), 3)
    Swag.require(elf.dynamic(1) == Swag.U64.Max and elf.dynamic(14) == Swag.U64.Max and elf.lookUp("getpid") == 1)

    module = {}
    let empty = expect buildNative(ref module, {output: .SharedLibrary, format: .Elf})
    let none  = ElfReader.open(empty.toSlice(), 3)
    none.requireSegments()
    Swag.require(none.symbols(".dynsym").count == 1 and none.lookUp("start") == 0)
}

// Each of many symbols is found by its name.
private func manyFunctions()->IrModule
{
    const Count = 300_u32
    var module: IrModule
    for _ in Count
    {
        let b = IrWriter.start(ref module, "same", .Void)
        b.retVoid()
    }

    return module
}

#test
{
    const Count = 300_u32
    let module = manyFunctions()
    var names:   Array!{String}
    var exports: [Count] NativeExport
    for i in Count
    {
        names.add(Format.toString("function_%", i * i))
    }

    for i in Count
    {
        exports[i] = NativeExport{i, names[i].toString()}
    }

    let bytes = expect buildNative(ref module, {output: .SharedLibrary, format: .Elf, exports: exports[until Count]})
    let elf   = ElfReader.open(bytes.toSlice(), 3)
    for i in Count where i % 13 == 0
    {
        Swag.require(elf.lookUp(names[i].toString()) == i + 1)
    }
}
