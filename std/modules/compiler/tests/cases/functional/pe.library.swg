#global #[Swag.StrictSafety]
#global private

using Core

func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(64)
    module.data[40] = 2
    addHost(ref module, "GetTickCount", null, .I32, [])
    module.relocations.add(IrRelocation{8, true, 1})
    for name in ["start", "end"]
    {
        let b = IrWriter.start(ref module, name, .Void)
        b.retVoid()
    }

    let b    = IrWriter.start(ref module, "sum_with_a_long_name", .I32, [.I32])
    let tick = b.call(.CallHost, .I32, 0)
    b.ret(b.op(.Add, .I32, b.op(.Load, .I32, b.op(.GlobalAddress, .I64, imm: 40)), b.op(.Add, .I32, 0, tick)))
    return module
}

const Imports: [1] NativeImport = [{library: "kernel32.dll"}]
const Exports: [3] NativeExport = [{2}, {1, "a_first"}, {0, "Z_last"}]

// The names of a library are in the order that the loader expects, and lead to their functions.
#test
{
    let module = buildSample()
    let bytes  = expect buildNative(ref module, {output: .SharedLibrary, format: .Pe, libraryName: "sample.dll", initialize: 0, finalize: 1, imports: Imports, exports: Exports})
    let file   = PeReader.openImage(bytes.toSlice())
    let text   = file.section(".text")
    Swag.require(file.read!{u16}(file.header + 18) & 0x2000 != 0)
    Swag.require(file.lookUp("Z_last") == text.address and file.lookUp("a_first") == text.address + 16)
    Swag.require(file.lookUp("sum_with_a_long_name") > text.address + 16 and file.lookUp("missing") == 0)
    Swag.require(file.text(file.offsetOf(file.read!{u32}(file.offsetOf(file.directory(0).address) + 12))) == "sample.dll")
    Swag.require(file.read!{u32}(file.optional() + 16) != 0)
}

// A linker finds the sections, the symbols and the places to write in an object.
#test
{
    let module  = buildSample()
    let bytes   = expect buildNative(ref module, {output: .Object, format: .Pe, imports: Imports, exports: Exports})
    let file    = PeReader.openObject(bytes.toSlice())
    let symbols = file.symbols()
    let text    = file.section(".text")
    let data    = file.section(".data")
    Swag.require(data.flags & 0x00F0_0000 == 0x0070_0000)     // On 64 bytes
    var sum, slot = Swag.U32.Max
    for ref it, i in symbols
    {
        sum  = it.name == "sum_with_a_long_name" ? cast(u32, i) : sum
        slot = it.name == "__imp_GetTickCount" ? cast(u32, i) : slot
    }

    Swag.require(symbols[sum].section == 1 and symbols[sum].storage == 2 and symbols[slot].section == 0)

    // The code refers to the slot of the import, from the end of the field, and to the data.
    var hasSlot, hasData: bool
    for i in text.fieldCount
    {
        let place  = text.fields + i * 10_u64
        let field  = file.read!{s32}(text.offset + file.read!{u32}(place))
        let symbol = file.read!{u32}(place + 4)
        Swag.require(file.read!{u16}(place + 8) == 4)
        hasSlot = hasSlot or (symbol == slot and field == 0)
        hasData = hasData or (symbols[symbol].name == ".data" and field == 40)
    }

    Swag.require(hasSlot and hasData and data.fieldCount == 1)
    Swag.require(file.read!{u16}(data.fields + 8) == 1 and file.read!{u64}(data.offset + 8) == 16)
    Swag.require(file.section(".pdata").fieldCount % 3 == 0 and file.section(".pdata").fieldCount > 0)
}

// The archive leads a linker from each name to the record that has it.
#test
{
    for library in ["short.dll", "a_library_with_a_long_name.dll"]
    {
        let bytes = buildImportLibrary(library, ["second", "first"])
        Swag.require(cast(string, bytes[until 8]) == "!<arch>\n")

        // The second list is sorted, and gives the number of the record.
        let first  = 8_u64 + 60
        let size   = expect StrConv.toU64(Latin1.trim(cast(string, bytes[first - 12 until first - 2])))
        let list   = first + size + (size & 1) + 60
        let count  = Math.readLittleEndian!{u32}(bytes.toSlice(), list)
        let places = list + 4
        let names  = places + count * 4_u64 + 4
        let total  = Math.readLittleEndian!{u32}(bytes.toSlice(), names - 4)
        Swag.require(count == 3 + 2 and total == 3 + 2 * 2)

        var at       = names + total * 2_u64
        var previous = ""
        var found    = 0
        for i in total
        {
            let start = at
            while bytes[at]
            {
                at += 1
            }

            let name = cast(string, bytes[start until at])
            at += 1
            Swag.require(previous.count == 0 or Latin1.compare(previous, name) < 0, name)
            previous = name
            if name != "first" and name != "__imp_first"
            {
                continue
            }

            let member = Math.readLittleEndian!{u16}(bytes.toSlice(), names + i * 2_u64) - 1
            let record = Math.readLittleEndian!{u32}(bytes.toSlice(), places + member * 4_u64) + 60_u64
            Swag.require(Math.readLittleEndian!{u32}(bytes.toSlice(), record) == 0xFFFF_0000)
            Swag.require(cast(string, bytes[record + 20 until record + 26 + library.count]) == String.join("first\0", library).toString())
            found += 1
        }

        Swag.require(found == 2)
    }
}
