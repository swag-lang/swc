#global internal
#global namespace Dwarf

using Core

// Asks for a place of the code to be written in a table.
struct CodeField
{
    offset: u32     // Place of the field in the table
    target: u32     // Offset in the code
}

// Tells how to leave each function, as the System V ABI wants it in `.eh_frame`.
struct FrameTable
{
    bytes:     Array!{u8}
    fields:    Array!{CodeField}     // Start of each function, as a 32-bit distance from the field
    functions: Array!{u32}           // Place of the record of each of them
    rowCount:  u64                   // Number of rows of the code that are written
}

// Numbers that DWARF gives to the integer registers, in the order of the machine.
private const Registers: [16] u8 = [0, 2, 1, 3, 7, 6, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15]
private const StackPointer       = 7_u8
private const ReturnAddress      = 16_u8

// The unit of the offsets in the frame.
private const WordSize = 8_s32

private enum FrameOp: u8
{
    Nop          = 0x00
    Advance1     = 0x02     // The place moves by a number of bytes on 8, 16 or 32 bits
    Advance2     = 0x03
    Advance4     = 0x04
    Undefined    = 0x07     // A register is lost
    DefineFrame  = 0x0C     // The top of the frame counts from another register
    DefineOffset = 0x0E     // The top of the frame is at another distance
    Advance      = 0x40     // With the number of bytes in the low bits
    Saved        = 0x80     // With the register in the low bits: it is in the frame
}

// Writes an unsigned number with seven bits per byte, the low ones first.
func addUnsigned(bytes: *Array!{u8}, value: u64)
{
    var rest = value
    while rest >= 0x80
    {
        bytes.add(cast(u8, rest & 0x7F) | 0x80)
        rest >>= 7
    }

    bytes.add(cast(u8, rest))
}

