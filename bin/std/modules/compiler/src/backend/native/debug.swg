#global internal
#global namespace Dwarf

using Core

// Names what a field of the debug information refers to.
enum DebugTarget: u8
{
    Code              // A byte of the code, as a 64-bit address
    Abbreviations     // A byte of `.debug_abbrev`, as a 32-bit offset
    Lines             // A byte of `.debug_line`, as a 32-bit offset
}

// Asks for a place to be written in the debug information, which holds zeros there.
struct DebugField
{
    offset: u32     // Place of the field
    addend: u32     // Offset in the target
    target: DebugTarget
}

// Holds the sections that a debugger reads, in the version 4 of DWARF.
struct DebugInfo
{
    info:          Array!{u8}     // The functions
    abbreviations: Array!{u8}     // The shape of the records of `info`
    lines:         Array!{u8}     // The line of each place of the code
    infoFields:    Array!{DebugField}
    lineFields:    Array!{DebugField}
}

private enum Attribute: u8
{
    End      = 0x00
    Name     = 0x03
    Lines    = 0x10
    LowPc    = 0x11
    HighPc   = 0x12
    Language = 0x13
    Producer = 0x25
    External = 0x3F
    File     = 0x3A
    Line     = 0x3B
}

private enum Form: u8
{
    End           = 0x00
    Address       = 0x01
    Data2         = 0x05
    Data4         = 0x06
    Text          = 0x08
    Unsigned      = 0x0F
    SectionOffset = 0x17
    Present       = 0x19
}

private enum LineOp: u8
{
    Extended       = 0x00
    Copy           = 0x01
    AdvancePlace   = 0x02
    AdvanceLine    = 0x03
    SetFile        = 0x04
    SetColumn      = 0x05
    EndPrologue    = 0x0A
    First          = 0x0D     // The next ones move the place and the line together
}

// Describes a value of a record.
private struct Shape
{
    what: Attribute
    form: Form
}

private struct Place
{
    file:   u32     // From one, or zero for no source
    line:   u32
    column: u32
}

private const LineBase  = -5_s32
private const LineRange = 14_s32

private struct DebugWriter
{
    program: *const Native.Program
    result:  DebugInfo
    firsts:  Array!{u32}               // Position of the first byte of each source
    lines:   Array!{Array!{u32}}       // Offset of each line of each source
}

// Describes the functions of a program and the lines of its sources.
//
// The language has no number of its own: the C one makes a debugger accept the addresses and the
// integers that a user writes. The IR has no name for a variable, so nothing describes them.
func buildDebugInfo(program: *const Native.Program)->DebugInfo
{
    var writer = DebugWriter{program: program}
    var first  = 0_u32
    for ref source in program.sources
    {
        writer.firsts.add(first)
        writer.lines.add(indexLines(source.file))
        first += cast(u32, source.file.count()) + 1
    }

    writer.writeLines()
    writer.writeAbbreviations()
    writer.writeInfo()
    return #move writer.result
}

private impl DebugWriter
{
    mtd const placeOf(position: u32)->Place
    {
        // Returns the last value that is not above `wanted`.
        func search(values: *const Array!{u32}, wanted: u32)->u32
        {
            var low  = 0_u64
            var high = values.count
            while high - low > 1
            {
                let middle = (low + high) / 2
                if values[middle] <= wanted
                {
                    low = middle
                }
                else
                {
                    high = middle
                }
            }

            return cast(u32, low)
        }

        if position == NoValue or .firsts.isEmpty()
        {
            return {}
        }

        let source = search(ref .firsts, position)
        let offset = position - .firsts[source]
        if offset > .program.sources[source].file.count()
        {
            return {}
        }

        let line = search(ref .lines[source], offset)
        return Place{source + 1, line + 1, offset - .lines[source][line] + 1}
    }

    // Returns the rows of a function.
    mtd const rowsOf(range: Native.Range)->[..] const Native.LineRow
    {
        let rows = ref .program.code.map.lines
        func find(rows: *const Array!{Native.LineRow}, at: u32)->u64
        {
            var low  = 0_u64
            var high = rows.count
            while low < high
            {
                let middle = (low + high) / 2
                if rows[middle].at < at
                {
                    low = middle + 1
                }
                else
                {
                    high = middle
                }
            }

            return low
        }

        let first = find(rows, range.start)
        let end   = find(rows, range.start + range.size)
        return Swag.makeSlice(rows.storage() + first, end - first)
    }

    // Returns the place of the first row of a function that has one.
    mtd const startOf(range: Native.Range)->Place
    {
        for ref row in .rowsOf(range)
        {
            let place = .placeOf(row.position)
            if place.file
            {
                return place
            }
        }

        return {}
    }

