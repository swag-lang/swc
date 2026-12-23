#global internal

using Core

// Computes the calls whose arguments are all constants, when the function only computes.
//
// The code runs here as it is, with the operations of [[Compiler.foldBinary]], which give no result
// wherever the program could tell the difference. The attempt stops as soon as the code does something
// else than computing: a trap, a call to the host or through an address, an access to memory that is
// not a stack variable of its own. The call then stays.
//
// The result of each inner call is remembered, so a recursion computes each case once. A budget
// bounds the instructions that run for the calls of one function. Nothing that is known goes from one of
// these functions to the next, so that the result does not depend on their order.
struct CallEvaluator
{
    private
    {
        budget:     s64                    // Instructions that can still run
        kept:       maybe *const KeptFunctions
        links:      maybe *const CallOrder
        function:   u32                    // Function whose calls are evaluated, or `NoValue`
        cycle:      u32                    // Its cycle in `links`
        definition: Array!{u32}            // Definition of each value of the caller, or `NoValue`
        given:      Array!{u64}
        contracts:  Array!{Answer}         // Tells which functions a processor can round in another way

        answered:   Array!{u32}            // Functions with an answer there

        frames:    Array!{EvaluatedCall}
        registers: Array!{EvaluatedValue}
        memory:    Array!{u8}              // Stack variables of the calls in progress

        results:   Array!{KnownResult}
        arguments: Array!{u64}
        buckets:   Array!{u32}
    }
}

// Holds the functions of a module as they were before their recursion was unfolded.
//
// Levels of a recursion put in one call repeat what separate calls would have remembered.
struct KeptFunctions
{
    functions: Array!{maybe *IrFunction}
}

impl KeptFunctions
{
    mtd start(module: *const IrModule)
    {
        .clear()
        .functions.resize(module.functions.count)
    }

    // Keeps the code of function `index` as it is now, to run it whatever it becomes.
    mtd keep(function: *const IrFunction, index: u32)
    {
        let copy = Memory.new!{IrFunction}()
        deref copy = deref function
        .functions[index] = copy
    }

    mtd clear()
    {
        for function in .functions
        {
            Memory.delete(function)
        }

        .functions.clear()
    }

    mtd opDrop() { .clear() }
}

private struct EvaluatedValue
{
    bits:      u64
    isAddress: bool     // `bits` is an index in the memory of the evaluator
}

private struct EvaluatedCall
{
    function:  u32
    at:        u32     // Next instruction
    registers: u32     // First of its registers
    memory:    u32     // Start of its stack variables
    result:    u32     // Register of the caller that receives the result
    known:     u32     // Where the result is remembered, or `NoValue`
}

private struct KnownResult
{
    function: u32
    first:    u32     // First of its arguments
    next:     u32     // Next result of the same bucket
    state:    ResultState
    bits:     u64
}

private enum ResultState: u8
{
    Running
    Known
    Refused
}

private enum Answer: u8
{
    Unknown
    Yes
    No
}

private const Rewritten     = NoValue - 1     // Definition of a value that has several ones
private const FunctionBudget = 4_000_000_s64
private const CallBudget    = 1_000_000_s64
private const MaxMemory     = 1_u64 << 20
private const MaxRegisters  = 1_u64 << 20
private const MaxResults    = 1_u64 << 16
private const MaxArguments  = 8
private const BucketCount   = 4096_u64

impl CallEvaluator
{
    // Forgets the functions of the previous module. `kept` holds the ones of this module that were kept, and
    // `links` the functions that each one can reach.
    mtd start(module: *const IrModule, kept: *const KeptFunctions, links: *const CallOrder)
    {
        .kept  = kept
        .links = links
        .answered.clear()
        reset(ref .buckets, BucketCount, NoValue)
        reset(ref .contracts, module.functions.count, Answer.Unknown)
        .results.clear()
        .startFunction(NoValue)
    }

    // Forgets what the calls of the previous function gave, before those of function `index`, if any.
    mtd startFunction(index: u32)
    {
        .function = index
        .cycle    = index == NoValue ? NoValue : .links!.cycleOf[index]
        .budget = FunctionBudget
        .arguments.clear()
        if .results.count != 0
        {
            .results.clear()
            .buckets.fill(NoValue)
        }

        for index in .answered
        {
            .contracts[index] = .Unknown
        }

        .answered.clear()
    }