// Writes a signed number with seven bits per byte, the low ones first.
func addSigned(bytes: *Array!{u8}, value: s64)
{
    var rest = value
    while rest < -64 or rest > 63
    {
        bytes.add(cast(u8, cast #bit (u64, rest) & 0x7F) | 0x80)
        rest >>= 7
    }

    bytes.add(cast(u8, cast #bit (u64, rest) & 0x7F))
}

// Describes the frame of every function of `code`, the entry of the process included.
func buildFrames(code: *const Native.Code)->FrameTable
{
    var table: #returntype
    let bytes = ref table.bytes

    // What the functions share: distances of 32 bits, and the frame that a call makes.
    const PositionRelative = 0x1B_u8
    let start = beginRecord(bytes, 0)
    bytes.add(1_u8)
    bytes.add(cast([..] const u8, "zR"))
    bytes.add(0_u8)
    addUnsigned(bytes, 1)
    addSigned(bytes, -WordSize)
    bytes.add(ReturnAddress)
    addUnsigned(bytes, 1)
    bytes.add(PositionRelative)
    addFrame(bytes, StackPointer, WordSize)
    addSaved(bytes, ReturnAddress, WordSize)
    endRecord(bytes, start)

    if code.trap.size
    {
        table.addFunction(code, code.trap)
    }

    if code.routines.size
    {
        table.addFunction(code, code.routines)
    }

    for range in code.functions
    {
        table.addFunction(code, range)
    }

    if code.start.size
    {
        table.addEntry(code.start)
    }

    for ref it in code.systemCalls
    {
        table.addFunction(code, it.range)
    }

    return table
}

// Returns the size of what [[buildFrameIndex]] returns.
func indexSize(table: *const FrameTable, linked: maybe *const Native.Linked)->u64 => 12 + (table.functions.count + (linked ? linked.frames.count : 0)) * 8

// Writes the table that finds the record of a function by its address, from its own address.
//
// The functions of `linked` start at `linkedText`, after those of the program, and their records at `linkedFrames`.
func buildFrameIndex(table: *const FrameTable, address, frames, text: u64, linked: maybe *const Native.Linked, linkedFrames, linkedText: u64)->Array!{u8}
{
    const PositionRelative = 0x1B_u8
    const Count            = 0x03_u8     // An unsigned number of 32 bits
    const IndexRelative    = 0x3B_u8

    func distance(from, target: u64)->s32 => cast(s32, cast(s64, target) - cast(s64, from))

    var bytes: #returntype
    bytes.add([1_u8, PositionRelative, Count, IndexRelative])
    bytes.addLittleEndian(distance(address + 4, frames))
    bytes.addLittleEndian(cast(u32, table.functions.count + (linked ? linked.frames.count : 0)))
    for ref field, i in table.fields
    {
        bytes.addLittleEndian(distance(address, text + field.target))
        bytes.addLittleEndian(distance(address, frames + table.functions[i]))
    }

    if linked
    {
        for ref it in linked.frames
        {
            bytes.addLittleEndian(distance(address, linkedText + it.function))
            bytes.addLittleEndian(distance(address, linkedFrames + it.record))
        }
    }

    return bytes
}

private func addFrame(bytes: *Array!{u8}, register: u8, offset: s32)
{
    bytes.add(cast(u8, FrameOp.DefineFrame))
    addUnsigned(bytes, register)
    addUnsigned(bytes, cast(u64, offset))
}

private func addSaved(bytes: *Array!{u8}, register: u8, offset: s32)
{
    bytes.add(cast(u8, FrameOp.Saved) | register)
    addUnsigned(bytes, cast(u64, offset / WordSize))
}

// Leaves room for the size of a record and writes what it refers to.
private func beginRecord(bytes: *Array!{u8}, reference: u32)->u64
{
    let start = bytes.count
    bytes.addLittleEndian(0_u32)
    bytes.addLittleEndian(reference)
    return start
}

private func endRecord(bytes: *Array!{u8}, start: u64)
{
    while (bytes.count - start) & 7
    {
        bytes.add(cast(u8, FrameOp.Nop))
    }

    Math.writeLittleEndian(bytes.storage() + start, cast(u32, bytes.count - start - 4))
}

private impl FrameTable
{
    mtd beginFunction(range: Native.Range)->u64
    {
        // The shared record is the first one: the reference is the distance to it.
        let start = beginRecord(ref .bytes, cast(u32, .bytes.count + 4))
        .functions.add(cast(u32, start))
        .fields.add(CodeField{cast(u32, .bytes.count), range.start})
        .bytes.addLittleEndian(0_u32)
        .bytes.addLittleEndian(range.size)
        .bytes.add(0_u8)
        return start
    }

    // Writes the record of the entry of the process, which nothing called.
    mtd addEntry(range: Native.Range)
    {
        let start = .beginFunction(range)
        .bytes.add(cast(u8, FrameOp.Undefined))
        addUnsigned(ref .bytes, ReturnAddress)
        endRecord(ref .bytes, start)
    }

    // Writes the record of a function, whose rows are among those that no other one took.
    mtd addFunction(code: *const Native.Code, range: Native.Range)
    {
        let rows   = ref code.map.frames
        let bytes  = ref .bytes
        let start  = .beginFunction(range)
        var place  = range.start
        var offset = WordSize
        var base   = X64.Rsp
        while .rowCount < rows.count and rows[.rowCount].at < range.start + range.size
        {
            let it = rows[.rowCount]
            .rowCount += 1

            let isSame = it.offset == offset and it.base == base
            if it.at < range.start or (isSame and it.saved == X64.NoReg)
            {
                continue
            }

            if it.at != place
            {
                addAdvance(bytes, it.at - place)
                place = it.at
            }

            if it.base != base
            {
                addFrame(bytes, Registers[it.base], it.offset)
            }
            else if it.offset != offset
            {
                bytes.add(cast(u8, FrameOp.DefineOffset))
                addUnsigned(bytes, cast(u64, it.offset))
            }

            if it.saved != X64.NoReg
            {
                addSaved(bytes, Registers[it.saved], it.offset)
            }

            offset = it.offset
            base   = it.base
        }

        endRecord(bytes, start)
    }
}

private func addAdvance(bytes: *Array!{u8}, size: u32)
{
    if size < 64
    {
        bytes.add(cast(u8, FrameOp.Advance) | cast(u8, size))
    }
    else if size <= Swag.U8.Max
    {
        bytes.add(cast(u8, FrameOp.Advance1))
        bytes.add(cast(u8, size))
    }
    else if size <= Swag.U16.Max
    {
        bytes.add(cast(u8, FrameOp.Advance2))
        bytes.addLittleEndian(cast(u16, size))
    }
    else
    {
        bytes.add(cast(u8, FrameOp.Advance4))
        bytes.addLittleEndian(size)
    }
}
