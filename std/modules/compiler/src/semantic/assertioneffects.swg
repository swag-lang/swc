#global internal
#global namespace Semantic

using Core

// The part of a function's effects that an operand can see. Part zero is state that is
// independent of its arguments. The other parts are the parameters, numbered from one.
private struct EffectPart
{
    target: u32
    part:   u32
}

private struct EffectEdge
{
    from: u32
    into: EffectPart
}

private struct EffectCode
{
    writes: HashSet!{u32}
    calls:  Array!{EffectEdge}
}

// Writes to registers and slots created before this operand count as writes in the caller.
struct AssertionOperand
{
    unit: u32
    node: NodeId
    code: EffectCode
}

// Unknown values do not prove a write. In particular a call through an unknown address
// or a call to a foreign function is not evidence that the program changes.
private const NoEffectPart = NoValue

// A compiler-generated TLS lookup may lazily create its storage. Looking at a
// variable is transparent, but a write through the resulting address changes it.
private func threadVariableAddress(program: *const Program, target: u32)->bool
{
    if target >= program.owners.count
    {
        return false
    }

    let info = ref program.functions[program.owners[target]]
    return info.unit < program.units.count and program.units[info.unit].isOwn and info.symbol != 0 and
           program.names.get(program.symbols[info.symbol].name) == "__tlsVarPtr"
}

// Finds the address that a subsequent store changes. A load through an external address
// can fetch another external address, as when a parameter points to a struct with a pointer.
private func effectAddress(program: *const Program, reader: *AddressReader, value: IrValue, slots: u64, depth = 0_u32)->u32
{
    if depth == 32 or value == NoValue
    {
        return NoEffectPart
    }

    let place = reader.placeOf(value)
    switch place.root
    {
    case .Param: return place.index + 1
    case .Slot:  return place.index < slots ? 0 : NoEffectPart
    default:     break
    }

    let inst = reader.definitionOf(value)
    if not inst
    {
        return NoEffectPart
    }

    switch inst.op
    {
    case .GlobalAddress, .LoadThread, .ResourceAddress:
        return 0

    case .Call where threadVariableAddress(program, inst.a):
        return 0

    case .Copy, .BitCast:
        return effectAddress(program, reader, inst.a, slots, depth + 1)

    case .Add, .Sub:
        let offset = reader.definitionOf(inst.b)
        if not offset
        {
            return NoEffectPart
        }

        switch offset.op
        {
        case .Const, .ExtendS, .ExtendU, .Mul, .Shl:
            return effectAddress(program, reader, inst.a, slots, depth + 1)
        default:
            return NoEffectPart
        }

    case .Select:
        let left = effectAddress(program, reader, inst.a, slots, depth + 1)
        return left == effectAddress(program, reader, inst.b, slots, depth + 1) ? left : NoEffectPart

    case .Load where inst.type == .I64:
        let address = reader.placeOf(inst.a)
        if address.root == .Slot
        {
            return effectFromSlot(program, reader, address, inst.imm, slots, depth + 1)
        }

        return effectAddress(program, reader, inst.a, slots, depth + 1)

    default:
        return NoEffectPart
    }
}

// A local slot can hold a spill or a local alias of an external address. Follow the
// stored value when the slot has one definition and its address cannot escape.
private func effectFromSlot(program: *const Program, reader: *AddressReader, address: AddressPlace, offset, slots: u64, depth: u32)->u32
{
    let code   = unwrap reader.code
    let at     = address.offset + #wrap offset
    var value  = NoValue
    for ref inst in code.code
    {
        switch inst.op
        {
        case .Store:
            let target = reader.placeOf(inst.a)
            if target.root == .Slot and target.index == address.index
            {
                let start = target.offset + #wrap inst.imm
                let size  = sizeOf(inst.type)
                if start < at + #wrap 8 and at < start + #wrap size
                {
                    if value != NoValue or start != at or inst.type != .I64
                    {
                        return NoEffectPart
                    }

                    value = inst.b
                }
            }

        default:
            break
        }

        var escapes = false
        visitReads(code, inst)
        {
            let placed = reader.placeOf(deref operand)
            if placed.root == .Slot and placed.index == address.index and
               (inst.op != .Load and inst.op != .Store and inst.op != .Copy and inst.op != .Add or
                inst.op == .Store and operand == ref inst.b)
            {
                escapes = true
            }
        }

        if escapes
        {
            return NoEffectPart
        }
    }

    return effectAddress(program, reader, value, slots, depth)
}

// Printing through a compiler host has the same observable output as printing from
// a native program. An arbitrary host call has no such known contract.
private func writesOutput(program: *const Program, target: u32)->bool
{
    return target + 1 != program.runtimeHosts[.Context] and Slice.contains(program.runtimeHosts, target + 1)
}

private func mayWriteState(op: IrOp)->bool
{
    switch op
    {
    case .Call, .CallIndirect, .CallHost, .Breakpoint, .Device: return true
    default: return writesMemory(op)
    }
}

