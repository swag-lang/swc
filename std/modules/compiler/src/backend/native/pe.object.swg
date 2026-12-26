#global internal
#global namespace Pe

using Core

private const FileHeaderSize   = 20_u64
private const SectionEntrySize = 40_u64

// Tells what a section holds, what the program can do with it, and how it is aligned.
#[Swag.EnumFlags]
private enum ObjectFlags: u32
{
    Zero       = 0
    Code       = 0x0000_0020
    Data       = 0x0000_0040
    Zeros      = 0x0000_0080
    Note       = 0x0000_0200     // It only speaks to the linker
    Removed    = 0x0000_0800     // The linker leaves it out
    Discarded  = 0x0200_0000     // Nothing loads it
    Align1     = 0x0010_0000
    Align4     = 0x0030_0000
    Align8     = 0x0040_0000
    Align16    = 0x0050_0000
    Align64    = 0x0070_0000
    ManyFields = 0x0100_0000     // The first relocation holds their number
    Execute    = 0x2000_0000
    Read       = 0x4000_0000
    Write      = 0x8000_0000
}

// Names how the linker writes an address in the bytes of a section, where the addend already is.
private enum FieldType: u16
{
    Address64   = 1
    ImageOffset = 3      // 32-bit distance from the start of the file
    Distance    = 4      // 32-bit distance from the end of the field
    Section     = 10     // 16-bit number of the section in the file
    Offset      = 11     // 32-bit distance from the start of the section
}

// Section with the library of each import, for [[linkObjects]]: the other linkers look for the archives of these
// libraries, and leave this section out. Each symbol and each library ends with a zero.
const ImportNotes = ".swagimp"

private struct Field
{
    offset: u32
    symbol: u32
    type:   FieldType
}

private struct ObjectSection
{
    name:   string = ""
    flags:  ObjectFlags
    offset: u64     // Place in the file, or zero when nothing is there
    size:   u64
    fields: Array!{Field}
}

private struct ObjectWriter
{
    program:  *const Native.Program
    bytes:    Array!{u8}
    sections: Array!{ObjectSection}
    symbols:  Array!{u8}
    names:    Array!{u8}     // The long names, after the four bytes of their size
    count:    u32            // Number of symbols
    symbolAt: u32            // Section of the debug information, or zero
    known:    Array!{SymbolField}     // Addresses that it needs
}

// Names the symbol of a section, which has the number of the section.
private const Text      = 0_u32
private const Constants = 1_u32
private const Data      = 2_u32
private const Frames    = 3_u32

// Writes a relocatable object for Windows.
//
// Its sections are `.text`, `.rdata` for the constants of the code, one section for the module data, then the
// descriptions of the frames and the table that finds them, and what a linker makes a `.pdb` from. The data is never split, since the code can go from
// any byte of it to any other.
func writeObject(program: *const Native.Program)->Array!{u8} fail
{
    try Native.requireMoving(program.module, 0)
    let module = program.module
    let code   = ref program.code
    if module.data.count + code.text.count * 3 + module.relocations.count * 10 > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    var writer = ObjectWriter{program: program}
    writer.write()
    return #move writer.bytes
}

// Starts a part of the debug information, whose size comes with [[closePart]].
private func openPart(bytes: *Array!{u8}, kind: u32)->u64
{
    bytes.addLittleEndian(kind)
    bytes.addLittleEndian(0_u32)
    return bytes.count
}

private func closePart(bytes: *Array!{u8}, start: u64)
{
    Math.writeLittleEndian(bytes.storage() + start - 4, cast(u32, bytes.count - start))
    while bytes.count & 3
    {
        bytes.add(0_u8)
    }
}

