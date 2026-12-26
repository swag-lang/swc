#global internal
#global namespace Elf

using Core

// Address of the first byte of a file that cannot move. The other bytes keep the same distance from it
// as in the file.
private const FixedBase = 0x40_0000_u64
private const PageSize  = 4096_u64

// Room for the segment table, which is written last.
private const MaxSegments = 12_u64

private enum SegmentType: u32
{
    Load        = 1
    Dynamic     = 2
    Interpreter = 3
    Headers     = 6
    Unwind      = 0x6474_E550     // Finds how to leave a function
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
    Initialize   = 12              // Function that the loader calls first
    Finalize     = 13              // Function that the loader calls last
    Name         = 14              // Name that the programs linked with the library look for
    RunPath      = 29              // Where to look first for the libraries
    Debug        = 21              // A place for the loader to help a debugger
    Versions     = 0x6FFF_FFF0     // Version of each symbol
    RelativeRela = 0x6FFF_FFF9     // Number of relocations that need no symbol, which come first
    Flags        = 0x6FFF_FFFB
    VersionNeeds = 0x6FFF_FFFE
    NeedCount    = 0x6FFF_FFFF     // Number of libraries that must have some versions
}

private struct ImageWriter
{
    using out:   Writer
    program:     *const Native.Program
    segments:    Array!{Segment}
    dynamic:     Array!{u8}     // Table for the loader
    base:        u64            // Address of the first byte of the file
    symbolTable: u64            // Offset of the symbols that the loader reads
    loaded:      u64            // Offset of the relocations that the loader applies
    protected:   u64            // Offset of the first page that the loader protects
    slots:       u64            // Offset of the addresses of the imports
    text:        u64            // Offset of the code
    constants:   u64            // Offset of its constants
    data:        u64            // Offset of the module data
    section:     u32            // Index of the section of the code
    linked:      [Native.LinkedPartCount] u64     // Offset of each part of the linked objects
    linkedData:  u32            // Index of the section of their data

    // The constants of the module data hold addresses that are only known once the file has one: they
    // are written before they are protected, as the slots are.
    isLateConstant: bool
}

