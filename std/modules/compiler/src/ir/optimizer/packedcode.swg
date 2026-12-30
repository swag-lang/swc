#global internal

using Core

// The code of a function in few bytes, which only this compiler reads.
//
// An instruction starts with what it has, its operation and its type. Its numbers follow, by groups of 7 bits, where the
// highest bit of a byte tells that another one follows. A value is written by its distance from the last one that an
// instruction wrote.
struct PackedCode
{
    place:     u64     // First byte, after those of the functions before
    size:      u32     // Number of bytes
    code:      u32     // Items of each list
    blocks:    u32
    slots:     u32
    arguments: u32
    values:    u32
    sum:       u64     // Number made from the bytes
}

#[Swag.EnumFlags]
private enum PackedPart: u8
{
    Nothing = 0
    A     // Its first operand is not [[NoValue]]
    B
    Result
    Detail     // The number is not zero
    Imm
    Position     // It is not the one of the instruction before
}

private struct ByteWriter
{
    at: [*] u8
}

private struct ByteReader
{
    at: [*] const u8
}

#[Swag.Inline]
private impl ByteWriter
{
    mtd add(value: u8)
    {
        .at[0] = value
        .at    += 1
    }

    mtd number(value: u64)
    {
        var left = value
        while left >= 128
        {
            .add(cast(u8, left & 127 | 128))
            left >>= 7
        }

        .add(cast(u8, left))
    }

    // Writes a number that is often close to another one, on either side.
    mtd distance(value, from: u32)
    {
        let step = value - #wrap from
        .number((step << 1) ^ (step >> 31 ? Swag.U32.Max : 0))
    }
}

#[Swag.Inline]
private impl ByteReader
{
    mtd take()->u8
    {
        let value = .at[0]
        .at += 1
        return value
    }

    mtd number()->u64
    {
        var value = cast(u64, .take())
        if value < 128
        {
            return value
        }

        value &= 127
        var shift = 7_u32
        for
        {
            let part = cast(u64, .take())
            value |= (part & 127) << shift
            shift += 7
            if part < 128
            {
                return value
            }
        }
    }

    mtd small()->u32 => cast(u32, .number() & Swag.U32.Max)

    mtd distance(from: u32)->u32
    {
        let value = .small()
        return from + #wrap ((value >> 1) ^ (value & 1 ? Swag.U32.Max : 0))
    }
}

impl PackedCode
{
    // Adds the bytes of `function` at the end of `bytes`.
    func pack(function: *const IrFunction, bytes: *Array!{u8})->PackedCode
    {
        // The most that an item of each list can take.
        const MaxInst     = 3 + 5 * 5 + 10
        const MaxBlock    = 10
        const MaxSlot     = 11
        const MaxArgument = 5

        let start = bytes.count
        let most  = function.code.count * MaxInst + function.blocks.count * MaxBlock + function.slots.count * MaxSlot + function.arguments.count * MaxArgument + function.values.count
        if bytes.capacity - start < most
        {
            bytes.reserve(Math.max(bytes.capacity * 2, start + most))
        }

        let first = bytes.emplaceAddress(cast(u32, most))
        var out   = ByteWriter{first}
        var last, position = 0_u32
        for ref inst in function.code
        {
            var parts: PackedPart
            parts |= inst.a != NoValue ? .A : .Nothing
            parts |= inst.b != NoValue ? .B : .Nothing
            parts |= inst.dst != NoValue ? .Result : .Nothing
            parts |= inst.detail != 0 ? .Detail : .Nothing
            parts |= inst.imm != 0 ? .Imm : .Nothing
            parts |= inst.position != position ? .Position : .Nothing
            out.add(cast(u8, parts))
            out.add(cast(u8, inst.op))
            out.add(cast(u8, inst.type))
            if parts & .A
            {
                out.distance(inst.a, last)
            }

            if parts & .B
            {
                out.distance(inst.b, last)
            }

            if parts & .Result
            {
                out.distance(inst.dst, last)
                last = inst.dst
            }

            if parts & .Detail
            {
                out.number(inst.detail)
            }

            if parts & .Imm
            {
                out.number(inst.imm)
            }

            if parts & .Position
            {
                out.distance(inst.position, position)
                position = inst.position
            }
        }

        // A block often starts where the one before ends.
        var next = 0_u32
        for block in function.blocks
        {
            out.distance(block.first, next)
            out.number(block.count)
            next = block.first + #wrap block.count
        }

        for slot in function.slots
        {
            out.number(slot.size)
            out.number(slot.align)
            out.add(slot.isShown ? 1 : 0)
        }

        for value in function.arguments
        {
            out.number(value)
        }

        for value in function.values
        {
            out.add(cast(u8, value))
        }

        let size = cast(u64, out.at - first)
        bytes.resize(start + size)
        return {place: start,
                size: cast(u32, size),
                code: cast(u32, function.code.count),
                blocks: cast(u32, function.blocks.count),
                slots: cast(u32, function.slots.count),
                arguments: cast(u32, function.arguments.count),
                values: cast(u32, function.values.count),
                sum: Hash.xxHash64(bytes.toSlice()[start until start + size])}
    }

    // Gives `function` the lists that `bytes` hold, and returns false when they are not those that were written.
    mtd const unpack(bytes: [..] const u8, function: *IrFunction)->bool
    {
        if .place > bytes.count or
           .size > bytes.count - .place or
           Hash.xxHash64(bytes[.place until .place + .size]) != .sum
        {
            return false
        }

        var from = ByteReader{bytes.buffer + .place}
        var made: IrFunction
        let code = made.code.emplaceAddress(.code)
        var last, position = 0_u32
        for i in .code
        {
            let parts = cast(PackedPart, from.take())
            let inst  = ref code[i]
            inst.op       = cast #bit(IrOp, from.take())
            inst.type     = cast #bit(IrType, from.take())
            inst.a        = parts & .A ? from.distance(last) : NoValue
            inst.b        = parts & .B ? from.distance(last) : NoValue
            inst.dst      = parts & .Result ? from.distance(last) : NoValue
            last          = parts & .Result ? inst.dst : last
            inst.detail   = parts & .Detail ? from.small() : 0
            inst.imm      = parts & .Imm ? from.number() : 0
            position      = parts & .Position ? from.distance(position) : position
            inst.position = position
        }

        let blocks = made.blocks.emplaceAddress(.blocks)
        var next   = 0_u32
        for i in .blocks
        {
            let first = from.distance(next)
            blocks[i] = {first, from.small()}
            next      = first + #wrap blocks[i].count
        }

        let slots = made.slots.emplaceAddress(.slots)
        for i in .slots
        {
            let size  = from.small()
            let align = from.small()
            slots[i] = {size, align, from.take() != 0}
        }

        let arguments = made.arguments.emplaceAddress(.arguments)
        for i in .arguments
        {
            arguments[i] = from.small()
        }

        let values = made.values.emplaceAddress(.values)
        for i in .values
        {
            values[i] = cast #bit(IrType, from.take())
        }

        exchangeCode(function, ref made)
        return true
    }
}

// Gives a function the code of `made`, which takes the one that the function had.
func exchangeCode(function, made: *IrFunction)
{
    swap(ref function.code, ref made.code)
    swap(ref function.blocks, ref made.blocks)
    swap(ref function.slots, ref made.slots)
    swap(ref function.arguments, ref made.arguments)
    swap(ref function.values, ref made.values)
}
