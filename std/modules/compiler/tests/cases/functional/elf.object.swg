#global #[Swag.StrictSafety]
#global private

const Text      = 1_u32
const Constants = 2_u32
const Data      = 3_u32

// Builds a module that uses each kind of relocation.
func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(32)
    module.data[3] = 7
    addHost(ref module, "unused", null, .Void, [])
    addHost(ref module, "puts", null, .I32, [.I64])

    var b = IrWriter.start(ref module, "scale", .F64, [.F64])
    b.ret(b.op(.MulF, .F64, 0, b.float(2.5)))

    b = IrWriter.start(ref module, "print", .I32, [])
    b.ret(b.call(.CallHost, .I32, 1, [b.op(.GlobalAddress, .I64, imm: 16)]))

    module.relocations.add(IrRelocation{8, true, 1})
    module.relocations.add(IrRelocation{16, false, 24})
    return module
}

// The object holds its symbols and everything that the linker must write.
#test
{
    let module  = buildSample()
    let exports = [NativeExport{0, "swag_scale"}]
    let bytes   = expect buildNative(ref module, {format: .Elf, exports: exports})
    let elf     = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(elf.segments.isEmpty())
    Swag.require(elf.find(".text") == Text and elf.section(".text").flags == 6)
    Swag.require(elf.find(".rodata") == Constants and elf.section(".rodata").flags == 2)
    Swag.require(elf.find(".data") == Data and elf.section(".data").flags == 3)
    Swag.require(elf.section(".data").align == 64 and elf.section(".data").size == 32)
    Swag.require(elf.section(".note.GNU-stack").flags == 0)

    let symbols = elf.symbols(".symtab")
    let scale   = ref symbols[findSymbol(ref symbols, "swag_scale")]
    let print   = ref symbols[findSymbol(ref symbols, "print")]
    let puts    = findSymbol(ref symbols, "puts")
    Swag.require(scale.info == 0x12 and scale.section == Text and scale.size > 0)
    Swag.require(print.info == 0x02 and print.section == Text and print.value % 16 == 0)
    Swag.require(symbols[puts].info == 0x10 and symbols[puts].section == 0)
    for ref symbol in symbols
    {
        Swag.require(symbol.name != "unused" and symbol.name != "scale" and symbol.name != "_start")
    }

    // A distance counts from its own field: the instruction ends 4 bytes further.
    var hasConstant, hasData, hasImport: bool
    for ref it in elf.relocations(".rela.text")
    {
        if it.type == 9
        {
            Swag.require(it.symbol == puts and it.addend == -4)
            hasImport = true
        }
        else if it.symbol == Data
        {
            Swag.require(it.type == 2 and it.addend == 16 - 4)
            hasData = true
        }
        else
        {
            Swag.require(it.type == 2 and it.symbol == Constants)
            let value = elf.read!{f64}(elf.section(".rodata").offset + cast(u64, it.addend + 4))
            Swag.require(value == 2.5)
            hasConstant = true
        }
    }

    Swag.require(hasConstant and hasData and hasImport)

    let addresses = elf.relocations(".rela.data")
    Swag.require(addresses.count == 2)
    Swag.require(addresses[0].offset == 8 and addresses[0].type == 1 and addresses[0].symbol == Text)
    Swag.require(cast(u64, addresses[0].addend) == print.value)
    Swag.require(addresses[1].offset == 16 and addresses[1].symbol == Data and addresses[1].addend == 24)
}

// The section of the module data follows what the data is.
#test
{
    var module: IrModule
    let b = IrWriter.start(ref module, "nothing", .Void)
    b.retVoid()

    module.data.resize(48)
    var bytes = expect buildNative(ref module, {format: .Elf})
    let zeros = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(zeros.section(".bss").type == 8 and zeros.section(".bss").size == 48)

    module.data[0] = 1
    bytes = expect buildNative(ref module, {format: .Elf, constantSize: 48})
    let constants = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(constants.section(".rodata.data").flags == 2)

    // A part cannot be protected alone.
    bytes = expect buildNative(ref module, {format: .Elf, constantSize: 16})
    let mixed = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(mixed.section(".data").size == 48)

    module.relocations.add(IrRelocation{8, true, 0})
    bytes = expect buildNative(ref module, {format: .Elf, constantSize: 48})
    let addresses = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(addresses.section(".data.rel.ro").flags == 3)
}

// An object can hold the entry of the process, and leave out the names of its private functions.
#test
{
    let module  = buildSample()
    let bytes   = expect buildNative(ref module, {format: .Elf, entry: 1, hasSymbols: false})
    let elf     = ElfReader.open(bytes.toSlice(), 1)
    let symbols = elf.symbols(".symtab")
    Swag.require(symbols[findSymbol(ref symbols, "_start")].info == 0x12)
    for ref symbol in symbols
    {
        Swag.require(symbol.name != "scale" and symbol.name != "print")
    }
}
