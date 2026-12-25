#global internal
#global namespace Pe

using Core

private const PageSize  = 4096_u64
private const BlockSize = 512_u64     // Unit of the places in the file

private const HeaderOffset     = 64_u64      // Place of the signature, after the header that DOS reads
private const FixedHeaderSize  = 264_u64     // Size of what goes from there to the table of the sections
private const SectionEntrySize = 40_u64
private const DirectoryCount   = 16_u64

// Addresses that the system tries first.
private const ExecutableBase = 0x1_4000_0000_u64
private const LibraryBase    = 0x1_8000_0000_u64

// Names the tables that the header of a file refers to, by their place in it.
private enum Directory: u8
{
    Exports     = 0
    Imports     = 1
    Resources   = 2
    Exceptions  = 3
    Relocations = 5
    Debug       = 6
    Threads     = 9      // What describes the variables that each thread has a copy of
    Addresses   = 12     // Slots that the loader fills with the addresses of the imports
}

// Tells what a section holds, and what the program can do with it.
#[Swag.EnumFlags]
private enum SectionFlags: u32
{
    Zero        = 0
    Code        = 0x0000_0020
    Data        = 0x0000_0040
    Discardable = 0x0200_0000
    Execute     = 0x2000_0000
    Read        = 0x4000_0000
    Write       = 0x8000_0000
}

private struct Section
{
    name:     string
    flags:    SectionFlags
    address:  u64     // Distance from the start of the file once it is loaded
    size:     u64     // Bytes in memory: what the file does not hold is zero
    offset:   u64     // Place in the file
    fileSize: u64
}

private struct TableRange
{
    address: u64
    size:    u64
}

private struct ImageWriter
{
    program:     *const Native.Program
    bytes:       Array!{u8}
    sections:    Array!{Section}
    directories: [16] TableRange
    base:        u64     // Address of the first byte of the file, unless the system chooses another
    text:        u64     // Addresses of the parts, counted from the base
    constants:   u64
    slots:       u64
    data:        u64
    dataOffset:  u64     // Place of the module data in the file
    textOffset:  u64
    identity:    u64                              // Place in the file of the number of the debug information
    linked:      [Native.LinkedPartCount] u64     // Address of each part of the linked objects
    linkedPlace: [Native.LinkedPartCount] u64     // Place of each one in the file
    linkedIndex: [Native.LinkedPartCount] u16     // Number of the section of each one
    isFixed:     bool                             // The system must load the file at `base`
}

// Writes an executable or a shared library for Windows.
//
// Each part starts on a page of its own once it is loaded:
//
// 1. the code is executed;
// 2. its constants, the tables of the loader, the addresses of the imports and the descriptions of the frames
//    are read, then the table of these on another page;
// 3. the constants of the module data are read;
// 4. the rest of the module data is written;
// 5. what Windows shows about an executable is read;
// 6. the places of the addresses are only there for the loader, which can move the file.
//
// The third and the fourth ones follow each other, for the module data to stay one block.
func writeImage(program: *const Native.Program)->Array!{u8} fail
{
    // The system moves a file by 64 KB at least, which keeps the two low bytes of an address. An executable can
    // also ask to stay in place, when a constant replaces other bytes.
    let module  = program.module
    let isFixed = program.output == .Executable and not Native.canMove(module, 0x03)
    if not isFixed
    {
        try Native.requireMoving(module, 0x03)
    }

    var size = module.data.count + program.code.text.count + program.code.constants.count * 8 + (program.imports.count + program.exports.count) * 128 +
               program.code.functions.count * 256 + 16 * PageSize + (program.output == .Executable ? (unwrap program.resources).icon.count : 0)
    if let linked = program.linked
    {
        for ref part in linked.parts
        {
            size += part.count + PageSize
        }

        size += linked.fields.count * 4
    }

    if size > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    var image = ImageWriter{program: program, isFixed: isFixed, base: program.output == .SharedLibrary ? LibraryBase : ExecutableBase}
    image.bytes.reserve(size - module.data.count + Elf.filledSize(module))
    image.write()
    return #move image.bytes
}

