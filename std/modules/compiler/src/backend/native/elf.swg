#global internal
#global namespace Elf

using Core

// The records and the numbers of the ELF format, as the System V ABI gives them for x86-64.

const HeaderSize  = 64_u64
const SegmentSize = 56_u64
const SectionSize = 64_u64
const SymbolSize  = 24_u64
const RelaSize    = 24_u64
const DynamicSize = 16_u64

// Names the kinds of file.
enum FileType: u16
{
    Relocatable = 1
    Executable  = 2
    Shared      = 3     // A library, or an executable that can go anywhere
}

// Names what a section holds.
enum SectionType: u32
{
    None           = 0
    Program        = 1
    Symbols        = 2
    Strings        = 3
    Rela           = 4
    Hash           = 5
    Dynamic        = 6
    Zeros          = 8     // Nothing in the file
    DynamicSymbols = 11
    Constructors   = 14              // Addresses of functions to run at the start
    Destructors    = 15              // Addresses of functions to run at the end
    VersionNeeds   = 0x6FFF_FFFE     // Versions that a library must have
    SymbolVersions = 0x6FFF_FFFF     // Version of each symbol of the loader
}

// Tells what the program can do with a section.
#[Swag.EnumFlags]
enum SectionFlags: u64
{
    Zero         = 0
    Writable     = 0x1
    Allocated    = 0x2
    Instructions = 0x4
    InfoIsLink   = 0x40
}

// Names the kinds of symbol, with the binding in the high bits.
enum SymbolType: u8
{
    None           = 0
    LocalFunction  = 0x02
    LocalSection   = 0x03
    GlobalUnknown  = 0x10
    GlobalData     = 0x11
    GlobalFunction = 0x12
}

// Names the kinds of relocation.
enum RelaType: u32
{
    Address      = 1      // 64-bit address
    Distance     = 2      // 32-bit distance
    Copy         = 5      // The variable of a library, copied by the loader
    GlobalSlot   = 6      // 64-bit address of a symbol, written by the loader
    Relative     = 8      // 64-bit address of a byte of the file, written by the loader
    Offset       = 10     // 32-bit address, for a place in a section that is not loaded
    SlotDistance = 9      // 32-bit distance to a slot with the address of a symbol
}

// Describes a section of a file.
struct Section
{
    name:    string = ""
    type:    SectionType
    flags:   SectionFlags
    address: u64
    offset:  u64
    size:    u64
    link:    u32
    info:    u32
    align:   u64    = 1
    entry:   u64     // Size of a record, for a table
}

// Holds zero-terminated names. A name is known by its offset.
struct Names
{
    bytes: Array!{u8}
}

impl Names
{
    mtd add(name: string)->u32
    {
        // The first byte is the empty name.
        if .bytes.isEmpty()
        {
            .bytes.add(0_u8)
        }

        if not name.count
        {
            return 0
        }

        let offset = cast(u32, .bytes.count)
        .bytes.add(cast([..] const u8, name))
        .bytes.add(0_u8)
        return offset
    }
}

// Writes the bytes of a file from the first to the last, then its section table.
struct Writer
{
    bytes:    Array!{u8}
    sections: Array!{Section}
}

impl Writer
{
    mtd const size()->u64
        where never writes => .bytes.count

