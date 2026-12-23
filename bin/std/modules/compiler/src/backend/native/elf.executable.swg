#global internal
#global namespace Elf

using Core

// Address of the first byte of the file. The others keep the same distance from it as in the file.
private const Base     = 0x40_0000_u64
private const PageSize = 4096_u64

private enum SegmentType: u32
{
    Load        = 1
    Dynamic     = 2
    Interpreter = 3
    Headers     = 6
    Stack       = 0x6474_E551
    Relro       = 0x6474_E552     // Protected once the loader has written it
}

#[Swag.EnumFlags]
private enum Protection: u32
{
    Zero    = 0
    Execute = 1
    Write   = 2
    Read    = 4
}

private struct Segment
{
    type:       SegmentType
    protection: Protection
    offset:     u64
    fileSize:   u64
    size:       u64     // Bytes in memory: what the file does not hold is zero
    align:      u64
}

// Names the entries of the table that the loader reads.
private enum DynamicTag: u64
{
    End          = 0
    Needed       = 1
    Hash         = 4
    Strings      = 5
    Symbols      = 6
    Rela         = 7
    RelaBytes    = 8
    RelaEntry    = 9
    StringsBytes = 10
    SymbolEntry  = 11
    Debug        = 21     // A place for the loader to help a debugger
}

private struct ImageWriter
{
    using out: Writer
    program:   *const Native.Program
    segments:  Array!{Segment}
    dynamic:   Array!{u8}     // Table for the loader
    imports:   u64            // Offset of the relocations that name the imports
    slots:     u64            // Offset of the addresses of the imports
    text:      u64            // Offset of the code
    constants: u64            // Offset of its constants
    data:      u64            // Offset of the module data
    section:   u32            // Index of the section of the code
}

// Writes a program that has a fixed address.
//
// Each part starts on a page of its own, so no byte of the file is seen with two protections:
//
// 1. the headers, what the loader reads and the constants of the code are read;
// 2. the code is executed;
// 3. the addresses of the imports are written by the loader, then read;
// 4. the constants of the module data are read;
// 5. the rest of the module data is written.
//
// The last two parts are next to each other, for the module data to stay one block.
func writeExecutable(program: *const Native.Program)->Array!{u8} fail
{
    let module = program.module
    var size   = module.data.count + program.code.text.count + program.code.constants.count * 8 + 8 * PageSize
    size += (program.imports.count + module.functions.count) * 128
    if size > cast(u64, Swag.S32.Max) - Base
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    var image = ImageWriter{program: program}
    image.bytes.reserve(size - module.data.count + filledSize(module))
    image.write()
    return #move image.bytes
}

private impl ImageWriter
{
    mtd write()
    {
        let module       = .program.module
        let code         = ref .program.code
        let constantSize = .program.constantSize
        let isDynamic    = .program.imports.count != 0
        let hasVariables = module.data.count > constantSize

        // Always the headers, the code and the stack.
        var segmentCount = 3_u16
        segmentCount += isDynamic ? 5 : 0
        segmentCount += constantSize ? 1 : 0
        segmentCount += hasVariables ? 1 : 0

        .zeros(HeaderSize + segmentCount * SegmentSize)
        .sections.add(Section{align: 0})
        if isDynamic
        {
            let tableSize = segmentCount * SegmentSize
            .segments.add(Segment{.Headers, .Read, HeaderSize, tableSize, tableSize, 8})
            .writeLoaderTables()
        }

        .align(16)
        .constants = .size()
        .copy(code.constants.storage(), code.constants.count * 8)
        discard .endLoaded(Section{name: ".rodata", type: .Program, flags: .Allocated, align: 16}, .constants)
        .endSegment(.Read, 0, .size())

        .align(PageSize)
        .text = .size()
        .copy(code.text.storage(), code.text.count)
        .section = .endLoaded(Section{name: ".text", type: .Program, flags: .Allocated | .Instructions, align: 16}, .text)
        .endSegment(.Read | .Execute, .text, code.text.count)

        if isDynamic
        {
            .writeSlots()
        }

        .data = .size()
        if module.data.count
        {
            .writeData(constantSize)
        }

        .segments.add(Segment{.Stack, .Read | .Write, 0, 0, 0, 16})
        .relocate()
        if .program.hasSymbols
        {
            discard .symbols(.program, .section, Base + .text, [])
        }

        .finish(.Executable, Base + .text + code.start.start, segmentCount)
        Swag.assert(.segments.count == segmentCount)
        .writeSegments()
    }

    mtd endLoaded(section: Section, offset: u64)->u32
    {
        var added = section
        added.address = Base + offset
        return .endSection(added, offset)
    }

    // Adds a segment of `size` bytes that holds what follows `offset`, then zeros.
    mtd endSegment(protection: Protection, offset, size: u64)
    {
        .segments.add(Segment{.Load, protection, offset, .size() - offset, size, PageSize})
    }