private impl ImageWriter
{
    mtd write()
    {
        let program = .program
        let code    = ref program.code
        let module  = program.module
        .zeros(BlockSize * 2)

        .beginSection(".text", .Code | .Execute | .Read)
        .text       = .address()
        .textOffset = .bytes.count
        .copy(code.text.storage(), code.text.count)
        .endSection()

        .beginSection(".rdata", .Data | .Read)
        .writeSlots()
        .constants = .address()
        .copy(code.constants.storage(), code.constants.count * 8)
        .writeImports()
        if program.output == .SharedLibrary
        {
            .writeExports()
        }

        if program.debugFile
        {
            .writeDebugLink()
        }

        let table = program.hasUnwind ? buildUnwind(code) : UnwindTable{}
        .align(4)
        let infos = .address()
        .copy(table.bytes.storage(), table.bytes.count)
        .endSection()
        if let linked = program.linked
        {
            .writeLinked(linked, .Text)
            .writeLinked(linked, .Constants)
            .writeLinked(linked, .Data)
        }

        if not table.entries.isEmpty() or program.linked
        {
            .writeFrames(ref table, infos)
        }

        if module.data.count
        {
            .writeData()
        }

        if program.output == .Executable
        {
            .beginSection(".rsrc", .Data | .Read)
            let start     = .address()
            let resources = buildResources(unwrap program.resources, start)
            .copy(resources.storage(), resources.count)
            .setDirectory(.Resources, start, resources.count)
            .endSection()
        }

        .writeRelocations()
        .relocate()
        .writeHeaders()
        if let debugFile = program.debugFile
        {
            .writeDebugFile(debugFile)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Bytes and sections

    mtd zeros(count: u64)
    {
        Memory.clear(.bytes.emplaceAddress(cast(u32, count)), count)
    }

    mtd copy(source: *const void, count: u64)
    {
        Memory.copy(.bytes.emplaceAddress(cast(u32, count)), source, count)
    }

    mtd align(size: u64) { .zeros((0 - #wrap .bytes.count) & (size - 1)) }

    mtd name(text: string)
    {
        .bytes.add(cast([..] const u8, text))
        .bytes.add(0_u8)
    }

    // Returns the address of the next byte.
    mtd const address()->u64
    {
        let section = ref .sections[.sections.count - 1]
        return section.address + .bytes.count - section.offset
    }

    mtd beginSection(name: string, flags: SectionFlags)
    {
        var address = PageSize
        if .sections.count
        {
            let last = ref .sections[.sections.count - 1]
            address = (last.address + last.size + PageSize - 1) & ~(PageSize - 1)
        }

        .align(BlockSize)
        .sections.add(Section{name, flags, address, 0, .bytes.count, 0})
    }

    // Ends a section, which holds `extra` zeros after what the file has.
    mtd endSection(extra = 0_u64)
    {
        let section = ref .sections[.sections.count - 1]
        section.size = .bytes.count - section.offset + extra
        .align(BlockSize)
        section.fileSize = .bytes.count - section.offset
    }

    mtd setDirectory(which: Directory, address, size: u64)
    {
        .directories[cast(u8, which)] = TableRange{address, size}
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Tables of the loader

    // Leaves room for the addresses of the imports. Those of a library follow each other, then a zero.
    mtd writeSlots()
    {
        .slots = .address()
        let count = .program.imports.count
        if count
        {
            let size = (count + .program.libraries.count) * 8
            .zeros((size + 15) & ~15_u64)
            .setDirectory(.Addresses, .slots, size)
        }
    }

    // Returns the slot of each import, in the order of the libraries.
    mtd const slotsOfImports()->Array!{u32}
    {
        var result: #returntype
        result.resize(.program.imports.count)
        var next = 0_u32
        for library in .program.libraries
        {
            for ref it, i in .program.imports where it.library == library
            {
                result[i] = next
                next      += 1
            }

            next += 1
        }

        return result
    }

    // Writes the names that the loader looks for, then their places in the slots and in the table that it keeps.
    mtd writeImports()
    {
        const DescriptorSize = 20_u64

        let program = .program
        if program.imports.isEmpty()
        {
            return
        }

        // A name follows a number of two bytes, which guesses its place in the library.
        var names: Array!{u64}
        for ref it in program.imports
        {
            .align(2)
            if it.ordinal != NoValue
            {
                const HasNoName = 1_u64 << 63

                names.add(HasNoName | it.ordinal)
                continue
            }

            names.add(.address())
            .bytes.addLittleEndian(0_u16)
            .name(it.symbol)
        }

        var libraries: Array!{u64}
        for library in program.libraries
        {
            libraries.add(.address())
            .bytes.add(cast([..] const u8, library))
            .name(Utf8.contains(cast([..] const u8, library), '.'_u8) ? "" : ".dll")
        }

        .align(8)
        let lookup = .address()
        let places = .slotsOfImports()
        var table: Array!{u64}
        table.resize(program.imports.count + program.libraries.count)
        for name, i in names
        {
            table[places[i]] = name
        }

        .copy(table.storage(), table.count * 8)
        let slots = .sections.back().offset + .slots - .sections.back().address
        Memory.copy(.bytes.storage() + slots, table.storage(), table.count * 8)

        let start = .address()
        var first = 0_u64
        for i in program.libraries.count
        {
            .bytes.addLittleEndian(cast(u32, lookup + first * 8))
            .bytes.addLittleEndian(0_u64)
            .bytes.addLittleEndian(cast(u32, libraries[i]))
            .bytes.addLittleEndian(cast(u32, .slots + first * 8))
            while table[first] != 0
            {
                first += 1
            }

            first += 1
        }

        .zeros(DescriptorSize)
        .setDirectory(.Imports, start, .address() - start)
    }

    // Writes the functions that the programs which load the library can find by their names, in the order of the
    // names.
    mtd writeExports()
    {
        let exports = ref .program.exports
        if exports.isEmpty()
        {
            return
        }

        var order: Array!{u32}
        for i in cast(u32, exports.count)
        {
            order.add(i)
        }

        order.sort(func|exports|(a, b) => Latin1.compare(cast([..] const u8, exports[a].symbol), cast([..] const u8, exports[b].symbol)))

        .align(4)
        let start = .address()
        let count = cast(u32, exports.count)
        let table = start + 40
        let names = table + count * 4
        let ranks = names + count * 4
        let texts = ranks + count * 2

        // The name of the library comes first among the names.
        let own = .program.name.count ? .program.name : "library.dll"
        .bytes.addLittleEndian(0_u32)
        .bytes.addLittleEndian(0_u32)
        .bytes.addLittleEndian(0_u32)
        .bytes.addLittleEndian(cast(u32, texts))
        .bytes.addLittleEndian(1_u32)     // Number of the first function
        .bytes.addLittleEndian(count)
        .bytes.addLittleEndian(count)
        .bytes.addLittleEndian(cast(u32, table))
        .bytes.addLittleEndian(cast(u32, names))
        .bytes.addLittleEndian(cast(u32, ranks))
        for ref it in deref exports
        {
            .bytes.addLittleEndian(cast(u32, .text + .program.code.functions[it.function].start))
        }

        var text = texts + own.count + 1
        for index in order
        {
            .bytes.addLittleEndian(cast(u32, text))
            text += exports[index].symbol.count + 1
        }

        for index in order
        {
            .bytes.addLittleEndian(cast(u16, index))
        }

        .name(own)
        for index in order
        {
            .name(exports[index].symbol)
        }

        .setDirectory(.Exports, start, .address() - start)
    }

    // Tells where the debug information is: the name of its file, and a number that must be the same there.
    mtd writeDebugLink()
    {
        const EntrySize = 28_u64
        const IsPdb     = 2_u32
        const Mark      = "RSDS"

        .align(4)
        let start = .address()
        let place = .bytes.count + EntrySize
        let size  = Mark.count + #sizeof(DebugIdentity) + 4 + .program.debugName.count + 1
        .bytes.addLittleEndian(0_u64)
        .bytes.addLittleEndian(0_u32)
        .bytes.addLittleEndian(IsPdb)
        .bytes.addLittleEndian(cast(u32, size))
        .bytes.addLittleEndian(cast(u32, start + EntrySize))
        .bytes.addLittleEndian(cast(u32, place))
        .bytes.add(cast([..] const u8, Mark))
        .identity = .bytes.count
        .zeros(#sizeof(DebugIdentity))
        .bytes.addLittleEndian(DebugAge)
        .name(.program.debugName)
        .setDirectory(.Debug, start, EntrySize)
    }

    mtd writeDebugFile(debugFile: *Array!{u8})
    {
        var sections: Array!{DebugSection}
        for ref it in .sections
        {
            sections.add(DebugSection{it.name, cast(u32, it.flags), cast(u32, it.address), cast(u32, it.size), cast(u32, it.offset), cast(u32, it.fileSize)})
        }

        var identity: DebugIdentity
        deref debugFile = buildPdb(.program, sections.toSlice(), cast(u32, .data), ref identity)
        Memory.copy(.bytes.storage() + .identity, ref identity, #sizeof(DebugIdentity))
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Linked objects

    // Writes a part of the linked objects in a section of its own.
    mtd writeLinked(linked: *const Native.Linked, part: Native.LinkedPart)
    {
        const Names: [3] string       = [".rdata2", ".text2", ".data2"]
        const Flags: [3] SectionFlags = [.Data | .Read, .Code | .Execute | .Read, .Data | .Read | .Write]

        let index = cast(u8, part)
        let bytes = ref linked.parts[index]
        if bytes.isEmpty()
        {
            return
        }

        .beginSection(Names[index], Flags[index])
        .linked[index]      = .address()
        .linkedPlace[index] = .bytes.count
        .linkedIndex[index] = cast(u16, .sections.count)
        .copy(bytes.storage(), bytes.count)
        .endSection()
        if part == .Constants and linked.threads != NoValue
        {
            const DirectorySize = 40_u64

            .setDirectory(.Threads, .linked[index] + linked.threads, DirectorySize)
        }
    }

    // Writes the addresses that the linked objects need.
    mtd relocateLinked(linked: *const Native.Linked)
    {
        let bytes = .bytes.storage()
        let slots = .slotsOfImports()
        for ref it in linked.fields
        {
            let part    = cast(u8, it.part)
            let address = cast(s64, .linked[part] + it.offset)
            let place   = bytes + .linkedPlace[part] + it.offset
            var target  = it.addend + cast(s64, it.place.offset)
            switch it.place.target
            {
            case .Nothing: target -= cast(s64, .base)
            case .Part:    target += cast(s64, .linked[cast(u8, it.place.part)])
            case .Slot:    target += cast(s64, .slots + slots[it.place.index] * 8_u64)
            case .Image:   break
            case .Import:  unreachable
            }

            switch it.form
            {
            case .Address:
                Math.writeLittleEndian(place, target + cast(s64, .base))

            case .Distance:
                Math.writeLittleEndian(place, cast(s32, target - address))

            case .SectionIndex:
                Math.writeLittleEndian(place, .linkedIndex[cast(u8, it.place.part)])

            case .Address4, .Distance8:
                unreachable

            case .Image4:

                // Zero stands for nothing here.
                Math.writeLittleEndian(place, it.place.target == .Nothing ? 0_u32 : cast(u32, target))
            }
        }
    }

    // Writes the table that finds the description of a frame, among those at `infos`, by the address of the function.
    // The tools that read a file look for it in a section of its own.
    mtd writeFrames(table: *const UnwindTable, infos: u64)
    {
        .beginSection(".pdata", .Data | .Read)
        let start = .address()
        for ref it in table.entries
        {
            .bytes.addLittleEndian(cast(u32, .text + it.start))
            .bytes.addLittleEndian(cast(u32, .text + it.end))
            .bytes.addLittleEndian(cast(u32, infos + it.info))
        }

        if let linked = .program.linked
        {
            // Their code comes after ours.
            let part  = cast(u8, Native.LinkedPart.Frames)
            let bytes = ref linked.parts[part]
            .linked[part]      = .address()
            .linkedPlace[part] = .bytes.count
            .copy(bytes.storage(), bytes.count)
        }

        .setDirectory(.Exceptions, start, .address() - start)
        .endSection()
    }

    // Lists the places that hold an address, for the loader to change them when it moves the file.
    mtd writeRelocations()
    {
        const Address64 = 0xA000_u16

        let module = .program.module
        if .isFixed
        {
            return
        }

        var places: Array!{u64}
        places.reserve(module.relocations.count)
        if let linked = .program.linked
        {
            for ref it in linked.fields where it.form == .Address and it.place.target != .Nothing
            {
                places.add(.linked[cast(u8, it.part)] + it.offset)
            }
        }

        for ref it in module.relocations
        {
            places.add(.data + it.offset)
        }

        if places.isEmpty()
        {
            return
        }

        places.sort()
        .beginSection(".reloc", .Data | .Read | .Discardable)
        let start = .address()
        var i     = 0_u64
        while i < places.count
        {
            // A block lists the places of one page.
            let page  = places[i] & ~(PageSize - 1)
            let block = .bytes.count
            .bytes.addLittleEndian(cast(u32, page))
            .bytes.addLittleEndian(0_u32)
            while i < places.count and places[i] < page + PageSize
            {
                .bytes.addLittleEndian(cast(u16, Address64 | cast(u16, places[i] - page)))
                i += 1
            }

            .align(4)
            Math.writeLittleEndian(.bytes.storage() + block + 4, cast(u32, .bytes.count - block))
        }

        .setDirectory(.Relocations, start, .address() - start)
        .endSection()
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Module data

    // Writes the module data, whose first `constantSize` bytes end where a page does.
    mtd writeData()
    {
        let data     = ref .program.module.data
        let constant = .program.constantSize
        let filled   = Math.max(Elf.filledSize(.program.module), constant)
        if constant
        {
            .beginSection(".const", .Data | .Read)
            .zeros((0 - #wrap constant) & (PageSize - 1))
            .data       = .address()
            .dataOffset = .bytes.count
            .copy(data.storage(), constant)
            .endSection()
        }

        if data.count > constant
        {
            // The first section is a whole number of pages and of blocks, so that both are one block.
            .beginSection(".data", .Data | .Read | .Write)
            if not constant
            {
                .data       = .address()
                .dataOffset = .bytes.count
            }

            .copy(data.storage() + constant, filled - constant)
            .endSection(data.count - filled)
        }
    }

    // Writes the distances and the addresses that depend on the place of each part.
    mtd relocate()
    {
        let bytes  = .bytes.storage()
        let places = .slotsOfImports()
        for ref it in .program.code.relocations
        {
            var target: u64
            switch it.kind
            {
            case .Constants: target = .constants
            case .Data:      target = .data
            case .Import:    target = .slots + places[it.target] * 8_u64
            case .Image:     target = 0
            case .Linked:    target = .linked[cast(u8, Native.LinkedPart.Data)] + it.target
            case .Loaded, .Protected, .ProtectedLimit, .FixedData, .FixedCode: unreachable
            }

            let place = .text + it.offset
            Math.writeLittleEndian(bytes + .textOffset + it.offset, cast(s32, cast(s64, target) + it.addend - cast(s64, place)))
        }

        if let linked = .program.linked
        {
            .relocateLinked(linked)
        }

        for ref it in .program.module.relocations
        {
            let target = it.isFunction ? .text + .program.code.functions[it.target].start : .data + it.target
            let place  = bytes + .dataOffset + it.offset
            Math.writeLittleEndian(place, it.wordOf(.base + target, Math.readLittleEndian!{u64}(.program.module.data.storage() + it.offset)))
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Headers

    // Writes the headers at the start of the file, where their bytes were left.
    mtd writeHeaders()
    {
        const MachineX64       = 0x8664_u16
        const OptionalSize     = 240_u16
        const HasNoRelocation  = 0x0001_u16
        const IsExecutable     = 0x0002_u16
        const CanUseAllMemory  = 0x0020_u16
        const IsLibrary        = 0x2000_u16
        const HasWideAddresses = 0x020B_u16
        const WindowSystem     = 2_u16
        const ConsoleSystem    = 3_u16
        const StackSize        = 0x80_0000_u64     // As much as Linux gives to the first thread
        const HeapSize         = 0x10_0000_u64

        // Any address, also above four gigabytes, no code in the data, and no change for a remote session.
        const Security   = 0x8160_u16
        const CanBeMoved = 0x0060_u16

        let program   = .program
        let code      = ref program.code
        let isLibrary = program.output == .SharedLibrary
        let last      = ref .sections[.sections.count - 1]
        var codeSize, dataSize: u64
        for ref it in .sections
        {
            codeSize += it.flags & .Code != .Zero ? it.fileSize : 0
            dataSize += it.flags & .Data != .Zero ? it.fileSize : 0
        }

        var header: Array!{u8}
        header.add(cast([..] const u8, "MZ"))
        header.resize(60)
        header.addLittleEndian(cast(u32, HeaderOffset))
        header.add(cast([..] const u8, "PE"))
        header.addLittleEndian(0_u16)

        header.addLittleEndian(MachineX64)
        header.addLittleEndian(cast(u16, .sections.count))
        header.addLittleEndian(0_u32)     // No date: the same program is always the same file
        header.addLittleEndian(0_u64)     // No symbols
        header.addLittleEndian(OptionalSize)
        header.addLittleEndian(cast(u16,
                                    IsExecutable |
                                    CanUseAllMemory |
                                    (isLibrary ? IsLibrary : 0) |
                                    (.isFixed ? HasNoRelocation : 0)))

        header.addLittleEndian(HasWideAddresses)
        header.addLittleEndian(0_u16)
        header.addLittleEndian(cast(u32, codeSize))
        header.addLittleEndian(cast(u32, dataSize))
        header.addLittleEndian(0_u32)
        header.addLittleEndian(code.start.size ? cast(u32, .text + code.start.start) : 0_u32)
        header.addLittleEndian(cast(u32, .text))
        header.addLittleEndian(.base)
        header.addLittleEndian(cast(u32, PageSize))
        header.addLittleEndian(cast(u32, BlockSize))
        header.addLittleEndian(6_u32)     // Version of the system, then of the file, then of the subsystem
        header.addLittleEndian(0_u32)
        header.addLittleEndian(6_u32)
        header.addLittleEndian(0_u32)
        header.addLittleEndian(cast(u32, (last.address + last.size + PageSize - 1) & ~(PageSize - 1)))
        header.addLittleEndian(cast(u32, .sections[0].offset))
        header.addLittleEndian(0_u32)
        header.addLittleEndian(program.hasWindow ? WindowSystem : ConsoleSystem)
        header.addLittleEndian(cast(u16, .isFixed ? Security & ~CanBeMoved : Security))
        header.addLittleEndian(StackSize)
        header.addLittleEndian(PageSize)
        header.addLittleEndian(HeapSize)
        header.addLittleEndian(PageSize)
        header.addLittleEndian(0_u32)
        header.addLittleEndian(cast(u32, DirectoryCount))
        for it in .directories
        {
            header.addLittleEndian(cast(u32, it.address))
            header.addLittleEndian(cast(u32, it.size))
        }

        Swag.assert(header.count == HeaderOffset + FixedHeaderSize)
        for ref it in .sections
        {
            let end = header.count + 8
            header.add(cast([..] const u8, it.name))
            header.resize(end)
            header.addLittleEndian(cast(u32, it.size))
            header.addLittleEndian(cast(u32, it.address))
            header.addLittleEndian(cast(u32, it.fileSize))
            header.addLittleEndian(it.fileSize ? cast(u32, it.offset) : 0_u32)
            header.addLittleEndian(0_u64)
            header.addLittleEndian(0_u32)
            header.addLittleEndian(cast(u32, it.flags))
        }

        Swag.assert(header.count <= .sections[0].offset)
        Memory.copy(.bytes.storage(), header.storage(), header.count)
    }
}
