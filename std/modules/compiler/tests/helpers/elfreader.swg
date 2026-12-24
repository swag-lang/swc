#global internal

using Core

// Describes a section of a file under test.
struct ElfSection
{
    name:    String
    type:    u32
    flags:   u64
    address: u64
    offset:  u64
    size:    u64
    link:    u32
    info:    u32
    align:   u64
}

struct ElfSegment
{
    type:     u32
    flags:    u32
    offset:   u64
    address:  u64
    fileSize: u64
    size:     u64
    align:    u64
}

struct ElfSymbol
{
    name:    String
    info:    u8
    section: u16
    value:   u64
    size:    u64
}

struct ElfRela
{
    offset: u64
    type:   u32
    symbol: u32
    addend: s64
}

// Reads the bytes of an ELF file by the numbers of its specification, without the names that the
// writer uses.
struct ElfReader
{
    bytes:    [..] const u8
    sections: Array!{ElfSection}
    segments: Array!{ElfSegment}
}

impl ElfReader
{
    mtd const read!{T}(offset: u64)->T
    {
        Swag.require(offset + #sizeof(T) <= .bytes.count)
        var value: T
        Memory.copy(ref value, ref .bytes[offset], #sizeof(T))
        return value
    }

    mtd const text(offset: u64)->String
    {
        var end = offset
        while .read!{u8}(end)
        {
            end += 1
        }

        return String.from(cast(string, .bytes[offset until end]))
    }

    // Reads the tables of a file for x86-64 and checks what holds for every file.
    func open(bytes: [..] const u8, type: u16)->ElfReader
    {
        var it = ElfReader{bytes: bytes}
        Swag.require(it.read!{u32}(0) == 0x464C_457F)
        Swag.require(it.read!{u8}(4) == 2 and it.read!{u8}(5) == 1)
        Swag.require(it.read!{u16}(16) == type)
        Swag.require(it.read!{u16}(18) == 62)

        let table = it.read!{u64}(40)
        let count = it.read!{u16}(60)
        let names = it.read!{u64}(table + it.read!{u16}(62) * 64_u64 + 24)
        Swag.require(table + count * 64_u64 == bytes.count)
        for i in cast(u64, count)
        {
            let at = table + i * 64
            var section: ElfSection
            section.name    = it.text(names + it.read!{u32}(at))
            section.type    = it.read!{u32}(at + 4)
            section.flags   = it.read!{u64}(at + 8)
            section.address = it.read!{u64}(at + 16)
            section.offset  = it.read!{u64}(at + 24)
            section.size    = it.read!{u64}(at + 32)
            section.link    = it.read!{u32}(at + 40)
            section.info    = it.read!{u32}(at + 44)
            section.align   = it.read!{u64}(at + 48)
            Swag.require(section.type == 8 or section.offset + section.size <= bytes.count)
            Swag.require(section.link < count)
            Swag.require(not section.align or section.offset % section.align == 0)
            it.sections.add(#move section)
        }

        let segments = it.read!{u64}(32)
        for i in cast(u64, it.read!{u16}(56))
        {
            let at = segments + i * 56
            it.segments.add(ElfSegment{
                it.read!{u32}(at), it.read!{u32}(at + 4), it.read!{u64}(at + 8), it.read!{u64}(at + 16),
                it.read!{u64}(at + 32), it.read!{u64}(at + 40), it.read!{u64}(at + 48)})
        }

        return it
    }

    // Returns the index of a section, or zero.
    mtd const find(name: string)->u32
    {
        for ref section, i in .sections where section.name == name
        {
            return cast(u32, i)
        }

        return 0
    }

    mtd const section(name: string)->*const ElfSection
    {
        let index = .find(name)
        Swag.require(index != 0, name)
        return ref .sections[index]
    }

    mtd const symbols(name: string)->Array!{ElfSymbol}
    {
        let section = .section(name)
        let names   = .sections[section.link].offset
        var result: Array!{ElfSymbol}
        for i in section.size / 24
        {
            let at = section.offset + i * 24
            var symbol: ElfSymbol
            symbol.name    = .text(names + .read!{u32}(at))
            symbol.info    = .read!{u8}(at + 4)
            symbol.section = .read!{u16}(at + 6)
            symbol.value   = .read!{u64}(at + 8)
            symbol.size    = .read!{u64}(at + 16)
            Swag.require((symbol.info >> 4 == 0) == (i < section.info))
            result.add(#move symbol)
        }

        return result
    }

    mtd const relocations(name: string)->Array!{ElfRela}
    {
        let section = .section(name)
        var result: Array!{ElfRela}
        for i in section.size / 24
        {
            let at = section.offset + i * 24
            result.add(ElfRela{.read!{u64}(at), .read!{u32}(at + 8), .read!{u32}(at + 12), .read!{s64}(at + 16)})
        }

        return result
    }

    // Returns the value of an entry of the table for the loader, or `Swag.U64.Max` without one.
    mtd const dynamic(tag: u64)->u64
    {
        let table = .section(".dynamic")
        for i in table.size / 16
        {
            if .read!{u64}(table.offset + i * 16) == tag
            {
                return .read!{u64}(table.offset + i * 16 + 8)
            }
        }

        return Swag.U64.Max
    }

    // Finds a symbol as the loader does, and returns its index or zero.
    mtd const lookUp(name: string)->u32
    {
        var hash = 0_u64
        for byte in cast([..] const u8, name)
        {
            hash = (hash << 4) + byte
            hash = (hash ^ ((hash & 0xF000_0000) >> 24)) & 0x0FFF_FFFF
        }

        let table   = .section(".hash")
        let symbols = .symbols(".dynsym")
        let buckets = .read!{u32}(table.offset)
        Swag.require(.read!{u32}(table.offset + 4) == symbols.count)
        Swag.require(table.size == (2_u64 + buckets + symbols.count) * 4)
        var index = .read!{u32}(table.offset + 8 + hash % buckets * 4)
        while index and symbols[index].name != name
        {
            index = .read!{u32}(table.offset + 8 + (cast(u64, buckets) + index) * 4)
        }

        return index
    }

    // Returns the place in the file of the byte at `address`, and checks the protection of its segment.
    mtd const offsetOf(address: u64, flags: u32)->u64
    {
        for ref it in .segments where it.type == 1 and address >= it.address and address < it.address + it.fileSize
        {
            Swag.require(it.flags == flags)
            return it.offset + address - it.address
        }

        Swag.panic("no segment holds this address", #curlocation)
    }

    // Checks that the pages of the segments are in order, apart, and never both written and executed.
    mtd const requireSegments()
    {
        var end = 0_u64
        for ref it in .segments where it.type == 1
        {
            Swag.require((it.flags & 3) != 3)
            Swag.require(it.align == 4096 and it.address % 4096 == it.offset % 4096)
            Swag.require(it.fileSize <= it.size and it.offset + it.fileSize <= .bytes.count)
            Swag.require((it.address & ~4095_u64) >= end)
            end = (it.address + it.size + 4095) & ~4095_u64
        }
    }
}

func findSymbol(symbols: *const Array!{ElfSymbol}, name: string)->u32
{
    for ref symbol, i in deref symbols where symbol.name == name
    {
        return cast(u32, i)
    }

    Swag.require(false, name)
    return 0
}
