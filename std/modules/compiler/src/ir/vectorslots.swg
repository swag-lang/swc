#global #[Swag.StrictSafety]
#global internal

using Core

// Puts the vector values of a function back in memory, for an engine whose registers only hold scalars.
//
// Each value gets a stack variable, and each operation becomes the [[Compiler.IrOp.Vector]] that does the
// same in memory.
private struct VectorSpiller
{
    #[Swag.View]
    source:   *const IrFunction
    #[Swag.View]
    result:   *IrFunction
    slots:    Array!{u32}     // Stack variable of each value, plus one
    position: u32
}

// Tells whether some value of `function` is a vector.
func hasVectorValues(function: *const IrFunction)->bool
{
    for type in function.values where isVector(type)
    {
        return true
    }

    return false
}

// Writes in `result` the code of `source` without vector values.
func spillVectorValues(source: *const IrFunction, result: *IrFunction)
    where ends result.code
    where ends result.slots
    where ends result.values
    where ends result
{
    deref result = deref source
    result.code.clear()
    var spiller = VectorSpiller{source, result}
    for type in source.values
    {
        spiller.slots.add(isVector(type) ? result.addSlot(sizeOf(type), 16) + 1 : 0)
    }

    // Nothing reads the values any more, but a type that no engine knows would be in the way.
    for ref type in result.values where isVector(deref type)
    {
        deref type = .I64
    }

    for block, i in source.blocks
    {
        result.blocks[i] = {cast(u32, result.code.count), 0}
        for at in block.first until block.first + block.count
        {
            spiller.visit(ref source.code[at])
        }

        result.blocks[i].count = cast(u32, result.code.count) - result.blocks[i].first
    }
}

private impl VectorSpiller
{
    mtd emit(inst: IrInst) { addAt(ref .result.code, inst, .position) }

    mtd compute(op: IrOp, a = 0_u32, b = 0_u32, imm = 0_u64)->u32
    {
        let value = .result.addValue(.I64)
        .emit({op: op, type: .I64, dst: value, a: a, b: b, imm: imm})
        return value
    }

    mtd slotAddress(slot: u32)->u32 => .compute(.SlotAddress, slot)

    // Returns the address of vector `value`.
    mtd placeOf(value: u32)->u32 => .slotAddress(.slots[value] - 1)

    // Returns the address of a new stack variable that holds scalar `value`, and zeros after it.
    mtd placeScalar(value: u32)->u32
    {
        let place = .slotAddress(.result.addSlot(32, 16))
        .emit({op: .MemZero, dst: NoValue, a: place, imm: 32})
        .emit({op: .Store, type: .source.values[value], dst: NoValue, a: place, b: value})
        return place
    }

    // Returns the address of an operand, whatever it is.
    mtd placeAny(value: u32)->u32 => .slots[value] ? .placeOf(value) : .placeScalar(value)

    mtd addressAt(value: u32, offset: u64)->u32
    {
        return offset ? .compute(.Add, value, .compute(.Const, imm: offset)) : value
    }

    mtd copy(target, source: u32, size: u64)
    {
        .emit({op: .MemCopy, dst: NoValue, a: target, b: source, imm: size})
    }

    mtd visit(inst: *const IrInst)
    {
        .position = inst.position
        let size = cast(u64, sizeOf(inst.type))
        switch inst.op
        {
        case .Packed:
            .visitPacked(inst)
            return

        case .Const:
            if isVector(inst.type)
            {
                let bits  = .compute(.Const, imm: inst.imm)
                let place = .placeOf(inst.dst)
                for i in size / 8
                {
                    .emit({op: .Store, type: .I64, dst: NoValue, a: place, b: bits, imm: i * 8})
                }

                return
            }

        case .Copy, .BitCast:
            if isVector(inst.type)
            {
                if inst.dst != inst.a
                {
                    .copy(.placeOf(inst.dst), .placeOf(inst.a), size)
                }

                return
            }

        case .Load:
            if isVector(inst.type)
            {
                .copy(.placeOf(inst.dst), .addressAt(inst.a, inst.imm), size)
                return
            }

        case .Store:
            if isVector(inst.type)
            {
                .copy(.addressAt(inst.a, inst.imm), .placeOf(inst.b), size)
                return
            }

        default:
            break
        }

        .emit(deref inst)
    }

    mtd visitPacked(inst: *const IrInst)
    {
        let detail   = inst.detail
        let op       = vectorOpOf(detail)
        let lane     = packedLane(detail)
        let laneSize = cast(u64, sizeOf(lane))
        let size     = cast(u64, sizeOf(packedType(detail)))
        let offset   = selectorOf(detail) * laneSize
        switch op
        {
        case .Constant:
            .copy(.placeOf(inst.dst), inst.a, size)
            return

        case .Extract:
            if isVector(lane)
            {
                .copy(.placeOf(inst.dst), .addressAt(.placeOf(inst.a), offset), laneSize)
            }
            else
            {
                .emit({op: .Load, type: lane, dst: inst.dst, a: .placeOf(inst.a), imm: offset})
            }

            return

        case .Insert:
            let value = .placeAny(inst.b)
            let place = .placeOf(inst.dst)
            if inst.b == inst.dst
            {
                unreachable
            }

            if inst.dst != inst.a
            {
                .copy(place, .placeOf(inst.a), size)
            }

            .copy(.addressAt(place, offset), value, laneSize)
            return

        default:
            break
        }

        let first  = .placeAny(inst.a)
        let second = inst.b == inst.a ? first : .placeAny(inst.b)
        let place  = .slotAddress(.result.addSlot(32, 16))
        if readsTarget(op)
        {
            .copy(place, .placeOf(cast(u32, inst.imm)), size)
        }

        .emit({
            op: .Vector,
            type: lane,
            dst: NoValue,
            a: place,
            b: first,
            imm: second,
            detail: vectorDetail(op, isWideVector(detail), selectorOf(detail))})
        if op == .SignMask
        {
            .emit({op: .Load, type: .I32, dst: inst.dst, a: place})
        }
        else
        {
            .copy(.placeOf(inst.dst), place, size)
        }
    }
}