    // Replaces calls of `function` by their result, and tells whether there was one.
    mtd run(module: *const IrModule, function: *IrFunction)->bool
    {
        var hasCall = false
        for ref inst in function.code where inst.op == .Call and inst.dst != NoValue
        {
            hasCall = true
            break
        }

        if not hasCall
        {
            return false
        }

        .findConstants(function)
        var changed = false
        for ref inst in function.code where inst.op == .Call and inst.dst != NoValue
        {
            if module.functions[inst.a].isKept or not .readArguments(function, inst)
            {
                continue
            }

            let result = .evaluate(module, inst.a, .given.toSlice())
            if result.isKnown
            {
                deref inst = IrInst{op: .Const, type: inst.type, dst: inst.dst, position: inst.position, imm: result.bits}
                changed    = true
            }
        }

        return changed
    }

    // Returns the result of function `index` for these arguments.
    mtd evaluate(module: *const IrModule, index: u32, arguments: [..] const u64)->Folded
    {
        let limit = Math.max(.budget - CallBudget, 0)
        .frames.clear()
        .registers.clear()
        .memory.clear()

        // The result of the first call goes to a register of its own.
        .registers.add({})
        var first: [MaxArguments] EvaluatedValue
        for bits, i in arguments
        {
            first[i] = {bits: bits}
        }

        var isDone = .enter(module, index, first[0 until arguments.count], 0)
        while isDone and .frames.count != 0
        {
            isDone = .budget > limit and .step(module)
        }

        if not isDone
        {
            for ref frame in .frames where frame.known != NoValue
            {
                .results[frame.known].state = .Refused
            }

            return {}
        }

        return {true, .registers[0].bits}
    }
}

private impl CallEvaluator
{
    mtd findConstants(function: *IrFunction)
    {
        reset(ref .definition, function.values.count, NoValue)
        for ref inst, i in function.code where writesValue(inst)
        {
            let isFirst = .definition[inst.dst] == NoValue and inst.dst >= function.paramCount
            .definition[inst.dst] = isFirst ? cast(u32, i) : Rewritten
        }
    }

    mtd readArguments(function: *IrFunction, call: *const IrInst)->bool
    {
        if call.imm > MaxArguments
        {
            return false
        }

        .given.clear()
        for value in rangeOf(ref function.arguments, call.b, call.imm)
        {
            let definition = .definition[value]
            if definition >= Rewritten
            {
                return false
            }

            let inst = ref function.code[definition]
            if inst.op != .Const
            {
                return false
            }

            .given.add(inst.imm & maskOf(inst.type))
        }

        return true
    }

    mtd codeOf(module: *const IrModule, index: u32)->*const IrFunction
    {
        let known = .kept!.functions[index]
        return known ? known : ref module.functions[index]
    }

    // Starts a call, or takes its result when it is known. Returns false when it cannot be computed.
    mtd enter(module: *const IrModule, index: u32, arguments: [..] const EvaluatedValue, result: u32)->bool
    {
        // Another thread can be changing the functions that reach the caller.
        if index != .function and .links!.cycleOf[index] == .cycle
        {
            return false
        }

        let function = .codeOf(module, index)
        var known    = NoValue
        if .canRemember(function, arguments)
        {
            known = .find(index, arguments)
            if known != NoValue
            {
                let found = ref .results[known]
                if found.state == .Known
                {
                    .registers[result] = {bits: found.bits}
                }

                // A call that needs its own result never ends.
                return found.state == .Known
            }

            known = .remember(index, arguments)
        }

        var size = 0_u64
        for ref slot in function.slots
        {
            size = Memory.align(size, slot.align) + slot.size
        }

        let start = Memory.align(.memory.count, 16)
        let first = .registers.count
        .frames.add({index, function.blocks[0].first, cast(u32, first), cast(u32, start), result, known})
        .budget -= cast(s64, (size + function.values.count) / 8)
        if function.isKept or
           start + size > MaxMemory or
           first + function.values.count > MaxRegisters or
           .canContract(function, index)
        {
            return false
        }

        .memory.resize(start + size)
        .registers.resize(first + function.values.count)
        for value, i in arguments
        {
            .registers[first + i] = value
        }

        return true
    }

