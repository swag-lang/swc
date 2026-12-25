#global private

using Core

const Source = """\
               enum Color: s8 { Red = -1, Green }
               struct Point { x, y: s32; next: maybe *Point }
               var counter: s64 = 41

               #[Swag.NoInline]
               func work(count: s32, point: Point)->s32
               {
                   var total = point.y
                   let color = Color.Green
                   for i in count
                   {
                       let twice = i * 2
                       total += twice
                       counter += twice
                   }

                   return color == .Green ? total : 0
               }

               #main { Swag.print(work(3, Point{x: 1})) }
               """

const Structure = 0x1505_u16
const Fields    = 0x1203_u16
const Enum      = 0x1507_u16
const Function  = 0x1110_u16
const ById      = 0x1147_u16
const Variable  = 0x1111_u16
const Block     = 0x1103_u16
const Global    = 0x110D_u16
const End       = 0x0006_u16

// Holds a record: its place, its kind, then what follows.
struct Record
{
    at:      u64
    kind:    u16
    content: [..] const u8
}

func recordsOf(bytes: [..] const u8, first, end: u64)->Array!{Record}
{
    var result: #returntype
    var at = first
    while at < end
    {
        let size = Math.readLittleEndian!{u16}(bytes, at) + 2_u64
        Swag.require(size >= 4 and (size & 3) == 0 and at + size <= end)
        result.add(Record{at, Math.readLittleEndian!{u16}(bytes, at + 2), bytes[at + 4 until at + size]})
        at += size
    }

    return result
}

// Returns the record of this kind that holds a name `place` bytes after its kind.
func find(records: *const Array!{Record}, kind: u16, place: u64, name: string)->*const Record
{
    let text = String.join(name, "\0")
    for ref it in records where it.kind == kind and it.content.count >= place + text.count
    {
        if cast(string, it.content[place until place + text.count]) == text.toString()
        {
            return it
        }
    }

    Swag.require(false, name)
    return ref records[0]
}

func compile(level: OptimizationLevel, output = NativeOutput.Executable, isDebugged = true)->CompiledProgram
{
    let parsed = ParsedSources.from([Source])
    return expect compileProgram(parsed.sources.toSlice(), {
        lowering: {showsVariables: isDebugged},
        level: level,
        hasDebugInfo: isDebugged,
        exports: [FunctionExport{"work"}],
        native: {output: output, format: .Pe, debugName: output == .Object ? "" : "a.pdb"}})
}

// Checks the variables of the function and their types, which both kinds of files describe the same way.
func requireVariables(symbols, globals, types: *const Array!{Record}, function: u16)
{
    // The place of the name depends on the kind of the record.
    let work = find(symbols, function, 35, "work")
    Swag.require(Math.readLittleEndian!{u32}(work.content, 24) >= 0x1000)
    for name in ["count", "total", "color", "twice"]
    {
        let it = find(symbols, Variable, 10, name)
        Swag.require(it.at > work.at and
                     Math.readLittleEndian!{s32}(it.content, 0) >= 0 and
                     Math.readLittleEndian!{u16}(it.content, 8) == 335)
    }

    Swag.require(Math.readLittleEndian!{u32}(find(symbols, Variable, 10, "total").content, 4) == 0x74)
    let color = Math.readLittleEndian!{u32}(find(symbols, Variable, 10, "color").content, 4)
    Swag.require(types[color - 0x1000].kind == Enum and types[color - 0x1000].content[4] == 0x10)
    Swag.require(Math.readLittleEndian!{u32}(find(globals, Global, 10, "counter").content, 0) == 0x76)

    // The first record only gives the name, for a field to refer to the type, and the second one gives the fields.
    let hidden = find(types, Structure, 18, "Point")
    Swag.require(Math.readLittleEndian!{u16}(hidden.content, 2) == 0x80)
    var isWhole: bool
    for ref it in types where it.kind == Structure and Math.readLittleEndian!{u16}(it.content, 2) == 0
    {
        let list = ref types[Math.readLittleEndian!{u32}(it.content, 4) - 0x1000]
        isWhole = isWhole or list.kind == Fields and Math.readLittleEndian!{u16}(it.content, 0) == 3 and Math.readLittleEndian!{u16}(it.content, 16) == 16
    }

    Swag.require(isWhole)

    // A type only refers to those before it.
    for ref it, i in types where it.kind == 0x1002 or it.kind == 0x1008
    {
        Swag.require(Math.readLittleEndian!{u32}(it.content, 0) < 0x1000 + i)
    }

    // Each part of the code ends in the one that holds it.
    var depth = 0
    for ref it in symbols
    {
        switch it.kind
        {
        case Function, ById:
            Swag.require(depth == 0)
            depth = 1

        case Block:
            depth += 1

        case End, 0x114F:
            depth -= 1
        }

        Swag.require(depth >= 0)
    }

    Swag.require(depth == 0)
}