// Writes an executable or a shared library.
//
// Each part starts on a page of its own, so no byte of the file is seen with two protections:
//
// 1. the headers, what the loader reads and the constants of the code are read;
// 2. the code is executed;
// 3. the table of the loader and the addresses of the imports are written by the loader, then read;
// 4. the constants of the module data are read;
// 5. the rest of the module data is written.
//
// The last two parts are next to each other, for the module data to stay one block. Constants that
// the loader writes belong to the third part.
//
// A file that can move and has no loader applies its relocations itself, before anything else runs.
func writeImage(program: *const Native.Program)->Array!{u8} fail
{
    let module = program.module
    var size   = module.data.count + program.code.text.count + program.code.constants.count * 8 + 8 * PageSize
    size += (program.imports.count + program.exports.count + module.functions.count) * 128
    size += program.code.functions.count * 128 + program.code.map.frames.count * 8
    size += program.isRelocatable ? module.relocations.count * RelaSize : 0
    if let linked = program.linked
    {
        for ref part in linked.parts
        {
            size += part.count + PageSize
        }

        size += (linked.fields.count + linked.copies.count) * RelaSize + linked.frames.count * 8
    }

    if size > cast(u64, Swag.S32.Max) - FixedBase
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    if program.isRelocatable
    {
        // The loader moves a file by whole pages, which keeps the low byte of an address.
        try Native.requireMoving(module, 0x01)
    }

    var image = ImageWriter{program: program, base: program.isRelocatable ? 0_u64 : FixedBase}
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
        let isDynamic    = .program.isRelocatable or .program.imports.count != 0
        if .program.isRelocatable
        {
            for ref it in module.relocations where it.offset < constantSize
            {
                .isLateConstant = true
            }
        }

        .zeros(HeaderSize + MaxSegments * SegmentSize)
        .sections.add(Section{align: 0})
        if isDynamic
        {
            .writeLoaderTables()
        }

        .align(16)
        .constants = .size()
        .copy(code.constants.storage(), code.constants.count * 8)
        discard .endLoaded(Section{name: ".rodata", type: .Program, flags: .Allocated, align: 16}, .constants)
        .writeLinked(.Constants)
        if .program.hasUnwind
        {
            .writeFrames()
        }

        .endSegment(.Read, 0, .size())

        .align(PageSize)
        .text = .size()
        .copy(code.text.storage(), code.text.count)
        .section = .endLoaded(Section{name: ".text", type: .Program, flags: .Allocated | .Instructions, align: Native.LinkedAlign}, .text)
        .writeLinked(.Text)
        .endSegment(.Read | .Execute, .text, .size() - .text)
        if .program.linked != null
        {
            .align(PageSize)
            let start = .size()
            .writeLinked(.Data)
            .linkedData = cast(u32, .sections.count - 1)
            .endSegment(.Read | .Write, start, .size() - start)
        }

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
        if isDynamic
        {
            .fillLoaderTables()
        }

        if .program.sources.count
        {
            discard .debugInfo(.program, .base + .text, .base + .data)
        }

        if .program.hasSymbols
        {
            discard .symbols(.program, .section, .base + .text, [])
        }

        let entry = code.start.size ? .base + .text + code.start.start : 0
        .finish(.program.isRelocatable ? .Shared : .Executable, entry, cast(u16, .segments.count))
        .writeSegments()
    }

    // Writes a part of the objects of other languages, whose addresses come later.
    mtd writeLinked(part: Native.LinkedPart)
    {
        const Names: [3] string       = [".rodata.linked", ".text.linked", ".data.linked"]
        const Flags: [3] SectionFlags = [.Allocated, .Allocated | .Instructions, .Allocated | .Writable]

        if let linked = .program.linked
        {
            let index = cast(u8, part)
            let bytes = ref linked.parts[index]
            .align(Native.LinkedAlign)
            .linked[index] = .size()
            .copy(bytes.storage(), bytes.count)
            discard .endLoaded(Section{name: Names[index], type: .Program, flags: Flags[index], align: Native.LinkedAlign}, .linked[index])
        }
    }

    // Returns the offset of what a field of the linked objects refers to.
    mtd const offsetOf(place: *const Native.LinkedPlace)->s64
    {
        switch place.target
        {
        case .Nothing:
            return cast(s64, place.offset) - cast(s64, .base)

        case .Part:
            return cast(s64, .linked[cast(u8, place.part)] + place.offset)

        case .Slot:
            return cast(s64, .slots + place.index * 8_u64)

        case .Import:
            return -cast(s64, .base)     // The loader writes it

        case .Image:
            unreachable     // Only Windows has it
        }
    }

    // Writes the addresses that the linked objects need.
    mtd relocateLinked(linked: *const Native.Linked)
    {
        let bytes = .bytes.storage()
        for ref it in linked.fields
        {
            let place  = .linked[cast(u8, it.part)] + it.offset
            let target = .offsetOf(ref it.place) + it.addend
            switch it.form
            {
            case .Address:   Math.writeLittleEndian(bytes + place, target + cast(s64, .base))
            case .Address4:  Math.writeLittleEndian(bytes + place, cast(u32, target + cast(s64, .base)))
            case .Distance:  Math.writeLittleEndian(bytes + place, cast(s32, target - cast(s64, place)))
            case .Distance8: Math.writeLittleEndian(bytes + place, target - cast(s64, place))
            case .Image4, .SectionIndex: unreachable
            }
        }
    }

    mtd endLoaded(section: Section, offset: u64)->u32
    {
        var added = section
        added.address = .base + offset
        return .endSection(added, offset)
    }

    // Adds a segment of `size` bytes that holds what follows `offset`, then zeros.
    mtd endSegment(protection: Protection, offset, size: u64)
    {
        .segments.add(Segment{.Load, protection, offset, .size() - offset, size, PageSize})
    }

    // Writes how to leave each function, after the table that finds it. The code follows on the next
    // page.
    mtd writeFrames()
    {
        var table = Dwarf.buildFrames(ref .program.code)
        .align(8)
        let start  = .size()
        let linked = .program.linked
        let length = Dwarf.indexSize(ref table, linked)
        let frames = (start + length + 7) & ~7_u64
        let others = frames + table.bytes.count     // The records of the linked objects
        let size   = table.bytes.count + (linked ? linked.parts[cast(u8, Native.LinkedPart.Frames)].count : 0)
        let text   = (frames + size + PageSize - 1) & ~(PageSize - 1)
        let code   = (text + .program.code.text.count + Native.LinkedAlign - 1) & ~(Native.LinkedAlign - 1)
        let index  = Dwarf.buildFrameIndex(ref table, start, frames, text, linked, others, code)
        Swag.assert(index.count == length)
        .copy(index.storage(), length)
        discard .endLoaded(Section{name: ".eh_frame_hdr", type: .Program, flags: .Allocated, align: 8}, start)
        .segments.add(Segment{.Unwind, .Read, start, length, length, 4})

        for ref it in table.fields
        {
            let distance = cast(s64, text + it.target) - cast(s64, frames + it.offset)
            Math.writeLittleEndian(table.bytes.storage() + it.offset, cast(s32, distance))
        }

        .align(8)
        .copy(table.bytes.storage(), table.bytes.count)
        if linked
        {
            let part = cast(u8, Native.LinkedPart.Frames)
            .linked[part] = .size()
            .copy(linked.parts[part].storage(), linked.parts[part].count)
        }

        discard .endLoaded(Section{name: ".eh_frame", type: .Program, flags: .Allocated, align: 8}, frames)
    }

    mtd addDynamic(tag: DynamicTag, value: u64)
    {
        .dynamic.addLittleEndian(cast(u64, tag))
        .dynamic.addLittleEndian(value)
    }

    // Writes the path of the loader and what it looks for. The symbols and the relocations are left
    // empty: they need the address of what follows.
    mtd writeLoaderTables()
    {
        const PositionIndependent = 0x0800_0000_u64

        let program = .program
        var names:   Names
        var symbols: Array!{string}
        for ref it in program.imports
        {
            symbols.add(it.symbol)
        }

        if program.output == .SharedLibrary
        {
            for ref it in program.exports
            {
                symbols.add(it.symbol)
            }
        }

        var start = .size()
        if program.output == .Executable and program.imports.count
        {
            .bytes.add(cast([..] const u8, program.loader))
            .bytes.add(0_u8)
            .segments.add(Segment{.Headers, .Read, HeaderSize, 0, 0, 8})
            discard .endLoaded(Section{name: ".interp", type: .Program, flags: .Allocated}, start)
            .segments.add(Segment{.Interpreter, .Read, start, .size() - start, .size() - start, 1})
        }

        let table = cast(u32, .sections.count + 1)     // Index of the section of the symbols
        .align(8)
        start = .size()
        .writeHash(symbols.toSlice())
        discard .endLoaded(Section{name: ".hash", type: .Hash, flags: .Allocated, link: table, align: 8, entry: 4}, start)
        .addDynamic(.Hash, .base + start)

        .align(8)
        .symbolTable = .size()
        .zeros((1 + symbols.count) * SymbolSize)
        discard .endLoaded(Section{name: ".dynsym", type: .DynamicSymbols, flags: .Allocated, link: table + 1, info: 1, align: 8, entry: SymbolSize}, .symbolTable)
        .addDynamic(.Symbols, .base + .symbolTable)
        .addDynamic(.SymbolEntry, SymbolSize)

        // `fillLoaderTables` adds the names in this order again.
        discard names.add("")
        for symbol in symbols
        {
            discard names.add(symbol)
        }

        var versions: VersionTable
        var origin:   u32
        versions.find(program, symbols.count)
        for library in program.libraries
        {
            let place = names.add(library)
            origin = library == LibraryC ? place : origin
            .addDynamic(.Needed, place)
        }

        var places: Array!{u32}
        for name in versions.names
        {
            places.add(names.add(name))
        }

        if program.name.count
        {
            .addDynamic(.Name, names.add(program.name))
        }

        if program.runPath.count
        {
            .addDynamic(.RunPath, names.add(program.runPath))
        }

        start = .size()
        .names(ref names)
        discard .endLoaded(Section{name: ".dynstr", type: .Strings, flags: .Allocated}, start)
        .addDynamic(.Strings, .base + start)
        .addDynamic(.StringsBytes, .size() - start)

        if places.count
        {
            .align(8)
            start = .size()
            for number in versions.symbols
            {
                .bytes.addLittleEndian(number)
            }

            discard .endLoaded(Section{name: ".gnu.version", type: .SymbolVersions, flags: .Allocated, link: table, align: 2, entry: 2}, start)
            .addDynamic(.Versions, .base + start)

            .align(8)
            start = .size()
            .bytes.add(versions.needs(origin, places.toSlice()).toSlice())
            discard .endLoaded(Section{name: ".gnu.version_r", type: .VersionNeeds, flags: .Allocated, link: table + 1, info: 1, align: 8}, start)
            .addDynamic(.VersionNeeds, .base + start)
            .addDynamic(.NeedCount, 1)
        }

        let relativeCount = program.isRelocatable ? program.module.relocations.count : 0
        let linkedCount   = program.linked ? program.linked.loadedCount(program.isRelocatable) : {moving: 0_u64, named: 0_u64}
        let movingCount   = relativeCount + linkedCount.moving
        let bytes         = (movingCount + linkedCount.named + program.imports.count) * RelaSize
        .align(8)
        .loaded = .size()
        .zeros(bytes)
        discard .endLoaded(Section{name: ".rela.dyn", type: .Rela, flags: .Allocated, link: table, align: 8, entry: RelaSize}, .loaded)
        if bytes
        {
            .addDynamic(.Rela, .base + .loaded)
            .addDynamic(.RelaBytes, bytes)
            .addDynamic(.RelaEntry, RelaSize)
        }

        if movingCount
        {
            .addDynamic(.RelativeRela, movingCount)
        }

        if program.output == .Executable
        {
            .addDynamic(.Debug, 0)
            if program.isRelocatable
            {
                .addDynamic(.Flags, PositionIndependent)
            }
        }
    }

    // Writes the table that finds a symbol by its name. Symbol zero is the empty one.
    mtd writeHash(symbols: [..] const string)
    {
        // An odd number of buckets, with less than two symbols each on average.
        let bucketCount = cast(u32, symbols.count / 2) | 1
        var buckets, chain: Array!{u32}
        buckets.resize(bucketCount)
        chain.resize(symbols.count + 1)
        for symbol, i in symbols
        {
            let index  = cast(u32, i + 1)
            let bucket = hashOf(symbol) % bucketCount
            chain[index]    = buckets[bucket]
            buckets[bucket] = index
        }

        .bytes.addLittleEndian(bucketCount)
        .bytes.addLittleEndian(cast(u32, chain.count))
        for value in buckets
        {
            .bytes.addLittleEndian(value)
        }

        for value in chain
        {
            .bytes.addLittleEndian(value)
        }
    }

    // Writes the symbols and the relocations, for which `writeLoaderTables` left room.
    mtd fillLoaderTables()
    {
        let program = .program
        var names:   Names
        var symbols: Writer
        symbols.symbol(names.add(""), .None, 0, 0, 0)
        for ref it in program.imports
        {
            symbols.symbol(names.add(it.symbol), .GlobalUnknown, 0, 0, 0)
        }

        if let linked = program.linked
        {
            // The libraries use the copy of a variable too.
            for ref it in linked.copies
            {
                var copy: Writer
                let name = Math.readLittleEndian!{u32}(symbols.bytes.storage() + (it.import + 1) * SymbolSize)
                copy.symbol(name, .GlobalData, .linkedData, .base + .linked[cast(u8, Native.LinkedPart.Data)] + it.offset, it.size)
                Memory.copy(symbols.bytes.storage() + (it.import + 1) * SymbolSize, copy.bytes.storage(), SymbolSize)
            }
        }

        if program.output == .SharedLibrary
        {
            for ref it in program.exports
            {
                let range = program.code.functions[it.function]
                symbols.symbol(names.add(it.symbol), .GlobalFunction, .section, .base + .text + range.start, range.size)
            }
        }

        Memory.copy(.bytes.storage() + .symbolTable, symbols.bytes.storage(), symbols.bytes.count)

        var table: Writer
        if program.isRelocatable
        {
            for ref it in program.module.relocations
            {
                table.rela(.data + it.offset, 0, .Relative, cast(s64, .addressOf(it)))
            }
        }

        if let linked = program.linked
        {
            for ref it in linked.fields where program.isRelocatable and
                                              it.form == .Address and
                                              it.place.target != .Import and
                                              it.place.target != .Nothing
            {
                table.rela(.linked[cast(u8, it.part)] + it.offset, 0, .Relative, .offsetOf(ref it.place) + it.addend)
            }

            for ref it in linked.fields where it.form == .Address and it.place.target == .Import
            {
                table.rela(.base + .linked[cast(u8, it.part)] + it.offset, it.place.index + 1, .Address, it.addend)
            }

            for ref it in linked.copies
            {
                table.rela(.base + .linked[cast(u8, Native.LinkedPart.Data)] + it.offset, it.import + 1, .Copy, 0)
            }
        }

        for i in cast(u32, program.imports.count)
        {
            table.rela(.base + .slots + i * 8_u64, i + 1, .GlobalSlot, 0)
        }

        if table.bytes.count
        {
            Memory.copy(.bytes.storage() + .loaded, table.bytes.storage(), table.bytes.count)
        }
    }

    // Writes what the loader changes: its table and a slot for each import.
    mtd writeSlots()
    {
        let functions = ref .program.code.functions
        if .program.initialize != NoValue
        {
            .addDynamic(.Initialize, .base + .text + functions[.program.initialize].start)
        }

        if .program.finalize != NoValue
        {
            .addDynamic(.Finalize, .base + .text + functions[.program.finalize].start)
        }

        .addDynamic(.End, 0)
        .align(PageSize)
        .protected = .size()
        .copy(.dynamic.storage(), .dynamic.count)
        var strings = 0_u32
        for ref section, i in .sections where section.name == ".dynstr"
        {
            strings = cast(u32, i)
        }

        discard .endLoaded(Section{name: ".dynamic", type: .Dynamic, flags: .Allocated | .Writable, link: strings, align: 8, entry: DynamicSize}, .protected)
        .segments.add(Segment{.Dynamic, .Read | .Write, .protected, .dynamic.count, .dynamic.count, 8})

        .slots = .size()
        if .program.imports.count
        {
            .zeros(.program.imports.count * 8)
            discard .endLoaded(Section{name: ".got", type: .Program, flags: .Allocated | .Writable, align: 8, entry: 8}, .slots)
        }

        if not .isLateConstant
        {
            .endProtected()
        }
    }

    // Ends the part that the loader writes, then protects. It protects whole pages: these hold nothing
    // else.
    mtd endProtected()
    {
        let size = (.size() - .protected + PageSize - 1) & ~(PageSize - 1)
        .endSegment(.Read | .Write, .protected, size)
        .segments.add(Segment{.Relro, .Read, .protected, .size() - .protected, size, 1})
    }

    // Writes the module data, whose first `constantSize` bytes end where a page does.
    mtd writeData(constantSize: u64)
    {
        let data   = ref .program.module.data
        let filled = Math.max(filledSize(.program.module), constantSize)
        if .isLateConstant
        {
            // The rest of the page before them holds nothing: every part has its own protection.
            .align(16)
            .zeros((0 - #wrap (.size() + constantSize)) & (PageSize - 1))
        }
        else
        {
            .align(PageSize)
            .zeros((0 - #wrap constantSize) & (PageSize - 1))
        }

        .data = .size()
        .copy(data.storage(), constantSize)
        if .isLateConstant
        {
            discard .endLoaded(Section{name: ".data.rel.ro", type: .Program, flags: .Allocated | .Writable, align: 16}, .data)
            .endProtected()
        }
        else if constantSize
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
            .sections.add(Section{".bss", .Zeros, .Allocated | .Writable, .base + .size(), .size(), data.count - filled, align: 16})
        }

        if data.count > constantSize
        {
            .endSegment(.Read | .Write, start, data.count - constantSize)
        }
    }

    mtd const addressOf(relocation: *const IrRelocation)->u64
    {
        let address = .base +
                      (relocation.isFunction
                       ? .text + .program.code.functions[relocation.target].start
                       : .data + relocation.target)
        return relocation.wordOf(address, Math.readLittleEndian!{u64}(.program.module.data.storage() + relocation.offset))
    }

    // Writes the distances and the addresses that depend on the place of each part.
    mtd relocate()
    {
        let bytes = .bytes.storage()
        for ref it in .program.code.relocations
        {
            var target: u64
            switch it.kind
            {
            case .Constants:
                target = .constants

            case .Data:
                target = .data

            case .FixedData:
                Math.writeLittleEndian(bytes + .text + it.offset, cast(u32, cast(s64, .base + .data) + it.addend))
                continue

            case .FixedCode:
                Math.writeLittleEndian(bytes + .text + it.offset, cast(u32, cast(s64, .base + .text) + it.addend))
                continue

            case .Import:
                target = .slots + it.target * 8_u64

            case .Linked:
                target = .linked[cast(u8, Native.LinkedPart.Data)] + it.target

            case .Image:
                target = 0

            case .Loaded:
                target = .loaded

            case .Protected:
                target = .protected

            case .ProtectedLimit:
                target = .protectedLimit()
            }

            let place = .text + it.offset
            Math.writeLittleEndian(bytes + place, cast(s32, cast(s64, target) + it.addend - cast(s64, place)))
        }

        for ref it in .program.module.relocations
        {
            Math.writeLittleEndian(bytes + .data + it.offset, .addressOf(it))
        }

        if let linked = .program.linked
        {
            .relocateLinked(linked)
        }
    }

    mtd const protectedLimit()->u64
    {
        for ref it in .segments where it.type == .Relro
        {
            return it.offset + it.size
        }

        return 0
    }

    // Writes the segment table after the header, where its bytes were left.
    mtd writeSegments()
    {
        var table: Array!{u8}
        for ref it in .segments
        {
            if it.type == .Headers
            {
                it.size     = .segments.count * SegmentSize
                it.fileSize = it.size
            }

            let address = it.type == .Stack ? 0 : .base + it.offset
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
