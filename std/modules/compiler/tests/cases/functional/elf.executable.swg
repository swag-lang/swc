#global #[Swag.StrictSafety]
#global private

const Libc: [1] NativeImport = [{library: "libc.so.6"}]

// Builds a program with constants, variables, zeros and one import.
func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(9000)
    module.data[0]  = 1
    module.data[40] = 2
    addHost(ref module, "getpid", null, .I32, [])
    module.relocations.add(IrRelocation{8, true, 0})
    module.relocations.add(IrRelocation{48, false, 5000})

    let b       = IrWriter.start(ref module, "main", .I32)
    let first   = b.op(.Load, .I32, b.op(.GlobalAddress, .I64, imm: 32))
    let process = b.call(.CallHost, .I32, 0)
    b.ret(b.op(.Add, .I32, first, process))
    return module
}

// Each byte of the program is mapped with the protection it needs, and the data is one block.
#test
{
    let module = buildSample()
    let bytes  = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: Libc, constantSize: 32})
    let elf    = ElfReader.open(bytes.toSlice(), 2)
    elf.requireSegments()

    let constants = elf.section(".rodata.data")
    let variables = elf.section(".data")
    let zeros     = elf.section(".bss")
    let text      = elf.section(".text")
    Swag.require(constants.size == 32 and constants.address + 32 == variables.address)
    Swag.require(variables.address % 4096 == 0 and variables.size == 32)
    Swag.require(zeros.address == variables.address + 32 and zeros.size == 9000 - 64)
    Swag.require(bytes.count < 9000 + 6 * 4096)

    // The addresses are written in the file.
    Swag.require(elf.read!{u64}(elf.offsetOf(constants.address + 8, 4)) == text.address)
    Swag.require(elf.read!{u64}(elf.offsetOf(constants.address + 48, 6)) == constants.address + 5000)

    let symbols = elf.symbols(".symtab")
    let start   = ref symbols[findSymbol(ref symbols, "_start")]
    Swag.require(elf.read!{u64}(24) == start.value)
    discard elf.offsetOf(start.value, 5)
    Swag.require(symbols[findSymbol(ref symbols, "main")].value == text.address)

    // The loader finds the import by name, and writes its address in a slot.
    let imports = elf.relocations(".rela.dyn")
    let names   = elf.symbols(".dynsym")
    Swag.require(imports.count == 1 and imports[0].type == 6 and names[imports[0].symbol].name == "getpid")
    let slot = imports[0].offset
    Swag.require(slot == elf.section(".got").address)
    var isProtected, hasStack: bool
    for ref it in elf.segments
    {
        if it.type == 0x6474_E552
        {
            Swag.require(it.address % 4096 == 0 and it.size % 4096 == 0)
            isProtected = slot >= it.address and slot < it.address + it.size
        }

        if it.type == 0x6474_E551
        {
            hasStack = it.flags == 6
        }
    }

    Swag.require(isProtected and hasStack)
}

// The table for the loader refers to the sections that it names.
#test
{
    let module  = buildSample()
    let bytes   = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: Libc, loader: "/lib/loader"})
    let elf     = ElfReader.open(bytes.toSlice(), 2)
    let table   = elf.section(".dynamic")
    let strings = elf.section(".dynstr")
    Swag.require(elf.text(elf.section(".interp").offset) == "/lib/loader")
    var found = 0_u32
    for i in table.size / 16
    {
        let tag   = elf.read!{u64}(table.offset + i * 16)
        let value = elf.read!{u64}(table.offset + i * 16 + 8)
        var wanted: u64
        switch tag
        {
        case 1:
            Swag.require(elf.text(strings.offset + value) == "libc.so.6")
            wanted = value

        case 4:
            wanted = elf.section(".hash").address

        case 5:
            wanted = strings.address

        case 6:
            wanted = elf.section(".dynsym").address

        case 7:
            wanted = elf.section(".rela.dyn").address

        case 8:
            wanted = elf.section(".rela.dyn").size

        case 9:
            wanted = 24

        case 10:
            wanted = strings.size

        case 11:
            wanted = 24

        default:
            Swag.require(tag == 0 or tag == 21)
        }

        Swag.require(value == wanted)
        found |= 1_u32 << cast(u32, tag)
    }

    Swag.require(found == 0x20_0FF3)
}