    // Fills with zeros up to a multiple of `size`, a power of two.
    mtd align(size: u64) { .zeros((0 - #wrap .size()) & (size - 1)) }

    mtd zeros(count: u64)
    {
        Memory.clear(.bytes.emplaceAddress(cast(u32, count)), count)
    }

    mtd copy(source: *const void, count: u64)
    {
        Memory.copy(.bytes.emplaceAddress(cast(u32, count)), source, count)
    }

    mtd names(names: *const Names) { .copy(names.bytes.storage(), names.bytes.count) }

    // Adds `section`, which holds what follows `offset`, and returns its index.
    mtd endSection(section: Section, offset: u64)->u32
        where ends .sections
    {
        var added = section
        added.offset = offset
        added.size   = .size() - offset
        .sections.add(added)
        return cast(u32, .sections.count - 1)
    }

    mtd symbol(name: u32, type: SymbolType, section: u32, value, size: u64)
    {
        .bytes.addLittleEndian(name)
        .bytes.add(cast(u8, type))
        .bytes.add(0_u8)
        .bytes.addLittleEndian(cast(u16, section))
        .bytes.addLittleEndian(value)
        .bytes.addLittleEndian(size)
    }

    mtd rela(offset: u64, symbol: u32, type: RelaType, addend: s64)
    {
        .bytes.addLittleEndian(offset)
        .bytes.addLittleEndian(cast(u32, type))
        .bytes.addLittleEndian(symbol)
        .bytes.addLittleEndian(cast #bit(u64, addend))
    }

    // Writes the symbols of the program and their names, and returns the number of its first import.
    //
    // `section` holds the code, whose first byte is at `address`. The first symbols are those of
    // `sections`. The ones that other files can see must follow the others.
    mtd symbols(program: *const Native.Program, section: u32, address: u64, sections: [..] const u32)->u32
    {
        let code = ref program.code
        var names:      Names
        var isExported: Array!{bool}
        isExported.resize(code.functions.count)
        for ref it in program.exports
        {
            isExported[it.function] = true
        }

        .align(8)
        let first = .size()
        .symbol(names.add(""), .None, 0, 0, 0)
        for index in sections
        {
            .symbol(0, .LocalSection, index, 0, 0)
        }

        for ref range, i in code.functions where program.hasSymbols and not isExported[i]
        {
            .symbol(names.add(program.module.functions[i].name.toString()), .LocalFunction, section, address + range.start, range.size)
        }

        if code.trap.size and program.hasSymbols
        {
            .symbol(names.add("_trap"), .LocalFunction, section, address + code.trap.start, code.trap.size)
        }

        if code.routines.size and program.hasSymbols
        {
            .symbol(names.add("_bytes"), .LocalFunction, section, address + code.routines.start, code.routines.size)
        }

        for ref it in code.systemCalls where program.hasSymbols
        {
            .symbol(names.add(program.module.hosts[it.host].name.toString()), .LocalFunction, section, address + it.range.start, it.range.size)
        }

        let localCount = cast(u32, (.size() - first) / SymbolSize)
        for ref it in program.exports
        {
            let range = code.functions[it.function]
            .symbol(names.add(it.symbol), .GlobalFunction, section, address + range.start, range.size)
        }

        if code.start.size
        {
            .symbol(names.add("_start"), .GlobalFunction, section, address + code.start.start, code.start.size)
        }

        let firstImport = cast(u32, (.size() - first) / SymbolSize)
        for ref it in program.imports
        {
            .symbol(names.add(it.symbol), .GlobalUnknown, 0, 0, 0)
        }

        let link = cast(u32, .sections.count + 1)
        discard .endSection(Section{name: ".symtab", type: .Symbols, link: link, info: localCount, align: 8, entry: SymbolSize}, first)
        let start = .size()
        .names(ref names)
        discard .endSection(Section{name: ".strtab", type: .Strings}, start)
        return firstImport
    }

    // Writes the sections of the debug information. `text` is the address of the code, and `data` the one of the module data.
    mtd debugInfo(program: *const Native.Program, text, data: u64)->Dwarf.DebugInfo
        where ends .sections
    {
        func fill(bytes: *Array!{u8}, fields: *const Array!{Dwarf.DebugField}, text, data: u64)
        {
            for ref it in deref fields where it.target == .Code or it.target == .Data
            {
                Math.writeLittleEndian(bytes.storage() + it.offset, (it.target == .Code ? text : data) + it.addend)
            }
        }

        var debug = Dwarf.buildDebugInfo(program)
        fill(ref debug.info, ref debug.infoFields, text, data)
        fill(ref debug.lines, ref debug.lineFields, text, data)
        for i in debug.ranges.isEmpty() ? 3_u64 : 4
        {
            const Names: [4] string = [".debug_abbrev", ".debug_info", ".debug_line", ".debug_ranges"]
            let parts = [ref debug.abbreviations, ref debug.info, ref debug.lines, ref debug.ranges]
            let bytes = parts[i]
            let start = .size()
            .copy(bytes.storage(), bytes.count)
            discard .endSection(Section{name: Names[i], type: .Program}, start)
        }

        return debug
    }

    // Writes the section table, then the header at the start of the file, where its bytes were left.
    mtd finish(type: FileType, entry: u64, segmentCount: u16)
        where ends .sections
    {
        var names:       Names
        var nameOffsets: Array!{u32}
        for ref section in .sections
        {
            nameOffsets.add(names.add(section.name))
        }

        nameOffsets.add(names.add(".shstrtab"))
        let start = .size()
        .names(ref names)
        let last = .endSection(Section{name: ".shstrtab", type: .Strings}, start)

        .align(8)
        let table = .size()
        for ref section, i in .sections
        {
            .bytes.addLittleEndian(nameOffsets[i])
            .bytes.addLittleEndian(cast(u32, section.type))
            .bytes.addLittleEndian(cast(u64, section.flags))
            .bytes.addLittleEndian(section.address)
            .bytes.addLittleEndian(section.offset)
            .bytes.addLittleEndian(section.size)
            .bytes.addLittleEndian(section.link)
            .bytes.addLittleEndian(section.info)
            .bytes.addLittleEndian(section.align)
            .bytes.addLittleEndian(section.entry)
        }

        // 64 bits, little-endian, version 1, no particular system.
        const Identity: [16] u8 = [0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        const MachineX64        = 62_u16
        let hasSegments = segmentCount != 0
        var header: Array!{u8}
        header.add(Identity)
        header.addLittleEndian(cast(u16, type))
        header.addLittleEndian(MachineX64)
        header.addLittleEndian(1_u32)
        header.addLittleEndian(entry)
        header.addLittleEndian(hasSegments ? HeaderSize : 0_u64)
        header.addLittleEndian(table)
        header.addLittleEndian(0_u32)
        header.addLittleEndian(cast(u16, HeaderSize))
        header.addLittleEndian(hasSegments ? cast(u16, SegmentSize) : 0_u16)
        header.addLittleEndian(segmentCount)
        header.addLittleEndian(cast(u16, SectionSize))
        header.addLittleEndian(cast(u16, .sections.count))
        header.addLittleEndian(cast(u16, last))
        Swag.assert(header.count == HeaderSize)
        Memory.copy(.bytes.storage(), header.storage(), HeaderSize)
    }
}

// Returns how many bytes of the module data a file holds: the zeros that end it are left out.
//
// The result is a multiple of 16, or the whole size. A byte that a relocation writes is not a zero.
func filledSize(module: *const IrModule)->u64
{
    var least = 0_u64
    for ref relocation in module.relocations
    {
        least = Math.max(least, relocation.offset + 8)
    }

    let bytes = module.data.storage()
    var end   = module.data.count
    while end >= least + ZeroBlockSize and isZeroBlock(bytes + end - ZeroBlockSize)
    {
        end -= ZeroBlockSize
    }

    while end > least and not bytes[end - 1]
    {
        end -= 1
    }

    return Math.min((end + 15) & ~15_u64, module.data.count)
}