    // Tells whether a multiplication and an addition of the function can be rounded once.
    mtd canContract(function: *const IrFunction, index: u32)->bool
    {
        if .contracts[index] == .Unknown
        {
            .answered.add(index)
            var multiplies = false
            var adds       = false
            for ref inst in function.code
            {
                multiplies = multiplies or (inst.op == .MulF and not isRounded(inst))
                adds       = adds or ((inst.op == .AddF or inst.op == .SubF) and not isRounded(inst))
                if inst.op == .Vector or inst.op == .Packed
                {
                    let lane     = inst.op == .Vector ? inst.type : packedLane(inst.detail)
                    let isExact  = canRoundLanes(inst.detail, lane) and selectorOf(inst.detail) != RoundedLanes
                    let isScaled = vectorOpOf(inst.detail) == .Mul
                    multiplies = multiplies or (isExact and isScaled)
                    adds       = adds or (isExact and not isScaled)
                }
            }

            .contracts[index] = multiplies and adds and not function.isStrictFloat ? Answer.Yes : Answer.No
        }

        return .contracts[index] == .Yes
    }

    mtd leave(value: EvaluatedValue)
    {
        let frame = .frames.popBack()
        if frame.known != NoValue
        {
            .results[frame.known].state = .Known
            .results[frame.known].bits  = value.bits
        }

        .registers.resize(frame.registers)
        .memory.resize(frame.memory)
        if frame.result != NoValue
        {
            .registers[frame.result] = value
        }
    }

    // Runs one block of the last call, up to its next call. Returns false when it cannot be computed.
    mtd step(module: *const IrModule)->bool
    {
        let frame    = .frames.back()
        let function = .codeOf(module, frame.function)
        let at       = .computeUntilExit(function, frame)
        if at == NoValue
        {
            return false
        }

        let inst = ref function.code[at]
        switch inst.op
        {
        case .Call:
            return .call(module, function, inst, at + 1)

        case .Jump:
            .frames.backPtr().at = function.blocks[inst.a].first
            return true

        case .Branch:
            let condition = .registers[frame.registers + inst.dst].bits
            .frames.backPtr().at = function.blocks[condition != 0 ? inst.a : inst.b].first
            return true

        case .Return:
            let value = inst.type == .Void ? EvaluatedValue{} : .registers[frame.registers + inst.a]
            .leave(value)

            // An address of the function means nothing outside.
            return not value.isAddress

        default:
            return false
        }
    }

    // Runs the operations before the next call or the end of the block, and returns the index of that
    // instruction, or `NoValue` when one of the operations cannot be computed.
    mtd computeUntilExit(function: *const IrFunction, frame: EvaluatedCall)->u32
    {
        let registers = .registers.storage() + frame.registers
        var at        = frame.at
        for
        {
            let inst = ref function.code[at]
            .budget -= 1
            switch inst.op
            {
            case .Nop:
                break

            case .Call, .Jump, .Branch, .Return, .Trap:
                return at

            case .Const:
                registers[inst.dst] = {bits: inst.imm & maskOf(inst.type)}

            case .Copy:
                registers[inst.dst] = registers[inst.a]

            case .Select:
                registers[inst.dst] = registers[registers[cast(u32, inst.imm)].bits != 0 ? inst.a : inst.b]

            case .SlotAddress:
                registers[inst.dst] = {.addressOf(function, frame, inst.a) + #wrap inst.imm, true}

            case .Load, .Store, .MemZero, .MemCopy:
                if not .access(registers, inst)
                {
                    return NoValue
                }

            default:
                if not compute(function, registers, inst)
                {
                    return NoValue
                }
            }

            at += 1
        }
    }

    mtd call(module: *const IrModule, function: *const IrFunction, inst: *const IrInst, next: u32)->bool
    {
        if inst.imm > MaxArguments
        {
            return false
        }

        let first = .frames.back().registers
        .frames.backPtr().at = next
        var arguments: [MaxArguments] EvaluatedValue
        for value, i in rangeOf(ref function.arguments, inst.b, inst.imm)
        {
            arguments[i] = .registers[first + value]
        }

        return .enter(module, inst.a, arguments[0 until inst.imm], inst.dst == NoValue ? NoValue : first + inst.dst)
    }

    mtd addressOf(function: *const IrFunction, frame: EvaluatedCall, slot: u32)->u64
    {
        var offset = 0_u64
        for i in slot
        {
            offset = Memory.align(offset, function.slots[i].align) + function.slots[i].size
        }

        return frame.memory + Memory.align(offset, function.slots[slot].align)
    }

    // Accesses the stack variables. An address in one of them holds no other address.
    mtd access(registers: [*] EvaluatedValue, inst: *const IrInst)->bool
    {
        let isBlock = inst.op == .MemZero or inst.op == .MemCopy
        let place   = registers[inst.a]
        let size    = isBlock ? inst.imm : cast(u64, sizeOf(inst.type))
        let start   = isBlock ? place.bits : place.bits + #wrap inst.imm
        if not place.isAddress or not .isInMemory(start, size) or (not isBlock and isVector(inst.type))
        {
            return false
        }

        let target = .memory.storage() + start
        switch inst.op
        {
        case .Load:
            var bits = 0_u64
            Swag.memcpy(ref bits, target, size)
            registers[inst.dst] = {bits: bits}

        case .Store:
            var value = registers[inst.b]
            Swag.memcpy(target, ref value.bits, size)
            return not value.isAddress

        case .MemZero:
            .budget -= cast(s64, size / 16)
            Swag.memset(target, 0, size)

        default:
            let source = registers[inst.b]
            .budget -= cast(s64, size / 16)
            if not source.isAddress or not .isInMemory(source.bits, size)
            {
                return false
            }

            Swag.memmove(target, .memory.storage() + source.bits, size)
        }

        return true
    }

    mtd isInMemory(start, size: u64)->bool => start <= .memory.count and size <= .memory.count - start
}

// The results that are known.
private impl CallEvaluator
{
    // Only a call that gives a value, and receives no address, does the same thing each time.
    mtd canRemember(function: *const IrFunction, arguments: [..] const EvaluatedValue)->bool
    {
        for ref value in arguments
        {
            if value.isAddress
            {
                return false
            }
        }

        return function.returnType != .Void
    }

