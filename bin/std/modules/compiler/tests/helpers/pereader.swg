#global internal

using Core

// Describes a section of an image or of an object under test.
struct PeSection
{
    name:       String
    address:    u64
    size:       u64
    offset:     u64
    fileSize:   u64
    flags:      u32
    fields:     u64     // Place of its relocations, for an object
    fieldCount: u32
}

struct PeSymbol
{
    name:    String
    value:   u32
    section: u16
    storage: u8
}

// Reads the bytes of a Windows file by the numbers of its specification, without the names that the writer uses.
struct PeReader
{
    bytes:    [..] const u8
    header:   u64     // Place of the machine
    sections: Array!{PeSection}
}

impl PeReader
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

    // Reads the sections of an image, and checks what the system wants of every one.
    func openImage(bytes: [..] const u8)->PeReader
    {
        var it = PeReader{bytes: bytes}
        Swag.require(it.read!{u16}(0) == 0x5A4D)
        let start = cast(u64, it.read!{u32}(60))
        Swag.require(it.read!{u32}(start) == 0x4550)
        it.header = start + 4
        Swag.require(it.read!{u16}(it.optional()) == 0x20B)
        it.readSections()

        // Each section starts where the previous one ends, on a page of its own.
        var end = 4096_u64
        for ref section in it.sections
        {
            Swag.require(section.address == end and section.size > 0)
            Swag.require(section.offset % 512 == 0 and section.fileSize % 512 == 0)
            Swag.require(section.offset + section.fileSize <= bytes.count)
            Swag.require(section.flags & 0xA000_0000 != 0xA000_0000)     // Never written and executed
            end = (section.address + section.size + 4095) & ~4095_u64
        }

        Swag.require(it.read!{u32}(it.optional() + 56) == end)
        return it
    }

    func openObject(bytes: [..] const u8)->PeReader
    {
        var it = PeReader{bytes: bytes}
        it.readSections()
        return it
    }

    mtd const optional()->u64 => .header + 20

    private mtd readSections()
    {
        Swag.require(.read!{u16}(.header) == 0x8664)
        let table = .optional() + .read!{u16}(.header + 16)
        for i in .read!{u16}(.header + 2)
        {
            let place = table + i * 40_u64
            var section: PeSection
            for k in 8_u64 where .bytes[place + k] != 0
            {
                section.name.append(.bytes[place + k])
            }

            section.size       = .read!{u32}(place + 8)
            section.address    = .read!{u32}(place + 12)
            section.fileSize   = .read!{u32}(place + 16)
            section.offset     = .read!{u32}(place + 20)
            section.fields     = .read!{u32}(place + 24)
            section.fieldCount = .read!{u16}(place + 32)
            section.flags      = .read!{u32}(place + 36)
            .sections.add(section)
        }
    }

    mtd const find(name: string)->maybe *const PeSection
    {
        for ref section in .sections where section.name == name
        {
            return section
        }

        return null
    }

    mtd const section(name: string)->*const PeSection => unwrap .find(name)

    // Returns the place in the file of an address counted from the base.
    mtd const offsetOf(address: u64)->u64
    {
        for ref section in .sections where address >= section.address and address < section.address + section.fileSize
        {
            return section.offset + address - section.address
        }

        Swag.panic("the address is in no section", #curlocation)
    }

    // Returns the address and the size of a table that the header refers to.
    mtd const directory(index: u64)->struct { address, size: u64 }
    {
        let place = .optional() + 112 + index * 8
        return {.read!{u32}(place), .read!{u32}(place + 4)}
    }

    // Lists the imports as `library:symbol`, and checks that each slot starts with the place of the name.
    mtd const imports()->String
    {
        var result: #returntype
        var place = .offsetOf(.directory(1).address)
        while .read!{u32}(place) != 0
        {
            var lookup = .offsetOf(.read!{u32}(place))
            var slot   = .offsetOf(.read!{u32}(place + 16))
            while .read!{u64}(lookup) != 0
            {
                Swag.require(.read!{u64}(lookup) == .read!{u64}(slot))
                result.appendFormat("%:% ", .text(.offsetOf(.read!{u32}(place + 12))), .text(.offsetOf(.read!{u64}(lookup)) + 2))
                lookup += 8
                slot   += 8
            }

            place += 20
        }

        return result
    }

    // Returns the address of an exported function, or zero.
    mtd const lookUp(name: string)->u64
    {
        let table = .offsetOf(.directory(0).address)
        var last:  String
        var found: u64
        for i in cast(u64, .read!{u32}(table + 24))
        {
            let text = .text(.offsetOf(.read!{u32}(.offsetOf(.read!{u32}(table + 32)) + i * 4)))
            Swag.require(last < text)     // The loader looks for a name by halves
            last = text
            if text == name
            {
                let rank = .read!{u16}(.offsetOf(.read!{u32}(table + 36)) + i * 2)
                found = .read!{u32}(.offsetOf(.read!{u32}(table + 28)) + rank * 4_u64)
            }
        }

        return found
    }

    // Lists the instructions that describe the frame of the function at `address`, the last one first.
    mtd const frameOf(address: u64)->String
    {
        let table = .directory(3)
        for i in table.size / 12
        {
            let place = .offsetOf(table.address + i * 12)
            if .read!{u32}(place) == address
            {
                return .frameAt(.offsetOf(.read!{u32}(place + 8)))
            }
        }

        return "none"
    }

    mtd const frameAt(place: u64)->String
    {
        Swag.require(.read!{u8}(place) == 1)
        let count = cast(u64, .read!{u8}(place + 2))
        var result: #returntype
        var last  = 256_u32
        var i     = 0_u64
        while i < count
        {
            let code    = .read!{u16}(place + 4 + i * 2)
            let info    = cast(u32, code >> 12)
            let operand = i + 1 < count ? cast(u32, .read!{u16}(place + 6 + i * 2)) : 0
            Swag.require(cast(u32, code & 0xFF) < last)
            last = code & 0xFF
            i    += 1
            switch (code >> 8) & 15
            {
            case 0:
                result.appendFormat("push % ", info)

            case 1 where info == 0:
                result.appendFormat("alloc % ", operand * 8)
                i += 1

            case 1:
                result.appendFormat("alloc % ", operand | cast(u32, .read!{u16}(place + 6 + i * 2)) << 16)
                i += 2

            case 2:
                result.appendFormat("alloc % ", info * 8 + 8)

            case 3:
                result.appendFormat("frame % ", .read!{u8}(place + 3) & 15)

            case 8:
                result.appendFormat("xmm% % ", info, operand * 16)
                i += 1

            default:
                Swag.panic("unknown instruction of a prologue", #curlocation)
            }
        }

        return result
    }

    // Lists the addresses that the loader changes when it moves the file.
    mtd const moved()->Array!{u64}
    {
        var result: #returntype
        let table = .directory(5)
        if table.size == 0
        {
            return result
        }

        var place = .offsetOf(table.address)
        let end   = place + table.size
        while place < end
        {
            let page = .read!{u32}(place)
            let size = .read!{u32}(place + 4)
            Swag.require(size >= 8 and size % 4 == 0 and page % 4096 == 0)
            for i in (size - 8) / 2
            {
                let entry = .read!{u16}(place + 8 + i * 2)
                if entry >> 12 == 10
                {
                    result.add(cast(u64, page) + (entry & 0xFFF))
                }
                else
                {
                    Swag.require(entry == 0)
                }
            }

            place += size
        }

        return result
    }

    // Reads the symbols of an object.
    mtd const symbols()->Array!{PeSymbol}
    {
        var result: #returntype
        let table = cast(u64, .read!{u32}(.header + 8))
        let count = cast(u64, .read!{u32}(.header + 12))
        for i in count
        {
            let place = table + i * 18
            var symbol: PeSymbol
            if .read!{u32}(place) == 0
            {
                symbol.name = .text(table + count * 18 + .read!{u32}(place + 4))
            }
            else
            {
                for k in 8_u64 where .bytes[place + k] != 0
                {
                    symbol.name.append(.bytes[place + k])
                }
            }

            symbol.value   = .read!{u32}(place + 8)
            symbol.section = .read!{u16}(place + 12)
            symbol.storage = .read!{u8}(place + 16)
            result.add(symbol)
        }

        return result
    }
}