private impl ObjectWriter
{
    mtd write()
    {
        let program = .program
        let code    = ref program.code
        let module  = program.module
        let table   = program.hasUnwind ? buildUnwind(code) : UnwindTable{}
        let isShown = program.sources.count != 0
        let count   = table.entries.isEmpty() ? 3_u64 : 5
        let lists   = (program.initialize != NoValue ? 1_u64 : 0) + (program.finalize != NoValue ? 1_u64 : 0)
        var notes: Array!{u8}
        for ref it in program.imports where it.library.count
        {
            for text in [it.symbol, it.library]
            {
                notes.add(cast([..] const u8, text))
                notes.add(0_u8)
            }
        }

        .zeros(FileHeaderSize + (count + lists + (isShown ? 2_u64 : 0) + (notes.isEmpty() ? 0_u64 : 1)) * SectionEntrySize)

        .add(".text", .Code | .Execute | .Read | .Align64, code.text.storage(), code.text.count)
        .add(".rdata", .Data | .Read | .Align16, code.constants.storage(), code.constants.count * 8)

        // Powers of two are numbered from one, in these four bits.
        let alignment  = cast(ObjectFlags, (Swag.trailingZeros(module.dataAlign) + 1) << 20)
        let isConstant = module.data.count and program.constantSize == module.data.count
        if not isConstant and Elf.filledSize(module) == 0
        {
            .sections.add(ObjectSection{name: ".bss", flags: .Zeros | .Read | .Write | alignment, size: module.data.count})
        }
        else
        {
            .add(isConstant ? ".rdata" : ".data", isConstant ? .Data | .Read | alignment : .Data | .Read | .Write | alignment, module.data.storage(), module.data.count)
        }

        if count == 5
        {
            .add(".xdata", .Data | .Read | .Align4, table.bytes.storage(), table.bytes.count)
            var entries: Array!{u8}
            for ref it in table.entries
            {
                entries.addLittleEndian(it.start)
                entries.addLittleEndian(it.end)
                entries.addLittleEndian(it.info)
            }

            .add(".pdata", .Data | .Read | .Align4, entries.storage(), entries.count)
            let fields = ref .sections[.sections.count - 1].fields
            for i in cast(u32, table.entries.count)
            {
                fields.add(Field{i * 12, Text, .ImageOffset})
                fields.add(Field{i * 12 + 4, Text, .ImageOffset})
                fields.add(Field{i * 12 + 8, Frames, .ImageOffset})
            }
        }

        if isShown
        {
            .writeDebug()
        }

        // Whoever holds the object calls these: the C library, or the program that [[linkObjects]] makes.
        if program.initialize != NoValue
        {
            .addCalled(".CRT$XCU", code.functions[program.initialize].start)
        }

        if program.finalize != NoValue
        {
            .addCalled(".CRT$XTU", code.functions[program.finalize].start)
        }

        if not notes.isEmpty()
        {
            .add(ImportNotes, .Note | .Removed | .Align1, notes.storage(), notes.count)
        }

        .names.addLittleEndian(0_u32)
        let firstImport = .writeSymbols()
        .writeFields(firstImport)
        .finish()
    }

    // Adds a list that holds one function. The linker joins those of all the objects, in the order of their names.
    mtd addCalled(name: string, function: u64)
    {
        .add(name, .Data | .Read | .Align8, ref function, 8)
        .sections[.sections.count - 1].fields.add(Field{0, Text, .Address64})
    }

    // Writes the functions, the lines and the names of the sources in one section, and the types in another.
    mtd writeDebug()
    {
        const Signature  = 4_u32
        const SymbolPart = 0xF1_u32
        const NamePart   = 0xF3_u32
        const DebugFlags: ObjectFlags = .Data | .Read | .Discarded | .Align1

        var view = CodeView.of(.program, 0)
        var bytes, names: Array!{u8}
        bytes.addLittleEndian(Signature)
        let start = openPart(ref bytes, SymbolPart)
        view.writeCompiler(ref bytes, "")
        for range, i in .program.code.functions where range.size
        {
            discard view.writeFunction(ref bytes, ref .known, range, i)
        }

        for ref it in .program.module.shown.globals where it.type != NoValue
        {
            discard view.writeGlobal(ref bytes, ref .known, it, 0, cast(u32, it.offset))
        }

        closePart(ref bytes, start)
        view.writeLines(ref bytes, ref .known)

        var places: Array!{u32}
        names.add(0_u8)
        for ref it in .program.sources
        {
            places.add(cast(u32, names.count))
            addText(ref names, pathOf(it.file).toString())
        }

        view.writeFiles(ref bytes, places.toSlice())
        let text = openPart(ref bytes, NamePart)
        bytes.add(names.toSlice())
        closePart(ref bytes, text)

        .symbolAt = cast(u32, .sections.count)
        .add(".debug$S", DebugFlags, bytes.storage(), bytes.count)

        view.settleTypes()
        bytes.clear()
        bytes.addLittleEndian(Signature)
        bytes.add(view.types.toSlice())
        .add(".debug$T", DebugFlags, bytes.storage(), bytes.count)
    }

    mtd zeros(count: u64)
    {
        Memory.clear(.bytes.emplaceAddress(cast(u32, count)), count)
    }

    mtd copy(source: *const void, count: u64)
    {
        Memory.copy(.bytes.emplaceAddress(cast(u32, count)), source, count)
    }