    mtd bucketOf(index: u32, arguments: [..] const EvaluatedValue)->u64
    {
        var hash = cast(u64, index)
        for ref value in arguments
        {
            hash = (hash ^ value.bits) * #wrap 0x9E37_79B9_7F4A_7C15
            hash ^= hash >> 29
        }

        return hash % BucketCount
    }

    mtd find(index: u32, arguments: [..] const EvaluatedValue)->u32
    {
        var at = .buckets[.bucketOf(index, arguments)]
        while at != NoValue
        {
            let known = ref .results[at]
            var same  = known.function == index
            for ref value, i in arguments
            {
                same = same and .arguments[known.first + i] == value.bits
            }

            if same
            {
                return at
            }

            .budget -= 1
            at = known.next
        }

        return NoValue
    }

    mtd remember(index: u32, arguments: [..] const EvaluatedValue)->u32
    {
        if .results.count == MaxResults
        {
            return NoValue
        }

        let bucket = .bucketOf(index, arguments)
        let place  = cast(u32, .results.count)
        .results.add({function: index, first: cast(u32, .arguments.count), next: .buckets[bucket]})
        for ref value in arguments
        {
            .arguments.add(value.bits)
        }

        .buckets[bucket] = place
        return place
    }
}

// Runs an operation without memory nor control flow.
private func compute(function: *const IrFunction, registers: [*] EvaluatedValue, inst: *const IrInst)->bool
{
    let traits = traitsOf(inst.op)
    if traits & (.ReadsList | .Effect | .LoadsMemory) or not (traits & .ReadsA)
    {
        return false
    }

    let a = registers[inst.a]
    if not (traits & .ReadsB)
    {
        let result = foldUnary(inst.op, inst.type, function.values[inst.a], a.bits)
        registers[inst.dst] = {bits: result.bits}
        return result.isKnown and not a.isAddress
    }

    let b = registers[inst.b]
    if inst.op == .MulAddF
    {
        let result = foldMulAdd(inst.type, a.bits, b.bits, registers[cast(u32, inst.imm)].bits)
        registers[inst.dst] = {bits: result.bits}
        return result.isKnown
    }

    // An address moves by a number, and nothing else is known of it.
    let result = foldBinary(inst.op, inst.type, a.bits, b.bits)
    let moves  = inst.op == .Add and not (a.isAddress and b.isAddress) or inst.op == .Sub and not b.isAddress
    registers[inst.dst] = {result.bits, a.isAddress or b.isAddress}
    return result.isKnown and (moves or not a.isAddress and not b.isAddress)
}
