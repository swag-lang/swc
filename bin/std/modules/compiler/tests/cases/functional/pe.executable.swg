#global private

using Core

const Imports: [3] NativeImport = [
    {library: "kernel32.dll"}, {library: "user32"}, {library: "KERNEL32"}]

// Builds a program with constants, variables, zeros and imports from two libraries.
func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(9000)
    module.data[0]  = 1
    module.data[40] = 2
    addHost(ref module, "GetTickCount", null, .I32, [])
    addHost(ref module, "GetForegroundWindow", null, .I64, [])
    addHost(ref module, "GetLastError", null, .I32, [])
    module.relocations.add(IrRelocation{8, true, 0})
    module.relocations.add(IrRelocation{48, false, 5000})

    let b     = IrWriter.start(ref module, "main", .I32)
    let first = b.op(.Load, .I32, b.op(.GlobalAddress, .I64, imm: 32))
    let tick  = b.call(.CallHost, .I32, 0)
    discard b.call(.CallHost, .I64, 1)
    let error = b.call(.CallHost, .I32, 2)
    b.ret(b.op(.Add, .I32, b.op(.Add, .I32, first, tick), error))
    return module
}

const Options = NativeOptions{output: .Executable, format: .Pe, entry: 0, imports: Imports}

// Each byte of the program is loaded with the protection that it needs, and the data is one block.
#test
{
    let module  = buildSample()
    var options = Options
    options.constantSize = 32
    let bytes = expect buildNative(ref module, options)
    let file  = PeReader.openImage(bytes.toSlice())
    Swag.require(bytes.count < 9000 + 3 * 4096)

    let text      = file.section(".text")
    let constants = file.section(".const")
    let variables = file.section(".data")
    Swag.require(text.flags == 0x6000_0020 and constants.flags == 0x4000_0040 and variables.flags == 0xC000_0040)
    Swag.require(constants.address + constants.size == variables.address and variables.size == 9000 - 32)

    // The addresses are written for the place that the file asks for, and listed for another one.
    let base = file.read!{u64}(file.optional() + 24)
    let data = variables.address - 32
    Swag.require(file.read!{u64}(file.offsetOf(data + 8)) == base + text.address)
    Swag.require(file.read!{u64}(file.offsetOf(data + 48)) == base + data + 5000)
    Swag.require(file.moved().toSlice() == [data + 8, data + 48])

    // The process starts in the code, with a console.
    let entry = file.read!{u32}(file.optional() + 16)
    Swag.require(entry > text.address and entry < text.address + text.size)
    Swag.require(file.read!{u16}(file.optional() + 68) == 3)
}

// A library is asked for once, whatever its case and its extension. The same program is the same file.
#test
{
    let module = buildSample()
    let bytes  = expect buildNative(ref module, Options)
    let file   = PeReader.openImage(bytes.toSlice())
    Swag.require(file.imports() == "kernel32.dll:GetTickCount kernel32.dll:GetLastError user32.dll:GetForegroundWindow ", file.imports().toString())
    Swag.require(bytes.toSlice() == (expect buildNative(ref module, Options)).toSlice())

    var options = Options
    options.hasWindow = true
    let other = expect buildNative(ref module, options)
    Swag.require(PeReader.openImage(other.toSlice()).read!{u16}(file.optional() + 68) == 2)
}

// The system reads how a function changed the stack: a frame of more than a page is one move, and the vector
// registers that a call must keep are found in it.
#test
{
    var module = buildSample()
    let b      = IrWriter.start(ref module, "deep", .F64, [.F64])
    let slot   = b.op(.SlotAddress, .I64, b.slot(5000))
    b.store(.F64, slot, 0, 8)
    discard b.call(.CallHost, .I32, 0)
    b.ret(b.op(.AddF, .F64, 0, b.op(.Load, .F64, slot, imm: 8)))
    let leaf = IrWriter.start(ref module, "leaf", .I32, [.I32])
    leaf.ret(0)

    let bytes = expect buildNative(ref module, Options)
    let file  = PeReader.openImage(bytes.toSlice())
    let text  = file.section(".text").address
    let first = file.frameOf(text)
    Swag.require(Utf8.contains(cast([..] const u8, first), "alloc "), first.toString())

    // The second function follows the first one.
    let table = file.directory(3)
    let deep  = file.frameOf(file.read!{u32}(file.offsetOf(table.address + 12)))
    Swag.require(deep == "xmm6 5040 alloc 5064 " or deep == "xmm6 5056 alloc 5080 ", deep.toString())

    // The one that changes nothing needs no description: only `main`, `deep` and the entry have one.
    Swag.require(table.size == 3 * 12)
}

// What Windows does not have is refused.
#test
{
    var module  = buildSample()
    var options = Options
    let calls: [3] NativeImport = [{systemCall: 1}, {library: "a"}, {library: "a"}]
    options.imports = calls
    discard catch buildNative(ref module, options)
    {
        return
    }

    Swag.panic("a system call was accepted", #curlocation)
}

// A constant can replace a part of an address. The two low bytes stay the same wherever the system loads the file; with
// other ones, the file asks to stay in place, and a library is refused.
#test
{
    var module = buildSample()
    module.data[48] = 0x55
    module.data[49] = 0x66
    module.relocations[1].parts = 0xFC
    let bytes = expect buildNative(ref module, Options)
    let file  = PeReader.openImage(bytes.toSlice())
    let data  = file.section(".data").address
    let base  = file.read!{u64}(file.optional() + 24)
    let whole = base + data + 5000
    Swag.require(base % 0x1_0000 == 0)
    Swag.require(file.read!{u64}(file.offsetOf(data + 48)) == ((whole & ~0xFFFF_u64) | 0x6655))
    Swag.require(file.moved().toSlice() == [data + 8, data + 48])

    module.relocations[1].parts = 0xF0
    let fixedBytes = expect buildNative(ref module, Options)
    let fixedFile  = PeReader.openImage(fixedBytes.toSlice())
    Swag.require(fixedFile.read!{u64}(fixedFile.offsetOf(data + 48)) == ((whole & ~0xFFFF_FFFF_u64) | 0x6655))
    Swag.require(fixedFile.find(".reloc") == null and fixedFile.directory(5).size == 0)
    Swag.require(fixedFile.read!{u16}(fixedFile.optional() + 70) == 0x8100)
    Swag.require(fixedFile.read!{u16}(fixedFile.optional() - 2) & 1 == 1)

    var isRefused = false
    discard catch buildNative(ref module, {output: .SharedLibrary, format: .Pe, imports: Imports, libraryName: "a.dll"})
    {
        isRefused = true
        return
    }

    Swag.require(isRefused)
}