// The lowering still checks a branch that cannot run. Start at the entry
// and follow the real edges, selecting one successor for a known condition.
private func reachableEffectBlocks(code: *const IrFunction, reader: *const AddressReader)->Array!{bool}
{
    var reached: #returntype
    reached.resize(code.blocks.count)
    var pending: Array!{u32}
    pending.add(0)
    while not pending.isEmpty()
    {
        let block = pending.popBack()
        if reached[block]
        {
            continue
        }

        reached[block] = true
        // Some destinations are not filled until the rest of the operand is lowered.
        if code.blocks[block].count == 0
        {
            continue
        }

        let last = code.terminatorOf(block)
        if last.op == .Branch
        {
            let condition = reader.definitionOf(last.dst)
            if condition and condition.op == .Const
            {
                pending.add(condition.imm != 0 ? last.a : last.b)
                continue
            }
        }

        let next = successorsOf(last)
        if next.count != 0
        {
            pending.add(next.first)
        }

        if next.count > 1
        {
            pending.add(next.second)
        }
    }

    return reached
}

private func readEffects(program: *const Program, code: *IrFunction, start: BuilderMark, operand: bool)->EffectCode
{
    let isPresent = code.code.toSlice()[start.code until code.code.count]
    var found = false
    for ref inst in isPresent
    {
        if mayWriteState(inst.op) or operand and writesValue(inst) and inst.dst < start.values
        {
            found = true
            break
        }
    }

    var result: EffectCode
    if not found
    {
        return result
    }

    var reader: AddressReader
    reader.read(code)
    let reached = reachableEffectBlocks(code, ref reader)
    let instructions = code.code.toSlice()
    for ref block, index in code.blocks where reached[index]
    {
        let first = Math.max(start.code, cast(u64, block.first))
        let end   = cast(u64, block.first) + block.count
        if first >= end
        {
            continue
        }

        for ref inst in instructions[first until end]
        {
            if inst.op == .Breakpoint or inst.op == .Device or inst.op == .CallHost and writesOutput(program, inst.a) or
               operand and writesValue(inst) and inst.dst < start.values
            {
                result.writes.add(0)
                continue
            }

            if writesMemory(inst.op)
            {
                let part = effectAddress(program, ref reader, inst.a, start.slots)
                if part != NoEffectPart
                {
                    result.writes.add(operand ? 0 : part)
                }

                continue
            }

            if inst.op != .Call and inst.op != .CallIndirect
            {
                continue
            }

            let target = inst.op == .Call ? inst.a : reader.functionOf(inst.a)
            if target == NoValue
            {
                continue
            }

            result.calls.add({0, {target, 0}})
            for value, i in code.arguments.toSlice()[inst.b until inst.b + inst.imm]
            {
                let part = effectAddress(program, ref reader, value, start.slots)
                if part != NoEffectPart
                {
                    result.calls.add({operand ? 0 : part, {target, cast(u32, i) + 1}})
                }
            }
        }
    }

    return result
}

// Keeps the effect even when the assertion itself is about to be dropped from the IR.
func keepAssertionOperand(body: *Body, node: NodeId, start: BuilderMark)
{
    if body.program.quiet != 0
    {
        return
    }

    var code = readEffects(body.program, ref body.builder.target, start, true)
    if not code.writes.isEmpty() or not code.calls.isEmpty()
    {
        body.program.assertionOperands.add({body.unit, node, #move code})
    }
}

private struct AssertionReview
{
    program: *Program
    code:    HashTable!{u32, EffectCode}
    ignored: HashSet!{u32}
    clear:   HashSet!{u64}
    work:    Array!{EffectPart}
    seen:    HashSet!{u64}
}

private impl AssertionReview
{
    mtd read(target: u32)
    {
        let program = .program
        if target >= program.module.functions.count or .code.contains(target)
        {
            return
        }

        // A script can have an incomplete image of a previously unused import.
        // Write the bodies that its assertions need before it can start running.
        if program.later.keys != null and target < program.owners.count and
           program.functions[program.owners[target]].bodyState == .Waiting
        {
            lowerFunction(program, program.owners[target])
        }

        let function = ref program.module.functions[target]
        var effects: EffectCode
        if not .ignored.contains(target) and not threadVariableAddress(program, target) and
           not function.isReplaced and not function.isOpening and not function.findsContext
        {
            effects = readEffects(program, function, {}, false)
        }

        .code.add(target, #move effects)
    }

    // Visit each pair of function and part once, including cycles. Once a search
    // finds no write, no part it visited can lead to a write either.
    mtd changes(code: *const EffectCode)->bool
    {
        if code.writes.contains(0)
        {
            return true
        }

        .work.clear()
        .seen.clear()
        for ref edge in code.calls
        {
            .work.add(edge.into)
        }

        while not .work.isEmpty()
        {
            let current = .work.popBack()
            let key     = cast(u64, current.target) << 32 | current.part
            if .clear.contains(key) or .seen.contains(key)
            {
                continue
            }

            .seen.add(key)
            .read(current.target)
            let found = .code.tryFind(current.target)
            if not found
            {
                continue
            }

            if found.value.writes.contains(current.part)
            {
                return true
            }

            for ref edge in found.value.calls where edge.from == current.part
            {
                .work.add(edge.into)
            }
        }

        for key in .seen
        {
            .clear.add(key)
        }

        return false
    }
}

// Diagnoses operands against the complete code before optimization.
func checkAssertionEffects(program: *Program)
{
    if program.assertionOperands.isEmpty()
    {
        return
    }

    var review = AssertionReview{program}
    for target in borrowChecks(program)
    {
        review.ignored.add(target)
    }

    // Reading a deferred body can itself find more assertion operands.
    while not program.assertionOperands.isEmpty()
    {
        let pending = #move program.assertionOperands
        for ref operand in pending
        {
            if review.changes(ref operand.code)
            {
                program.report(operand.unit, .SemaErrAssertionEffect, operand.node)
            }
        }
    }
}
