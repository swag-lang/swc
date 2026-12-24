#global internal

using Core

// Turns into a loop the recursive calls that a function returns right after.
//
// `return walk(next)` goes back to the start with new parameters. So does `return x + walk(next)`,
// once a total keeps `x`: the order of the sums changes, which integers do not notice. What the
// function returns elsewhere then takes the total into account.
struct RecursionRemover
{
    private
    {
        code:   Array!{IrInst}
        blocks: Array!{IrBlock}
        merge:  IrOp     // Operation between a returned value and a call, or `Nop`
        total:  u32
    }
}

impl RecursionRemover
{
    // Rewrites the calls that function `index` makes to itself, and tells whether there was one.
    mtd run(function: *IrFunction, index: u32)->bool
        where .blocks keeps function
        where .code keeps function
        where function.blocks keeps me
        where function.code keeps me
        where ends .blocks
        where ends .code
        where ends function.values
    {
        // A stack variable would be another one in each call.
        if not function.slots.isEmpty() or not .findCalls(function, index)
        {
            return false
        }

        .code.clear()
        .blocks.clear()
        if .merge != .Nop
        {
            .total = addValue(function, function.returnType)
            .code.add(IrInst{op: .Const, type: function.returnType, dst: .total, a: NoValue, b: NoValue, imm: identityOf(.merge)})
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: 1})
        .blocks.add(IrBlock{0, cast(u32, .code.count)})
        for i in cast(u32, function.blocks.count)
        {
            .copyBlock(function, index, function.blocks[i])
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
        return true
    }
}

private impl RecursionRemover
{
    // Looks for such calls, whose operations must be the same.
    mtd findCalls(function: *IrFunction, index: u32)->bool
    {
        var found: bool
        .merge = .Nop
        for block in function.blocks
        {
            let size = tailSize(function, index, block)
            if not size
            {
                continue
            }

            found = true
            if size == 3
            {
                let op = function.code[block.first + block.count - 2].op
                if .merge != .Nop and .merge != op
                {
                    return false
                }

                .merge = op
            }
        }

        return found
    }

    mtd copyBlock(function: *IrFunction, index: u32, block: IrBlock)
    {
        let first = cast(u32, .code.count)
        let size  = tailSize(function, index, block)
        for at in block.first until block.first + block.count - size
        {
            var inst = function.code[at]
            switch inst.op
            {
            case .Jump:
                inst.a += 1

            case .Branch:
                inst.a += 1
                inst.b += 1

            case .Return:
                if .merge != .Nop
                {
                    let result = addValue(function, inst.type)
                    .code.add(IrInst{.merge, inst.type, result, .total, inst.a, inst.position})
                    inst.a = result
                }

            default:
                break
            }

            .code.add(inst)
        }

        if size
        {
            .restart(function, block, size)
        }

        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Goes back to the start with the arguments of the call that ends `block`.
    mtd restart(function: *IrFunction, block: IrBlock, size: u32)
    {
        let end  = block.first + block.count
        let call = function.code[end - size]
        if size == 3
        {
            let merge = function.code[end - 2]
            let other = merge.a == call.dst ? merge.b : merge.a
            .code.add(IrInst{merge.op, merge.type, .total, .total, other, merge.position})
        }

        // An argument can be a parameter that another one replaces: read them all first.
        let first = cast(u32, function.values.count)
        for i in function.paramCount
        {
            let type = function.values[i]
            .code.add(IrInst{.Copy, type, addValue(function, type), function.arguments[call.b + i], NoValue, call.position})
        }

        for i in function.paramCount
        {
            .code.add(IrInst{.Copy, function.values[i], i, first + i, NoValue, call.position})
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: 1, b: NoValue, position: call.position})
    }
}

private func addValue(function: *IrFunction, type: IrType)->u32
{
    function.values.add(type)
    return cast(u32, function.values.count - 1)
}

// Returns the number of instructions that a jump to the start replaces at the end of `block`.
private func tailSize(function: *const IrFunction, index: u32, block: IrBlock)->u32
{
    if block.count < 2
    {
        return 0
    }

    let last  = ref function.code[block.first + block.count - 1]
    let inner = ref function.code[block.first + block.count - 2]
    if last.op != .Return
    {
        return 0
    }

    if inner.op == .Call and inner.a == index
    {
        return last.type == .Void or last.a == inner.dst ? 2 : 0
    }

    if block.count < 3 or
       inner.dst != last.a or
       inner.type != function.returnType or
       not canMerge(inner.op)
    {
        return 0
    }

    let call = ref function.code[block.first + block.count - 3]
    return call.op == .Call and call.a == index and (inner.a == call.dst) != (inner.b == call.dst) ? 3 : 0
}

func canMerge(op: IrOp)->bool
    where never writes
{
    switch op
    {
    case .Add, .Mul, .And, .Or, .Xor: return true
    default: return false
    }
}

// Returns the value that `op` leaves the other operand unchanged with.
func identityOf(op: IrOp)->u64
{
    switch op
    {
    case .Mul: return 1
    case .And: return Swag.U64.Max
    default:   return 0
    }
}