    mtd writeLines()
    {
        const Version = 4_u16
        const Lengths: [12] u8 = [0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1]     // Operands of each operation

        let bytes = ref .result.lines
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(Version)
        bytes.addLittleEndian(0_u32)
        let header = bytes.count
        bytes.add([1_u8, 1, 1, cast #bit (u8, cast(s8, LineBase)), cast(u8, LineRange), cast(u8, LineOp.First)])
        bytes.add(Lengths)
        bytes.add(0_u8)
        for ref source in .program.sources
        {
            bytes.add(cast([..] const u8, source.file.path.toString()))
            bytes.add([0_u8, 0, 0, 0])
        }

        bytes.add(0_u8)
        Math.writeLittleEndian(bytes.storage() + header - 4, cast(u32, bytes.count - header))
        for range in .program.code.functions
        {
            .writeSequence(range)
        }

        Math.writeLittleEndian(bytes.storage(), cast(u32, bytes.count - 4))
    }

    // Writes the lines of a function, unless none of its code comes from the sources.
    mtd writeSequence(range: Native.Range)
    {
        if not .startOf(range).file
        {
            return
        }

        func extended(bytes: *Array!{u8}, operation, size: u8)
        {
            bytes.add([cast(u8, LineOp.Extended), size + 1, operation])
        }

        const EndSequence = 1_u8
        const SetAddress  = 2_u8

        let bytes = ref .result.lines
        extended(bytes, SetAddress, 8)
        .result.lineFields.add(DebugField{cast(u32, bytes.count), range.start, .Code})
        bytes.addLittleEndian(0_u64)

        var last = Place{file: 1, line: 1}
        var at   = range.start
        for ref row in .rowsOf(range)
        {
            // Code without a source keeps the file, and has line zero.
            var place = .placeOf(row.position)
            if not place.file
            {
                place.file = last.file
            }

            if place.file != last.file
            {
                bytes.add(cast(u8, LineOp.SetFile))
                addUnsigned(bytes, place.file)
            }

            if place.column != last.column
            {
                bytes.add(cast(u8, LineOp.SetColumn))
                addUnsigned(bytes, place.column)
            }

            if row.isBodyStart
            {
                bytes.add(cast(u8, LineOp.EndPrologue))
            }

            let line    = cast(s64, place.line) - last.line
            let isShort = line >= LineBase and line < LineBase + LineRange
            if not isShort
            {
                bytes.add(cast(u8, LineOp.AdvanceLine))
                addSigned(bytes, line)
            }

            let step  = (isShort ? line : 0) - LineBase
            let moved = row.at - at
            let short = cast(u64, step) + moved * cast(u64, LineRange) + cast(u8, LineOp.First)
            if short <= Swag.U8.Max
            {
                bytes.add(cast(u8, short))
            }
            else
            {
                bytes.add(cast(u8, LineOp.AdvancePlace))
                addUnsigned(bytes, moved)
                bytes.add(cast(u8, step) + cast(u8, LineOp.First))
            }

            last = place
            at   = row.at
        }

        bytes.add(cast(u8, LineOp.AdvancePlace))
        addUnsigned(bytes, range.start + range.size - at)
        extended(bytes, EndSequence, 0)
    }

    mtd writeAbbreviations()
    {
        const CompileUnit = 0x11_u8
        const Function    = 0x2E_u8

        func record(bytes: *Array!{u8}, code, tag: u8, hasChildren: bool, shape: [..] const Shape)
        {
            bytes.add([code, tag, hasChildren ? 1_u8 : 0_u8])
            for ref it in shape
            {
                bytes.add([cast(u8, it.what), cast(u8, it.form)])
            }

            bytes.add([0_u8, 0])
        }

        let bytes = ref .result.abbreviations
        record(bytes, 1, CompileUnit, true, [
            Shape{.Producer, .Text},
            Shape{.Language, .Data2},
            Shape{.Name, .Text},
            Shape{.Lines, .SectionOffset},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4}])
        record(bytes, 2, Function, false, [
            Shape{.Name, .Text},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4}])
        record(bytes, 3, Function, false, [
            Shape{.Name, .Text},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4},
            Shape{.File, .Unsigned},
            Shape{.Line, .Unsigned}])
        bytes.add(0_u8)
    }

    mtd writeInfo()
    {
        const Version  = 4_u16
        const Language = 0x000C_u16     // C99

        func text(bytes: *Array!{u8}, value: string)
        {
            bytes.add(cast([..] const u8, value))
            bytes.add(0_u8)
        }

        let code  = ref .program.code
        let bytes = ref .result.info
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(Version)
        .field(.Abbreviations, 0)
        bytes.add(8_u8)

        bytes.add(1_u8)
        text(bytes, "Swag compiler module")
        bytes.addLittleEndian(Language)
        text(bytes, .program.sources[0].file.path.toString())
        .field(.Lines, 0)
        .field(.Code, 0)
        bytes.addLittleEndian(cast(u32, code.text.count))
        for range, i in code.functions
        {
            let place = .startOf(range)
            bytes.add(place.file ? 3_u8 : 2_u8)
            text(bytes, .program.module.functions[i].name.toString())
            .field(.Code, range.start)
            bytes.addLittleEndian(range.size)
            if place.file
            {
                addUnsigned(bytes, place.file)
                addUnsigned(bytes, place.line)
            }
        }

        bytes.add(0_u8)
        Math.writeLittleEndian(bytes.storage(), cast(u32, bytes.count - 4))
    }

    mtd field(target: DebugTarget, addend: u32)
    {
        let bytes = ref .result.info
        .result.infoFields.add(DebugField{cast(u32, bytes.count), addend, target})
        if target == .Code
        {
            bytes.addLittleEndian(0_u64)
        }
        else
        {
            bytes.addLittleEndian(0_u32)
        }
    }
}
