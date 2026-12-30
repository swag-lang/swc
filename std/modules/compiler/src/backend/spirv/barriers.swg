#global #[Swag.StrictSafety]
#global internal

using Core

// Facts about one invocation in workgroup zero. Only the two coordinate vectors
// and exact integer constants are tracked. In particular a load is always unknown.
private struct LaneValue
{
    scalar: Folded
    vector: LaneCoordinates
}

private enum LaneCoordinates: u8
{
    Unknown
    Invocation
    Group
}

private func laneValue(function: *const IrFunction, inst: *const IrInst, values: [..] const LaneValue, lane: u32, at: [3] u32)->LaneValue
{
    switch inst.op
    {
    case .Compute:
        let call = deviceCallOf(inst.detail)
        switch call
        {
        case .LocalInvocationIndex: return {{true, lane}}
        case .GlobalInvocationId, .LocalInvocationId: return {vector: .Invocation}
        case .WorkgroupId: return {vector: .Group}
        default: return {}
        }

    case .Copy:
        return values[inst.a]

    case .Select:
        let condition = values[inst.imm].scalar
        return condition.isKnown ? values[condition.bits != 0 ? inst.a : inst.b] : {}

    case .Extract:
        if inst.detail < 3
        {
            switch values[inst.a].vector
            {
            case .Invocation: return {{true, at[inst.detail]}}
            case .Group:      return {{true, 0}}
            default:          break
            }
        }

        return {}

    default:
        break
    }

    if not isInteger(inst.type)
    {
        return {}
    }

    switch inst.op
    {
    case .Const:
        return {{true, inst.imm & maskOf(inst.type)}}

    case .ExtendS, .ExtendU, .Truncate, .Neg, .Not:
        let operand = values[inst.a].scalar
        if operand.isKnown
        {
            return {foldUnary(inst.op, inst.type, function.values[inst.a], operand.bits)}
        }

    case .Add, .Sub, .Mul, .DivU, .RemU, .And, .Or, .Xor,
         .Shl, .ShrU, .ShrS, .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
        let a = values[inst.a].scalar
        let b = values[inst.b].scalar
        if a.isKnown and b.isKnown
        {
            return {foldBinary(inst.op, inst.type, a.bits, b.bits)}
        }

    default:
        break
    }

    return {}
}

// Helpers have already been inlined. Compare the sequence of static rendezvous
// reached by concrete lanes, including a return as the end of the sequence.
// A path with an unknown branch contributes its known prefix only. Neither loops
// nor unusually large functions can consume more than the shared work budget.
func checkBarriers(function: *const IrFunction, size: [3] u32, result: *SpirvShader)
    where ends result.failure
{
    var lanes = 1_u32
    for extent in size
    {
        if extent == 0 or extent > 1024 / lanes
        {
            return
        }

        lanes *= extent
    }

    if lanes == 1
    {
        return
    }

    var events: Array!{struct { site: u32, lane: u32 }}
    var values: Array!{LaneValue}
    var budget = 262_144_u64
    for lane in lanes
    {
        if budget <= function.values.count
        {
            return
        }

        budget -= function.values.count
        values.clear()
        values.resize(function.values.count)
        let at      = [lane % size[0], lane / size[0] % size[1], lane / (size[0] * size[1])]
        var pc      = function.blocks[0].first
        var ordinal = 0_u32
        while budget != 0 and ordinal < 256
        {
            budget -= 1
            let inst = ref function.code[pc]
            if inst.op == .Return or (inst.op == .Device and deviceCallOf(inst.detail) == .ControlBarrier)
            {
                let site = inst.op == .Return ? NoValue : pc
                if ordinal == events.count
                {
                    events.add({site, lane})
                }
                else if events[ordinal].site != site
                {
                    let earlier = events[ordinal]
                    let barrier = site == NoValue ? earlier.site : site
                    result.position = function.code[barrier].position
                    result.failure  = Format.toString("a workgroup barrier that not all invocations reach together [workgroup=0,0,0 localIndices=%,% barrier=%]", earlier.lane, lane, ordinal + 1)
                    return
                }

                if site == NoValue
                {
                    break
                }

                ordinal += 1
            }

            switch inst.op
            {
            case .Trap:
                break

            case .Jump:
                pc = function.blocks[inst.a].first
                continue

            case .Branch:
                let test = values[inst.dst].scalar
                if test.isKnown
                {
                    pc = function.blocks[test.bits != 0 ? inst.a : inst.b].first
                    continue
                }

            default:
                if writesValue(inst)
                {
                    values[inst.dst] = laneValue(function, inst, values.toSlice(), lane, at)
                }

                pc += 1
                continue
            }

            break
        }
    }
}
