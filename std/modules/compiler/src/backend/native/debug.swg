#global internal
#global namespace Dwarf

using Core

// Names what a field of the debug information refers to.
enum DebugTarget: u8
{
    Code              // A byte of the code, as a 64-bit address
    Abbreviations     // A byte of `.debug_abbrev`, as a 32-bit offset
    Lines             // A byte of `.debug_line`, as a 32-bit offset
    Ranges            // A byte of `.debug_ranges`, as a 32-bit offset
    Data              // A byte of the module data, as a 64-bit address
}

// Asks for a place to be written in the debug information. An offset is already there, for a file that needs no linker.
struct DebugField
{
    offset: u32     // Place of the field
    addend: u32     // Offset in the target
    target: DebugTarget
}

// Holds the sections that a debugger reads, in the version 4 of DWARF.
struct DebugInfo
{
    info:          Array!{u8}     // The functions, the types and the variables
    abbreviations: Array!{u8}     // The shape of the records of `info`
    lines:         Array!{u8}     // The line of each place of the code
    ranges:        Array!{u8}     // The parts of the code that name the same variables, when they do not follow each other
    infoFields:    Array!{DebugField}
    lineFields:    Array!{DebugField}
}

enum Attribute: u8
{
    End        = 0x00
    Location   = 0x02
    Name       = 0x03
    Size       = 0x0B
    Lines      = 0x10
    LowPc      = 0x11
    HighPc     = 0x12
    Language   = 0x13
    Value      = 0x1C
    Producer   = 0x25
    Prototyped = 0x27
    Count      = 0x37
    Place      = 0x38
    File       = 0x3A
    Line       = 0x3B
    Encoding   = 0x3E
    External   = 0x3F
    FrameBase  = 0x40
    Type       = 0x49
    Ranges     = 0x55
}

enum Form: u8
{
    End           = 0x00
    Address       = 0x01
    Data2         = 0x05
    Data4         = 0x06
    Text          = 0x08
    Data1         = 0x0B
    Signed        = 0x0D
    Unsigned      = 0x0F
    Reference     = 0x13
    SectionOffset = 0x17
    Expression    = 0x18
    Present       = 0x19
}

private enum LineOp: u8
{
    Extended     = 0x00
    Copy         = 0x01
    AdvancePlace = 0x02
    AdvanceLine  = 0x03
    SetFile      = 0x04
    SetColumn    = 0x05
    EndPrologue  = 0x0A
    First        = 0x0D     // The next ones move the place and the line together
}

// Describes a value of a record.
struct Shape
{
    what: Attribute
    form: Form
}

private const LineBase  = -5_s32
private const LineRange = 14_s32

// Refers to a type in the records.
struct TypeUse
{
    offset: u32     // Place of the reference
    addend: u32     // Type
}

struct DebugWriter
{
    program:  *const Native.Program
    places:   Native.SourcePlaces
    frames:   Native.ShownFrames
    result:   DebugInfo
    typeAt:   Array!{u32}     // Place of the record of each type
    typeUses: Array!{TypeUse}
}

// Adds the shape of the records of number `code`.
func addShape(bytes: *Array!{u8}, code, tag: u8, hasChildren: bool, shape: [..] const Shape)
{
    bytes.add([code, tag, hasChildren ? 1_u8 : 0_u8])
    for ref it in shape
    {
        bytes.add([cast(u8, it.what), cast(u8, it.form)])
    }

    bytes.add([0_u8, 0])
}

// Describes the functions of a program, the lines of its sources and what [[Compiler.IrModule.shown]] holds.
//
// The language has no number of its own: the C one makes a debugger accept the addresses and the
// integers that a user writes.
func buildDebugInfo(program: *const Native.Program)->DebugInfo
{
    var writer = DebugWriter{program: program, places: Native.SourcePlaces.of(program), frames: Native.ShownFrames.of(program)}
    writer.writeLines()
    writer.writeAbbreviations()
    writer.writeInfo()
    return #move writer.result
}

impl DebugWriter
{
    mtd const hasVariables()->bool => not .program.module.shown.types.isEmpty()

    mtd writeLines()
        where ends .result.lineFields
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
        where ends .result.lineFields
    {
        if not .places.startOf(range).file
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

        var last = Native.Place{file: 1, line: 1}
        var at   = range.start
        for ref row in .places.rowsOf(range)
        {
            // Code without a source keeps the file, and has line zero.
            var place = .places.placeOf(row.position)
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

        let bytes = ref .result.abbreviations
        addShape(bytes, 1, CompileUnit, true, [
            Shape{.Producer, .Text},
            Shape{.Language, .Data2},
            Shape{.Name, .Text},
            Shape{.Lines, .SectionOffset},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4}])
        addShape(bytes, 2, Function, false, [
            Shape{.Name, .Text},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4}])
        addShape(bytes, 3, Function, false, [
            Shape{.Name, .Text},
            Shape{.LowPc, .Address},
            Shape{.HighPc, .Data4},
            Shape{.File, .Unsigned},
            Shape{.Line, .Unsigned}])
        if .hasVariables()
        {
            addVariableShapes(bytes)
        }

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
        if .hasVariables()
        {
            .writeTypes()
        }

        for range, i in code.functions
        {
            let place = .places.startOf(range)
            if place.file and not .program.module.functions[i].shown.isEmpty()
            {
                .beginFunction(i, range, place)
                .writeVariables(i)
                continue
            }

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
        .settleTypes()
        Math.writeLittleEndian(bytes.storage(), cast(u32, bytes.count - 4))
    }

    mtd field(target: DebugTarget, addend: u32)
        where ends .result.infoFields
    {
        let bytes = ref .result.info
        .result.infoFields.add(DebugField{cast(u32, bytes.count), addend, target})
        if target == .Code or target == .Data
        {
            bytes.addLittleEndian(0_u64)
        }
        else
        {
            bytes.addLittleEndian(addend)
        }
    }
}
