#global #[Swag.StrictSafety]
#global internal

using Core

// Holds a row of the line table: the first byte of the code that comes from a line.
struct DwarfLine
{
    address: u64
    file:    u32
    line:    u32
    column:  u32
    isEnd:   bool     // Nothing follows this address
}

// Reads the tables of a debugger by the numbers of their specification.
struct DwarfReader
{
    #[Swag.View]
    elf: *const ElfReader
    at:  u64
}

impl DwarfReader
{
    mtd next!{T}()->T
    {
        let value = .elf.read!{T}(.at)
        .at += #sizeof(T)
        return value
    }

    mtd unsigned()->u64
    {
        var value: u64
        var shift: u32
        for
        {
            let byte = .next!{u8}()
            value |= cast(u64, byte & 0x7F) << shift
            shift += 7
            if byte < 0x80
            {
                return value
            }
        }
    }

    mtd signed()->s64
    {
        let start = .at
        let value = .unsigned()
        let bits  = cast(u32, (.at - start) * 7)
        let sign  = 1_u64 << (bits - 1)
        return cast #bit (s64, (value ^ sign) - #wrap sign)
    }

    // Runs the line program, and checks the names of its files.
    mtd lines(files: [..] const string)->Array!{DwarfLine}
    {
        let section = .elf.section(".debug_line")
        .at = section.offset
        Swag.require(.next!{u32}() + 4_u64 == section.size)
        Swag.require(.next!{u16}() == 4)
        let header = .next!{u32}() + .at
        Swag.require(.next!{u8}() == 1 and .next!{u8}() == 1 and .next!{u8}() == 1)
        let base  = .next!{s8}()
        let range = .next!{u8}()
        let first = .next!{u8}()
        for _ in first - 1
        {
            discard .next!{u8}()
        }

        Swag.require(.next!{u8}() == 0)
        for file in files
        {
            Swag.require(.elf.text(.at) == file)
            .at += file.count + 4
        }

        Swag.require(.next!{u8}() == 0 and .at == header)

        var result: Array!{DwarfLine}
        var row = DwarfLine{file: 1, line: 1}
        while .at < section.offset + section.size
        {
            let op = .next!{u8}()
            if op >= first
            {
                row.address += (op - first) / range
                row.line    = cast(u32, cast(s64, row.line) + base + (op - first) % range)
                result.add(row)
                continue
            }

            switch op
            {
            case 0: let size = .next!{u8}()
                if .next!{u8}() == 1
                {
                    Swag.require(size == 1)
                    row.isEnd = true
                    result.add(row)
                    row = DwarfLine{file: 1, line: 1}
                }
                else
                {
                    Swag.require(size == 9)
                    row.address = .next!{u64}()
                }

            case 1:  result.add(row)
            case 2:  row.address += .unsigned()
            case 3:  row.line = cast(u32, cast(s64, row.line) + .signed())
            case 4:  row.file = cast(u32, .unsigned())
            case 5:  row.column = cast(u32, .unsigned())
            case 10: break
            default: Swag.require(false)
            }
        }

        return result
    }
}
