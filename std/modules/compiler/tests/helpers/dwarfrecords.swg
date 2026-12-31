#global #[Swag.StrictSafety]
#global internal

using Core

// Holds one value of a record.
struct DwarfValue
{
    what:  u8     // Number of the attribute
    form:  u8
    bits:  u64     // The number, or the place of the bytes in the file
    count: u64     // Number of these bytes
}

// Holds a record of `.debug_info`.
struct DwarfRecord
{
    at:     u64     // Offset in the section
    tag:    u64
    depth:  u32
    parent: u32     // Record that holds it, or itself for the first one
    values: Array!{DwarfValue}
}

// Reads the records that describe a program, in the order of the file.
struct DwarfRecords
{
    #[Swag.View]
    elf:   *const ElfReader
    items: Array!{DwarfRecord}
}

impl DwarfRecords
{
    const Name     = 0x03_u8
    const Location = 0x02_u8
    const Size     = 0x0B_u8
    const LowPc    = 0x11_u8
    const HighPc   = 0x12_u8
    const Value    = 0x1C_u8
    const Count    = 0x37_u8
    const Place    = 0x38_u8
    const Encoding = 0x3E_u8
    const Type     = 0x49_u8
    const Ranges   = 0x55_u8

    func open(elf: *const ElfReader)->DwarfRecords
    {
        var result  = DwarfRecords{elf: elf}
        let section = elf.section(".debug_info")
        var reader  = DwarfReader{elf: elf, at: section.offset}
        Swag.require(reader.next!{u32}() + 4_u64 == section.size and reader.next!{u16}() == 4)
        Swag.require(reader.next!{u32}() == 0 and reader.next!{u8}() == 8)
        var open: Array!{u32}
        while reader.at < section.offset + section.size
        {
            let at   = reader.at - section.offset
            let code = reader.unsigned()
            if code == 0
            {
                discard open.popBack()
                continue
            }

            var shape       = DwarfReader{elf: elf, at: shapeOf(elf, code)}
            let index       = cast(u32, result.items.count)
            var item        = DwarfRecord{at: at, tag: shape.unsigned(), depth: cast(u32, open.count), parent: open.isEmpty() ? index : open.back()}
            let hasChildren = shape.next!{u8}() == 1
            for
            {
                let what = cast(u8, shape.unsigned())
                let form = cast(u8, shape.unsigned())
                if what == 0
                {
                    break
                }

                item.values.add(readValue(ref reader, what, form))
            }

            result.items.add(#move item)
            if hasChildren
            {
                open.add(index)
            }
        }

        Swag.require(open.isEmpty())
        return result
    }

    private func shapeOf(elf: *const ElfReader, code: u64)->u64
    {
        var reader = DwarfReader{elf: elf, at: elf.section(".debug_abbrev").offset}
        for
        {
            let found = reader.unsigned()
            Swag.require(found != 0)
            if found == code
            {
                return reader.at
            }

            discard reader.unsigned()
            discard reader.next!{u8}()
            while reader.unsigned() | reader.unsigned() {}
        }
    }

    private func readValue(reader: *DwarfReader, what, form: u8)->DwarfValue
    {
        var result = DwarfValue{what: what, form: form}
        switch form
        {
        case 0x01:
            result.bits = reader.next!{u64}()

        case 0x05:
            result.bits = reader.next!{u16}()

        case 0x06, 0x13, 0x17:
            result.bits = reader.next!{u32}()

        case 0x08:
            result.bits  = reader.at
            result.count = reader.elf.text(reader.at).count
            reader.at    += result.count + 1

        case 0x0B:
            result.bits = reader.next!{u8}()

        case 0x0D:
            result.bits = cast #bit (u64, reader.signed())

        case 0x0F:
            result.bits = reader.unsigned()

        case 0x18:
            result.count = reader.unsigned()
            result.bits  = reader.at
            reader.at    += result.count

        case 0x19:
            result.bits = 1

        default:
            Swag.require(false)
        }

        return result
    }

    // Returns a value of a record, or null.
    mtd const get(index: u32, what: u8)->maybe *const DwarfValue
    {
        for ref it in .items[index].values where it.what == what
        {
            return it
        }

        return null
    }

    mtd const number(index: u32, what: u8)->u64
    {
        let found = .get(index, what)
        Swag.require(found != null)
        return found.bits
    }

    mtd const nameOf(index: u32)->String
    {
        let found = .get(index, Name)
        return found ? .elf.text(found.bits) : String{}
    }

    // Returns the first record of this tag and of this name that another one holds, at any depth.
    mtd const find(tag: u64, name: string, within = 0_u32)->u32
    {
        for ref it, i in .items where i > within and it.tag == tag and .nameOf(cast(u32, i)) == name
        {
            var parent = cast(u32, i)
            while parent != within and .items[parent].parent != parent
            {
                parent = .items[parent].parent
            }

            if parent == within
            {
                return cast(u32, i)
            }
        }

        Swag.require(false)
        return 0
    }

    // Returns the record of the type of another one.
    mtd const typeOf(index: u32)->u32
    {
        let at = .number(index, Type)
        for ref it, i in .items where it.at == at
        {
            return cast(u32, i)
        }

        Swag.require(false)
        return 0
    }
}