// A `.pdb` describes the variables, whatever the optimizer does.
#test
{
    for level in OptimizationLevel
    {
        let program = compile(level)
        Swag.require(program.errorCount == 0)
        let parts  = partsOf(program.debugFile.toSlice())
        let module = parts[6].toSlice()
        let size   = Math.readLittleEndian!{u32}(parts[2].toSlice(), 16)
        let types  = recordsOf(parts[2].toSlice(), 56, 56 + size)
        Swag.require(Math.readLittleEndian!{u32}(parts[2].toSlice(), 12) == 0x1000 + types.count)
        let symbols = recordsOf(module, 4, symbolEnd(module))
        let records = recordsOf(parts[9].toSlice(), 0, parts[9].count)
        requireVariables(ref symbols, ref records, ref types, Function)

        // The record of a scope tells where it ends.
        for ref it in symbols where it.kind == Function or it.kind == Block
        {
            let end = Math.readLittleEndian!{u32}(it.content, 4)
            Swag.require(Math.readLittleEndian!{u16}(module, end + 2_u64) == End)
        }
    }
}

// An object has the same description, whose addresses are left to the linker.
#test
{
    for level in OptimizationLevel
    {
        let program = compile(level, .Object)
        Swag.require(program.errorCount == 0)
        let file    = PeReader.openObject(program.bytes.toSlice())
        let section = file.section(".debug$S")
        let bytes   = file.bytes[section.offset until section.offset + section.fileSize]
        Swag.require(Math.readLittleEndian!{u32}(bytes, 0) == 4 and Math.readLittleEndian!{u32}(bytes, 4) == 0xF1)
        let symbols = recordsOf(bytes, 12, 12 + Math.readLittleEndian!{u32}(bytes, 8))
        let list    = file.section(".debug$T")
        let types   = recordsOf(file.bytes[list.offset until list.offset + list.fileSize], 4, list.fileSize)
        requireVariables(ref symbols, ref symbols, ref types, ById)

        // Every address is a distance in a section, then the number of the section.
        let work       = find(ref symbols, ById, 35, "work")
        let symbolList = file.symbols()
        var count      = 0
        for i in section.fieldCount
        {
            let place  = section.fields + i * 10_u64
            let offset = file.read!{u32}(place)
            let symbol = file.read!{u32}(place + 4)
            let type   = file.read!{u16}(place + 8)
            Swag.require(type == 11 or type == 10)
            if offset == work.at + 32
            {
                Swag.require(type == 11 and symbolList[symbol].name == ".text")
                count += 1
            }

            if offset == work.at + 36
            {
                Swag.require(type == 10)
                count += 1
            }
        }

        Swag.require(count == 2)
    }

    let plain = compile(.Fast, .Object, false)
    Swag.require(PeReader.openObject(plain.bytes.toSlice()).find(".debug$S") == null)
}

// A debugger finds a name by the number that Microsoft gives it, also when its size is not a multiple of four.
#test
{
    Swag.require(Pe.hashOf("any") % 0x3_FFFF == 0x521A)
}