    mtd add(name: string, flags: ObjectFlags, source: *const void, count: u64)
    {
        .zeros((0 - #wrap .bytes.count) & 15)
        .sections.add(ObjectSection{name: name, flags: flags, offset: count ? .bytes.count : 0, size: count})
        .copy(source, count)
    }

    // Adds a symbol. Section zero is that of another file, and the others count from one.
    mtd symbol(name: string, value, section: u32, isFunction, isExternal: bool)
    {
        const Function = 0x20_u16
        const External = 2_u8
        const Static   = 3_u8

        .name(ref .symbols, name, false)
        .symbols.addLittleEndian(value)
        .symbols.addLittleEndian(cast(u16, section))
        .symbols.addLittleEndian(isFunction ? Function : 0_u16)
        .symbols.add(isExternal ? External : Static)
        .symbols.add(0_u8)
        .count += 1
    }

    // Writes a name on eight bytes, or its place among the long ones.
    mtd name(bytes: *Array!{u8}, name: string, isSection: bool)
    {
        const Size = 8_u64

        let end = bytes.count + Size
        if name.count <= Size
        {
            bytes.add(cast([..] const u8, name))
            bytes.resize(end)
            return
        }

        Swag.assert(not isSection)
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(cast(u32, .names.count))
        .names.add(cast([..] const u8, name))
        .names.add(0_u8)
    }

    // Writes the symbols of the program, and returns the number of its first import.
    mtd writeSymbols()->u32
    {
        let program = .program
        let code    = ref program.code
        for i in cast(u32, .sections.count)
        {
            .symbol(.sections[i].name, 0, i + 1, false, false)
        }

        var isExported: Array!{bool}
        isExported.resize(code.functions.count)
        for ref it in program.exports
        {
            isExported[it.function] = true
            .symbol(it.symbol, code.functions[it.function].start, Text + 1, true, true)
        }

        for ref range, i in code.functions where program.hasSymbols and not isExported[i]
        {
            .symbol(program.module.functions[i].name.toString(), range.start, Text + 1, true, false)
        }

        if code.trap.size and program.hasSymbols
        {
            .symbol("_trap", code.trap.start, Text + 1, true, false)
        }

        if code.routines.size and program.hasSymbols
        {
            .symbol("_bytes", code.routines.start, Text + 1, true, false)
        }

        // The name that linkers look for when nothing else is asked.
        if code.start.size
        {
            .symbol("mainCRTStartup", code.start.start, Text + 1, true, true)
        }

        // The library that the linker reads names the slots of the addresses, not the functions.
        let first = .count
        for ref it in program.imports
        {
            .symbol(String.join("__imp_", it.symbol).toString(), 0, 0, false, true)
        }

        return first
    }

    // Writes the addends in the sections, and lists the fields.
    mtd writeFields(firstImport: u32)
    {
        let bytes = .bytes.storage()
        let text  = ref .sections[Text]
        for ref it in .program.code.relocations
        {
            var symbol: u32
            switch it.kind
            {
            case .Constants: symbol = Constants
            case .Data:      symbol = Data
            case .Import:    symbol = firstImport + it.target
            case .Image, .Loaded, .Protected, .ProtectedLimit, .Linked, .FixedData, .FixedCode: unreachable
            }

            Math.writeLittleEndian(bytes + text.offset + it.offset, cast(s32, it.addend + 4))
            text.fields.add(Field{it.offset, symbol, .Distance})
        }

        let data = ref .sections[Data]
        for ref it in .program.module.relocations
        {
            let target = it.isFunction ? cast(u64, .program.code.functions[it.target].start) : it.target
            Math.writeLittleEndian(bytes + data.offset + it.offset, target)
            data.fields.add(Field{cast(u32, it.offset), it.isFunction ? Text : Data, .Address64})
        }

        for it in .known
        {
            let symbol = it.isData ? Data : Text
            .sections[.symbolAt].fields.add(Field{it.offset, symbol, .Offset})
            .sections[.symbolAt].fields.add(Field{it.offset + 4, symbol, .Section})
        }
    }

    // Writes the lists of fields and the symbols, then the headers at the start, where their bytes were left.
    mtd finish()
    {
        const MachineX64 = 0x8664_u16
        const MaxCount   = 0xFFFF_u64

        var headers: Array!{u8}
        for ref section in .sections
        {
            let count  = section.fields.count
            let isMany = count >= MaxCount
            .name(ref headers, section.name, true)
            headers.addLittleEndian(0_u64)
            headers.addLittleEndian(cast(u32, section.size))
            headers.addLittleEndian(cast(u32, section.offset))
            headers.addLittleEndian(count ? cast(u32, .bytes.count) : 0_u32)
            headers.addLittleEndian(0_u32)
            headers.addLittleEndian(cast(u16, isMany ? MaxCount : count))
            headers.addLittleEndian(0_u16)
            headers.addLittleEndian(cast(u32, isMany ? section.flags | .ManyFields : section.flags))
            if isMany
            {
                .bytes.addLittleEndian(cast(u32, count + 1))
                .bytes.addLittleEndian(0_u32)
                .bytes.addLittleEndian(0_u16)
            }

            for ref it in section.fields
            {
                .bytes.addLittleEndian(it.offset)
                .bytes.addLittleEndian(it.symbol)
                .bytes.addLittleEndian(cast(u16, it.type))
            }
        }

        var start: Array!{u8}
        start.addLittleEndian(MachineX64)
        start.addLittleEndian(cast(u16, .sections.count))
        start.addLittleEndian(0_u32)     // No date: the same program is always the same file
        start.addLittleEndian(cast(u32, .bytes.count))
        start.addLittleEndian(.count)
        start.addLittleEndian(0_u32)
        Swag.assert(start.count == FileHeaderSize and headers.count == .sections.count * SectionEntrySize)
        Memory.copy(.bytes.storage(), start.storage(), start.count)
        Memory.copy(.bytes.storage() + FileHeaderSize, headers.storage(), headers.count)

        .copy(.symbols.storage(), .symbols.count)
        Math.writeLittleEndian(.names.storage(), cast(u32, .names.count))
        .copy(.names.storage(), .names.count)
    }
}
