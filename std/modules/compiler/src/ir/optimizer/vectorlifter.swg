#global internal

using Core

// Turns the operations on vectors in memory into operations on values.
//
// Each operand is loaded and each result stored, which the other passes then do away with: a vector
// that stays in the function never goes through memory.
struct VectorLifter
{
    private
    {
        target:     maybe *IrFunction
        data:       maybe *const Array!{u8}
        code:       Array!{IrInst}
        definition: Array!{u32}     // Instruction that writes each value, plus one, or `NoValue` when several do
        position:   u32
    }
}

impl VectorLifter
{
    // Rewrites `function`, and tells whether it had such operations.
    mtd run(module: *const IrModule, function: *IrFunction)->bool
        where .code keeps function
        where .data keeps module
        where .target keeps function
        where function.code keeps me
        where ends .code
        where ends .definition
        where ends function.values
    {
        var isFound = false
        for ref inst in function.code where (inst.op == .Vector or inst.op == .MemCopy) and .isLifted(inst)
        {
            isFound = true
            break
        }

        if not isFound
        {
            return false
        }

        .target = function
        .data   = ref module.data
        .findDefinitions(function)
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if .isLifted(inst)
                {
                    .lift(deref inst)
                }
                else
                {
                    .code.add(deref inst)
                }
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
        return true
    }
}

private impl VectorLifter
{
    // What the processor tells depends on more than its operands.
    func isLifted(inst: *const IrInst)->bool
    {
        if inst.op != .Vector
        {
            return inst.op == .MemCopy and inst.detail == 1
        }

        let op = vectorOpOf(inst.detail)
        return op != .CpuId and op != .ReadXcr0
    }

    mtd findDefinitions(function: *IrFunction)
    {
        .definition.clear()
        .definition.resize(function.values.count)
        for i in function.paramCount
        {
            .definition[i] = NoValue
        }

        for ref inst, i in function.code where writesValue(inst)
        {
            let at = ref .definition[inst.dst]
            deref at = deref at == 0 ? cast(u32, i) + 1 : NoValue
        }
    }

    mtd emit(inst: IrInst)
    {
        .code.add(inst)
        .code.backPtr().position = .position
    }

    mtd compute(inst: IrInst)->u32
    {
        let result = .target!.addValue(inst.type)
        var made   = inst
        made.dst = result
        .emit(made)
        return result
    }

    mtd lift(inst: IrInst)
    {
        if inst.op == .MemCopy
        {
            let type = inst.imm == 32 ? IrType.V256 : .V128
            .position = inst.position
            let value = .read(inst.b, type)
            .emit({op: .Store, type: type, dst: NoValue, a: inst.a, b: value})
            return
        }

        let op     = vectorOpOf(inst.detail)
        let isWide = isWideVector(inst.detail)
        let detail = packedDetail(op, inst.type, isWide, selectorOf(inst.detail))
        .position = inst.position
        let first  = .read(inst.b, packedFirst(detail))
        let second = isUnary(op) ? first : .read(cast(u32, inst.imm), packedSecond(detail))
        let third  = readsTarget(op) ? .read(inst.a, packedType(detail)) : first
        let type   = packedResult(detail)
        let result = .compute({op: .Packed, type: type, a: first, b: second, imm: third, detail: detail})
        .emit({op: .Store, type: type, dst: NoValue, a: inst.a, b: result})
    }

    // Reads what is at `address`.
    mtd read(address: u32, type: IrType)->u32
    {
        let at = .definition[address]
        if at != 0 and at != NoValue
        {
            // The functions of a compile-time evaluation come without the data of their module.
            let source = ref .target!.code[at - 1]
            let isHere = source.op == .GlobalAddress and source.imm + sizeOf(type) <= .data!.count
            if isHere and source.detail == 1
            {
                return .compute(constantVector(unwrap .data, address, source.imm, type))
            }
        }

        return .compute({op: .Load, type: type, a: address})
    }
}

// Returns the operation that gives the vector, or the 64-bit integer, at offset `offset` of `data`.
//
// Value `address` is its address, and the bytes there must never change.
func constantVector(data: *const Array!{u8}, address: u32, offset: u64, type: IrType)->IrInst
{
    let bytes  = data.storage() + offset
    let first  = deref cast(*const u64, bytes)
    var isSame = true
    for i in 8_u64 until sizeOf(type)
    {
        isSame = isSame and bytes[i] == bytes[i - 8]
    }

    if isSame
    {
        return {op: .Const, type: type, dst: NoValue, imm: first}
    }

    let detail = packedDetail(.Constant, .I8, type == .V256)
    return {op: .Packed, type: type, dst: NoValue, a: address, b: address, imm: address, detail: detail}
}