// A program without imports and data has nothing for a loader, and may have no names.
#test
{
    var module: IrModule
    let b = IrWriter.start(ref module, "main", .Void)
    b.retVoid()
    let bytes = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, hasSymbols: false, hasUnwind: false})
    let elf   = ElfReader.open(bytes.toSlice(), 2)
    elf.requireSegments()
    Swag.require(elf.segments.count == 3)
    for name in [".interp", ".dynamic", ".data", ".bss", ".symtab", ".eh_frame", ".debug_line"]
    {
        Swag.require(elf.find(name) == 0)
    }
}

// The same module gives the same bytes, whatever was built before.
#test
{
    let module = buildSample()
    for output in [NativeOutput.Object, NativeOutput.Executable]
    {
        let options = NativeOptions{output: output, format: .Elf, entry: 0, imports: Libc}
        let first   = expect buildNative(ref module, options)
        var other: IrModule
        discard addFib(ref other)
        discard expect buildNative(ref other, {})
        let second = expect buildNative(ref module, options)
        Swag.require(first == second)
    }
}

// The loader gives the oldest set of these functions to a program that names no version, which does not know every
// clock.
#test
{
    var module: IrModule
    addHost(ref module, "getpid", null, .I32, [])
    addHost(ref module, "pthread_cond_init", null, .I32, [IrType.I64, IrType.I64])
    let b    = IrWriter.start(ref module, "main", .I32)
    let zero = b.op(.Const, .I64)
    let name = b.call(.CallHost, .I32, 0)
    b.ret(b.op(.Add, .I32, name, b.call(.CallHost, .I32, 1, [zero, zero])))
    const Library = NativeImport{library: "libc.so.6"}
    let bytes    = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: [Library, Library]})
    let elf      = ElfReader.open(bytes.toSlice(), 2)
    let names    = elf.symbols(".dynsym")
    let versions = elf.section(".gnu.version")
    Swag.require(versions.size == names.count * 2)
    for ref name, i in names where i != 0
    {
        Swag.require(elf.read!{u16}(versions.offset + i * 2) == (name.name == "pthread_cond_init" ? 2_u16 : 1_u16))
    }

    // The hash of "GLIBC_2.3.2".
    Swag.require(elf.read!{u32}(elf.section(".gnu.version_r").offset + 16) == 0x0969_1972)
}

// A constant can replace a part of an address when the file stays in place, and its low byte anywhere.
#test
{
    var module = buildSample()
    module.data[48] = 0x55
    module.relocations[1].parts = 0xF0
    let bytes = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: Libc})
    let elf   = ElfReader.open(bytes.toSlice(), 2)
    let data  = elf.section(".data").address
    Swag.require(elf.read!{u64}(elf.offsetOf(data + 48, 6)) == ((data + 5000) & ~0xFFFF_FFFF_u64 | 0x55))

    module.relocations[1].parts = 0xFE
    let movable = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: Libc, isPositionIndependent: true})
    let other   = ElfReader.open(movable.toSlice(), 3)
    let place   = other.section(".data").address
    var isFound = false
    for ref it in other.relocations(".rela.dyn") where it.offset == place + 48
    {
        Swag.require(it.type == 8 and it.addend == cast(s64, (place + 5000) & ~0xFF_u64 | 0x55))
        isFound = true
    }

    Swag.require(isFound)
}

// A file that moves by whole pages does not know the second byte, nor an object any of them.
#test
{
    var module = buildSample()
    module.relocations[1].parts = 0xFD
    let choices: [3] NativeOptions = [
        {output: .Executable, format: .Elf, entry: 0, imports: Libc, isPositionIndependent: true},
        {format: .Elf},
        {format: .Pe}]
    var refusals = 0
    for options in choices
    {
        discard catch buildNative(ref module, options)
        {
            refusals += 1
            continue
        }
    }

    Swag.require(refusals == 3)
}
