#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Where the ids of an instruction are, as bits: bit `n` stands for word `n`, the first one holding
// the opcode.
struct OperandMask
{
    ids:  u32         // The bits from the end of the fixed operands on are set for a tail of ids.
    tail: SpvTail     // `None` when `ids` tells all.
    head: u8          // Words before the tail.
}

private func operandMask(op: u32)->OperandMask
{
    let shape = spvShape(op)
    var ids   = 0_u32
    var head  = 1_u32
    if shape.hasType
    {
        ids  |= 1_u32 << head
        head += 1
    }

    if shape.hasResult
    {
        ids  |= 1_u32 << head
        head += 1
    }

    ids  |= cast(u32, shape.ids) << head
    head += shape.count
    if shape.tail == .Ids
    {
        return {ids | ~((1_u32 << head) - 1), .None, cast(u8, head)}
    }

    return {ids, shape.tail == .Literals ? .None : shape.tail, cast(u8, head)}
}

private const CoreMasks = #run
{
    var result: [404] OperandMask
    for op in result.count
    {
        result[op] = operandMask(cast(u32, op))
    }

    return result
}

// Runs `stmt` with the address of each word of the instructions of `words` that holds an id.
//
// `op` is the opcode, and `at` the place of its first word. A word of the instruction that is no
// id, such as a literal, is never visited.
#[Swag.Macro]
func visitIds(words: [..] u32, stmt: #code(id: *u32))
{
    let first = words.buffer
    let count = words.count
    var at    = 0_u64
    while at < count
    {
        let instruction = first + at
        let size        = instruction[0] >> 16
        let op          = instruction[0] & 0xFFFF
        let shape       = op < 404 ? CoreMasks[op] : operandMask(op)
        at += size

        // The first 32 words by their bits.
        var bits = size < 32 ? shape.ids & ((1_u32 << size) - 1) : shape.ids
        while bits
        {
            let word = Swag.trailingZeros(bits)
            bits &= bits - 1
            #inject(stmt, id = cast(*u32, instruction + word))
        }

        if shape.tail == .None
        {
            // Every word that remains is like the last of the 32.
            if size > 32 and shape.ids >> 31
            {
                for word in 32_u32 until size
                {
                    #inject(stmt, id = cast(*u32, instruction + word))
                }
            }
        }
        else
        {
            var word = cast(u32, shape.head)
            var step = 2_u32
            switch shape.tail
            {
            case .LiteralIds:
                word += 1

            case .MaskIds:
                word += 1
                step = 1

            case .MemoryAccess:

                // An alignment follows the mask that has its bit.
                word += word < size and instruction[word] & 2 ? 2 : 1
                step = 1

            default:
                break
            }

            while word < size
            {
                #inject(stmt, id = cast(*u32, instruction + word))
                word += step
            }
        }
    }
}
