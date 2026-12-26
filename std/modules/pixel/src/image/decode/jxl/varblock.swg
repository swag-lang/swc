#global #[Swag.StrictSafety]

//! Format: JPEG XL variable-size transform blocks.
//! Role: Describes every block shape and derives its coefficient orders.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal struct BlockShape
{
    columns, rows: u8     // Covered 8x8 cells.
    order:         u8
    matrix:        u8
}

internal const BlockShapeCount  = 27_u32
internal const BlockOrderCount  = 13_u32
internal const BlockMatrixCount = 17_u32
internal const MaximumBlockArea = 65536_u32

internal const Block8x8     = 0_u32
internal const BlockPlain   = 1_u32
internal const Block2x2     = 2_u32
internal const Block4x4     = 3_u32
internal const Block4x8     = 12_u32
internal const Block8x4     = 13_u32
internal const BlockCorners = 14_u32
internal const Block64x64   = 18_u32

internal const BlockShapes: [BlockShapeCount] BlockShape = [
    {1,  1,  0,  0},
    {1,  1,  1,  1},
    {1,  1,  1,  2},
    {1,  1,  1,  3},
    {2,  2,  2,  4},
    {4,  4,  3,  5},
    {1,  2,  4,  6},
    {2,  1,  4,  6},
    {1,  4,  5,  7},
    {4,  1,  5,  7},
    {2,  4,  6,  8},
    {4,  2,  6,  8},
    {1,  1,  1,  9},
    {1,  1,  1,  9},
    {1,  1,  1,  10},
    {1,  1,  1,  10},
    {1,  1,  1,  10},
    {1,  1,  1,  10},
    {8,  8,  7,  11},
    {4,  8,  8,  12},
    {8,  4,  8,  12},
    {16, 16, 9,  13},
    {8,  16, 10, 14},
    {16, 8,  10, 14},
    {32, 32, 11, 15},
    {16, 32, 12, 16},
    {32, 16, 12, 16}]

const PermutationContexts = 8_u32

// Reads a permutation whose first `skip` entries keep their place.
internal func readPermutation(run: *ResidualRun, input: *BitInput, coding: *const EntropyCode, skip, size: u32)->Array!{u32} fail
{
    const Unbounded = Swag.U32.Max
    func context(value: u32)->u32 => Math.min(32 - Math.leadingZeros(value), PermutationContexts - 1)

    let count = cast(u64, try run.readUnsigned(input, coding, context(size), Unbounded)) + skip
    if count > size
    {
        fail InvalidFormatError{"JPEG XL permutation is too long"}
    }

    // Each code selects one of the values still unused. A Fenwick tree finds it in logarithmic time.
    let levels = 32 - Math.leadingZeros(size - 1)
    let span   = 1_u32 << levels
    var unused: Array!{u32}
    unused.reserve(span + 1)
    for i in span + 1
    {
        unused.add(i & (0 - #wrap i))
    }

    var result: Array!{u32}
    result.reserve(size)
    var last: u32
    for i in size
    {
        var code: u32
        if i >= skip and i < count
        {
            code = try run.readUnsigned(input, coding, context(last), Unbounded)
            last = code
            if code >= size - i
            {
                fail InvalidFormatError{"JPEG XL permutation index is invalid"}
            }
        }

        var position: u32
        var step      = span
        var remaining = code + 1
        while step
        {
            let next = position + step
            if next <= span and unused[next] < remaining
            {
                position  = next
                remaining -= unused[next]
            }

            step >>= 1
        }

        result.add(position)
        var index = position + 1
        while index <= span
        {
            unused[index] -= 1
            index         += index & (0 - #wrap index)
        }
    }

    return #move result
}

internal func readStandalonePermutation(input: *BitInput, size: u32)->Array!{u32} fail
{
    let coding = try readEntropy(input, PermutationContexts)
    var run    = ResidualRun{state: try beginEntropy(input, ref coding)}
    run.init(ref coding, Swag.U32.Max, 0)
    let result = try readPermutation(ref run, input, ref coding, 0, size)
    try finishEntropy(run.state, ref coding)
    return #move result
}

// Lists coefficient positions by increasing frequency, the averages of the covered cells first.
func naturalOrder(shape: BlockShape)->Array!{u32}
{
    let long   = cast(u32, Math.max(shape.columns, shape.rows))
    let short  = cast(u32, Math.min(shape.columns, shape.rows))
    let ratio  = long / short
    let stride = long * 8
    var result: Array!{u32}
    result.resize(cast(u64, long) * short * 64)
    var next = long * short
    for diagonal in 2 * stride - 1
    {
        let first = diagonal < stride ? 0_u32 : diagonal - stride + 1
        let last  = Math.min(diagonal, stride - 1)
        for i in first to last
        {
            // Successive diagonals run in opposite directions.
            let x = diagonal & 1 ? diagonal - i : i
            let y = diagonal - x
            if y % ratio
            {
                continue
            }

            let row   = y / ratio
            var place = row * long + x
            if x >= long or row >= short
            {
                place = next
                next  += 1
            }

            result[place] = row * stride + x
        }
    }

    return #move result
}

internal struct PassOrders
{
    custom: [BlockOrderCount][3] Array!{u32}
}

internal struct NaturalOrders
{
    kinds: [BlockOrderCount] Array!{u32}
}

impl NaturalOrders
{
    internal mtd prepare(kind: u32)
        where ends .kinds
    {
        if not .kinds[kind].count
        {
            for shape in BlockShapes where shape.order == kind
            {
                .kinds[kind] = naturalOrder(shape)
                break
            }
        }
    }
}

internal func readPassOrders(input: *BitInput, natural: *NaturalOrders)->PassOrders fail
    where ends natural.kinds
{
    const MaskTiers: [4] Tier = [{0, 0x5F}, {0, 0x13}, {0, 0}, {13, 0}]
    var result: PassOrders
    let mask = try input.tier(MaskTiers)
    if not mask
    {
        return #move result
    }

    let coding = try readEntropy(input, PermutationContexts)
    var run    = ResidualRun{state: try beginEntropy(input, ref coding)}
    run.init(ref coding, Swag.U32.Max, 0)
    for kind in BlockOrderCount where mask >> kind & 1
    {
        natural.prepare(kind)
        let source = ref natural.kinds[kind]
        let size   = cast(u32, source.count)
        for channel in 3
        {
            var order = try readPermutation(ref run, input, ref coding, size / 64, size)
            for ref position in order
            {
                deref position = source[deref position]
            }

            result.custom[kind][channel] = #move order
        }
    }

    try finishEntropy(run.state, ref coding)
    return #move result
}