    // Writes the path of the loader and what it looks for. The relocations are left empty: they need
    // the address of the slots.
    mtd writeLoaderTables()
    {
        let imports = .program.imports.toSlice()
        let count   = cast(u32, imports.count + 1)
        let symbols = 3_u32     // Index of the section of the symbols

        func dynamic(table: *Array!{u8}, tag: DynamicTag, value: u64)
        {
            table.addLittleEndian(cast(u64, tag))
            table.addLittleEndian(value)
        }

        var start = .size()
        .bytes.add(cast([..] const u8, .program.loader))
        .bytes.add(0_u8)
        discard .endLoaded(Section{name: ".interp", type: .Program, flags: .Allocated}, start)
        .segments.add(Segment{.Interpreter, .Read, start, .size() - start, .size() - start, 1})

        // The program defines nothing for its libraries: one empty bucket.
        .align(8)
        start = .size()
        .bytes.addLittleEndian(1_u32)
        .bytes.addLittleEndian(count)
        .zeros((1 + count) * 4_u64)
        discard .endLoaded(Section{name: ".hash", type: .Hash, flags: .Allocated, link: symbols, align: 8, entry: 4}, start)
        dynamic(ref .dynamic, .Hash, Base + start)

        var names: Names
        .align(8)
        start = .size()
        .symbol(names.add(""), .None, 0, 0, 0)
        for ref it in imports
        {
            .symbol(names.add(it.symbol), .GlobalUnknown, 0, 0, 0)
        }

        Swag.assert(.sections.count == symbols)
        discard .endLoaded(Section{name: ".dynsym", type: .DynamicSymbols, flags: .Allocated, link: symbols + 1, info: 1, align: 8, entry: SymbolSize}, start)
        dynamic(ref .dynamic, .Symbols, Base + start)
        dynamic(ref .dynamic, .SymbolEntry, SymbolSize)
        for library in .program.libraries
        {
            dynamic(ref .dynamic, .Needed, names.add(library))
        }

        start = .size()
        .names(ref names)
        discard .endLoaded(Section{name: ".dynstr", type: .Strings, flags: .Allocated}, start)
        dynamic(ref .dynamic, .Strings, Base + start)
        dynamic(ref .dynamic, .StringsBytes, .size() - start)

        .align(8)
        .imports = .size()
        .zeros(imports.count * RelaSize)
        discard .endLoaded(Section{name: ".rela.dyn", type: .Rela, flags: .Allocated, link: symbols, align: 8, entry: RelaSize}, .imports)
        dynamic(ref .dynamic, .Rela, Base + .imports)
        dynamic(ref .dynamic, .RelaBytes, imports.count * RelaSize)
        dynamic(ref .dynamic, .RelaEntry, RelaSize)
        dynamic(ref .dynamic, .Debug, 0)
        dynamic(ref .dynamic, .End, 0)
    }

    // Writes what the loader changes: its table and a slot for each import.
    mtd writeSlots()
    {
        const StringsSection = 4_u32

        .align(PageSize)
        let start = .size()
        .copy(.dynamic.storage(), .dynamic.count)
        discard .endLoaded(Section{name: ".dynamic", type: .Dynamic, flags: .Allocated | .Writable, link: StringsSection, align: 8, entry: DynamicSize}, start)
        .segments.add(Segment{.Dynamic, .Read | .Write, start, .dynamic.count, .dynamic.count, 8})

        .slots = .size()
        .zeros(.program.imports.count * 8)
        discard .endLoaded(Section{name: ".got", type: .Program, flags: .Allocated | .Writable, align: 8, entry: 8}, .slots)

        // The loader protects whole pages: these hold nothing else.
        let size = (.size() - start + PageSize - 1) & ~(PageSize - 1)
        .endSegment(.Read | .Write, start, size)
        .segments.add(Segment{.Relro, .Read, start, .size() - start, size, 1})

        var table: Writer
        for i in cast(u32, .program.imports.count)
        {
            table.rela(Base + .slots + i * 8_u64, i + 1, .GlobalSlot, 0)
        }

        Memory.copy(.bytes.storage() + .imports, table.bytes.storage(), table.bytes.count)
    }

    // Writes the module data, whose first `constantSize` bytes end where a page does.
    mtd writeData(constantSize: u64)
    {
        let data   = ref .program.module.data
        let filled = Math.max(filledSize(.program.module), constantSize)
        .align(PageSize)
        .zeros((0 - #wrap constantSize) & (PageSize - 1))
        .data = .size()
        .copy(data.storage(), constantSize)
        if constantSize
        {
            discard .endLoaded(Section{name: ".rodata.data", type: .Program, flags: .Allocated, align: 16}, .data)
            .endSegment(.Read, .data, constantSize)
        }

        let start = .size()
        .copy(data.storage() + constantSize, filled - constantSize)
        if filled > constantSize
        {
            discard .endLoaded(Section{name: ".data", type: .Program, flags: .Allocated | .Writable, align: 16}, start)
        }

        if data.count > filled
        {
            .sections.add(Section{".bss", .Zeros, .Allocated | .Writable, Base + .size(), .size(), data.count - filled, align: 16})
        }

        if data.count > constantSize
        {
            .endSegment(.Read | .Write, start, data.count - constantSize)
        }
    }

    // Writes the distances and the addresses that depend on the place of each part.
    mtd relocate()
    {
        let bytes = .bytes.storage()
        for ref it in .program.code.relocations
        {
            let target = it.kind == .Constants ? .constants : it.kind == .Data ? .data : .slots + it.target * 8_u64
            let place  = .text + it.offset
            Math.writeLittleEndian(bytes + place, cast(s32, cast(s64, target) + it.addend - cast(s64, place)))
        }

        for ref it in .program.module.relocations
        {
            let target = it.isFunction ? .text + .program.code.functions[it.target].start : .data + it.target
            Math.writeLittleEndian(bytes + .data + it.offset, Base + target)
        }
    }

    // Writes the segment table after the header, where its bytes were left.
    mtd writeSegments()
    {
        var table: Array!{u8}
        for ref it in .segments
        {
            let address = it.type == .Stack ? 0 : Base + it.offset
            table.addLittleEndian(cast(u32, it.type))
            table.addLittleEndian(cast(u32, it.protection))
            table.addLittleEndian(it.offset)
            table.addLittleEndian(address)
            table.addLittleEndian(address)
            table.addLittleEndian(it.fileSize)
            table.addLittleEndian(it.size)
            table.addLittleEndian(it.align)
        }

        Memory.copy(.bytes.storage() + HeaderSize, table.storage(), table.count)
    }
}
