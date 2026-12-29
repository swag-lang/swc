#global internal
#global namespace Semantic

using Core

// The closures that only run during a call.
//
// A closure given to a parameter that the callee neither keeps, nor shows by its result, nor gives to a task runs during the
// call, on the thread of the caller. It has the executor of the caller, and the locks that the caller holds there.
//
// Only a parameter `func||` counts: a plain function owns nothing and shows nothing, so that no clause says who keeps it.
//
// A closure can also go to a field of a variable of the stack, whose address goes to functions. Such an object holds the
// closure: each use of an address of the object is followed, in each function that receives one, and every use that is not
// known to leave the closure and the address where they are refuses.

private const ClosureSize  = 72_u64
private const CaptureStart = #sizeof(u64)

// Functions and objects that the search of one closure follows at most. A function that gives a part of what it receives to
// itself would give a new step each time.
private const MaxSteps = 256_u64

// Holds a closure that only its function can run, itself or by the calls that it makes.
struct ClosureUse
{
    body:     u32     // The function of the closure
    function: u32     // The one that makes it
    at:       u32     // The only instruction that receives it, or `NoValue` when there are several
    param:    u32     // Parameter that receives it there
}

// Holds the instruction of a function that lets the closure of a parameter run after the call.
struct ClosureEscape
{
    at, param: u32
}

// Holds a place of a function that has a closure, or its address.
private struct ClosureStep
{
    function: u32
    place:    ThreadPlace     // Of the closure
    isHeld:   bool            // The closure is in an object, any address of which can reach it: `place` is then in this object
    from:     u32             // Instruction of the first function that leads here
}

struct ClosureUses
{
    private
    {
        places:  ThreadPlaces
        shown:   maybe *const FunctionInfo          // The function of `places`
        params:  Array!{u64}                        // By function: its parameters whose closure only runs during the call, one bit for each
        escapes: HashTable!{u32, ClosureEscape}     // By function that does more than its signature says: the instruction
        judged:  Array!{u64}                        // By function: its parameters that `params` tells of
        uses:    Array!{ClosureUse}
        bodies:  Array!{u32}     // By function: its place in `uses` plus one, or zero
        ranges:  HashTable!{u32, struct {a, b: u32}}     // By function: the closures that it makes
        steps:   Array!{ClosureStep}
        aliases: Array!{ThreadPlace}
        from:    u32     // [[ClosureStep.from]] of the steps that the current instruction adds
    }
}

impl ClosureUses
{
    // Returns whether a closure given to a parameter can only run during the call, on the thread of the caller.
    //
    // Those after the first 64 parameters are taken for closures that the callee keeps.
    mtd const runsDuringCall(function, param: u32)->bool => param < 64 and .params[function] >> param & 1 != 0

    // Returns whether a function has a parameter that only runs during the call.
    mtd const hasCallback(function: u32)->bool => .params[function] != 0

    // Returns all the closures that only run during a call.
    mtd const all()->[..] const ClosureUse => .uses.toSlice()

    // Returns where a closure is given, when it only runs during calls of the function that makes it, or null.
    mtd const useOf(body: u32)->maybe *const ClosureUse
    {
        let place = .bodies[body]
        return place == 0 ? null : ref .uses[place - 1]
    }

    // Returns the closures that only run during the calls of a function that [[readUses]] read.
    mtd const madeIn(function: u32)->[..] const ClosureUse
    {
        let known = .ranges.tryFind(function)
        return known == null ? [] : rangeOf(ref .uses, known.value.a, known.value.b - known.value.a)
    }

    // Returns the instruction that lets a parameter run after the call while the signature does not say it, or null.
    mtd const escapeOf(function: u32)->maybe *const ClosureEscape
    {
        let known = .escapes.tryFind(function)
        return known == null ? null : ref known.value
    }

    // Reads the parameters of every function.
    mtd readParams(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects)
    {
        .params.resize(program.functions.count)
        .judged.resize(program.functions.count)
        .bodies.resize(program.functions.count)
        for ref info, i in program.functions
        {
            for param in info.paramCount where isClosure(program, info, param) and not .isJudged(cast(u32, i), param)
            {
                let function = cast(u32, i)
                let place    = ThreadPlace{.Value, argumentOf(program, info, param), 0}
                var result   = saysNothing(program, signatures, effects, function, param)
                if result and hasCode(program, info)
                {
                    let escape = .follow(program, signatures, effects, {function: function, place: place})
                    let isSaid = program.units[info.unit].isStrict and not signatures.of(function).isInferred
                    result = escape == NoValue
                    .keepSteps(program, result)
                    if not result and
                       isSaid and
                       signatures.of(function).result >> Math.min(param, 63) & 1 == 0
                    {
                        .escapes.add(function, {escape, param})
                    }
                }

                let bit = param < 64 ? 1_u64 << param : 0_u64
                .params[function] |= result ? bit : 0_u64
                .judged[function] |= bit
            }
        }
    }

    // Finds the closures that a function makes and that only run during its calls.
    mtd readUses(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, function: u32)
    {
        let info = ref program.functions[function]
        if not hasCode(program, info)
        {
            return
        }

        let code  = ref program.module.functions[info.target]
        let first = cast(u32, .uses.count)
        for at in effects.sitesOf(function) where code.code[at].op == .Call and .hasCallback(program.owners[code.code[at].a])
        {
            let inst   = ref code.code[at]
            let callee = program.owners[inst.a]
            let called = ref program.functions[callee]
            for param in called.paramCount where .runsDuringCall(callee, param)
            {
                // The search of the previous one read other functions.
                .show(program, effects, info)
                let place = .places.placeOf(code.arguments[inst.b + argumentOf(program, called, param)])
                let body  = effects.closureAt(program, ref .places, place)
                if body == NoValue or not program.functions[body].isLambda
                {
                    continue
                }

                let known = .bodies[body]
                if known != 0
                {
                    .uses[known - 1].at = NoValue
                }

                if known == 0 and
                   .isMadeOnce(program, code, program.functions[body].target, place) and
                   .follow(program, signatures, effects, {function: function, place: place}) == NoValue
                {
                    .uses.add({body, function, at, param})
                    .bodies[body] = cast(u32, .uses.count)
                }
            }
        }

        if .uses.count != first
        {
            .ranges.add(function, {first, cast(u32, .uses.count)})
        }
    }
}

private impl ClosureUses
{
    // Returns whether `params` tells of a parameter.
    mtd const isJudged(function, param: u32)->bool => param < 64 and .judged[function] >> param & 1 != 0

    // Notes the parameters that a closure went through when it only runs during the call: it is the same for each of them.
    mtd keepSteps(program: *const Program, isDuring: bool)
    {
        for ref step in .steps where isDuring and not step.isHeld and step.place.root == .Value and step.place.offset == 0
        {
            let param = paramAt(program, ref program.functions[step.function], step.place.index)
            if param < 64
            {
                .params[step.function] |= 1_u64 << param
                .judged[step.function] |= 1_u64 << param
            }
        }
    }

    // Reads what the addresses of a function show, unless it was the last one read.
    mtd show(program: *const Program, effects: *const ThreadEffects, info: *const FunctionInfo)
    {
        if .shown != info
        {
            .shown = info
            .places.readClosure(program, ref program.module.functions[info.target], info, effects.testCalls())
        }
    }

    // Returns whether no other closure of a function has the same body.
    mtd const isMadeOnce(program: *const Program, code: *const IrFunction, target: u32, place: ThreadPlace)->bool
    {
        var made: u32
        for ref inst in code.code
        {
            switch inst.op
            {
            case .FuncAddress where inst.a == target:
                made += 1

            case .GlobalAddress where place.root != .Global or inst.imm != place.offset:
                let known = program.relocationAt(inst.imm)
                made += known != null and known.isFunction and known.target == target ? 2 : 0

            default:
                break
            }
        }

        return made <= (place.root == .Global ? 0 : 1)
    }

    // Follows a closure in a function and in those that receive it. Returns the instruction of the first function that lets it
    // run later or elsewhere, or `NoValue`.
    mtd follow(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, first: ClosureStep)->u32
    {
        .steps.clear()
        .steps.add(first)
        var done: u64
        while done < .steps.count
        {
            let step  = .steps[done]
            let found = step.isHeld
                        ? .followHeld(program, signatures, effects, step, first.function)
                        : .followIn(program, signatures, effects, step, first.function)
            if found != NoValue or .steps.count > MaxSteps
            {
                return step.function == first.function and found != NoValue ? found : step.from
            }

            done += 1
        }

        return NoValue
    }

    mtd const isAlias(place: ThreadPlace)->bool
    {
        for item in .aliases where item.root == place.root and
                                   item.index == place.index and
                                   place.offset - #wrap item.offset < ClosureSize
        {
            return true
        }

        return false
    }

    // Returns whether a place is what a closure captured, which its call receives beside its code.
    mtd const isContent(place: ThreadPlace)->bool
    {
        for item in .aliases where place.isSame(item.at(CaptureStart))
        {
            return true
        }

        return false
    }

    mtd followIn(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, step: ClosureStep, first: u32)->u32
    {
        let info = ref program.functions[step.function]
        let code = ref program.module.functions[info.target]
        .show(program, effects, info)
        .aliases.clear()
        .aliases.add(step.place)

        // A copy can come before the code that it is for.
        var known: u64
        while known != .aliases.count
        {
            known = .aliases.count
            for ref inst, i in code.code
            {
                .from = step.function == first ? cast(u32, i) : step.from
                if not .isKept(program, signatures, effects, step.function, code, inst)
                {
                    return cast(u32, i)
                }
            }
        }

        return NoValue
    }

    // Returns whether an instruction lets nothing else than this call run the closure. Adds where it goes.
    mtd isKept(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, function: u32, code: *const IrFunction, inst: *const IrInst)->bool
    {
        switch inst.op
        {
        case .Call where Slice.contains(effects.testCalls(), inst.a):
            return true

        case .Call:
            let callee = program.owners[inst.a]
            let info   = ref program.functions[callee]
            for i in cast(u32, inst.imm)
            {
                let place = .places.placeOf(code.arguments[inst.b + i])
                if not .isAlias(place)
                {
                    continue
                }

                let param = paramAt(program, info, i)
                if .isContent(place) and info.isLambda
                {
                    // The closure itself, whose body is known.
                    continue
                }

                if param == NoValue or
                   not isClosure(program, info, param) or
                   not saysNothing(program, signatures, effects, callee, param)
                {
                    return false
                }

                if .isJudged(callee, param)
                {
                    // The search of this one told it.
                    if .params[callee] >> param & 1 == 0
                    {
                        return false
                    }
                }
                else if hasCode(program, info)
                {
                    .add({function: callee, place: {.Value, i, 0}, from: .from})
                }
            }

            return true

        case .CallHost, .CallIndirect:
            for i in cast(u32, inst.imm)
            {
                let place = .places.placeOf(code.arguments[inst.b + i])
                if .isAlias(place) and
                   (inst.op == .CallHost or
                    not .isContent(place) or
                    not .isAlias(.places.loadedFrom(inst.a)))
                {
                    return false
                }
            }

            return true

        case .MemCopy:
            if not .isAlias(.places.placeOf(inst.b))
            {
                return true
            }

            let target = .places.placeOf(inst.a)
            if target.root != .Slot or inst.imm != ClosureSize
            {
                return false
            }

            // A field of a variable that holds more than the closure.
            if code.slots[target.index].size > ClosureSize
            {
                .add({function: function, place: target, isHeld: true, from: .from})
                return true
            }

            if target.offset != 0
            {
                return false
            }

            .addAlias(target)
            return true

        case .Store:
            if not .isAlias(.places.placeOf(inst.b))
            {
                return true
            }

            let target = .places.placeOf(inst.a).at(inst.imm)
            return target.root == .Slot and (.places.isRead(target) or .isCaptured(program, target))

        case .Return, .Select:
            return not .isAlias(.places.placeOf(inst.a)) and (inst.op == .Return or not .isAlias(.places.placeOf(inst.b)))

        case .Copy, .Add, .Sub:

            // An address that several instructions give is lost.
            return not .isAlias(.places.placeOf(inst.a)) or .places.placeOf(inst.dst).root != .Unknown

        case .AtomicStore, .AtomicExchange, .AtomicCompare:
            return not .isAlias(.places.placeOf(inst.b))

        default:
            return true
        }
    }

    // Returns whether a place of the stack is where another closure captures the one that is followed. Adds this closure.
    mtd isCaptured(program: *const Program, target: ThreadPlace)->bool
    {
        let body = .places.functionIn({.Slot, target.index, 0})
        if body == NoValue or target.offset < CaptureStart
        {
            return false
        }

        let index = program.owners[body]
        let info  = ref program.functions[index]
        for i in info.captureCount
        {
            let capture = ref program.closureCaptures[info.firstCapture + i]
            // A reference of the variable, or an address of it that the closure keeps as it is.
            if (capture.isAddress or capture.isFixed and TypeTable.isAddress(program.types.kindOf(capture.type))) and
               capture.offset == target.offset - CaptureStart
            {
                .addAlias({.Slot, target.index, 0})
                .add({function: index, place: {.Capture, cast(u32, capture.offset), 0}, from: .from})
                return true
            }
        }

        return false
    }

    // Follows an object that holds a closure in one function. Returns the instruction that can let the closure, or an address
    // of the object, go elsewhere, or `NoValue`.
    mtd followHeld(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, step: ClosureStep, first: u32)->u32
    {
        let info = ref program.functions[step.function]
        let code = ref program.module.functions[info.target]
        .show(program, effects, info)

        // A parameter that the function writes shows nothing that can be followed.
        if step.place.root == .Value and .places.placeOf(step.place.index).root != .Value
        {
            return 0
        }

        for ref inst, i in code.code
        {
            .from = step.function == first ? cast(u32, i) : step.from
            if not .isHeldIn(program, signatures, effects, step, code, inst)
            {
                return cast(u32, i)
            }
        }

        return NoValue
    }

    // Returns whether a value is an address in the object of a step.
    mtd const isInside(step: ClosureStep, value: IrValue)->bool
    {
        if value == NoValue
        {
            return false
        }

        let place = .places.placeOf(value)
        return place.root == step.place.root and place.index == step.place.index
    }

    // Returns whether one of the arguments of a call is an address in the object of a step.
    mtd const isAnyInside(step: ClosureStep, code: *const IrFunction, inst: *const IrInst)->bool
    {
        for i in cast(u32, inst.imm) where .isInside(step, code.arguments[inst.b + i])
        {
            return true
        }

        return false
    }

    // Returns whether an instruction leaves the closure of an object, and the addresses of the object, where they can be
    // followed. Adds where they go. An instruction that is not listed here cannot use such an address.
    mtd isHeldIn(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, step: ClosureStep, code: *const IrFunction, inst: *const IrInst)->bool
    {
        switch inst.op
        {
        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress, .Jump, .Branch, .Trap,
             .Breakpoint, .Prefetch, .MemZero, .MemEqual, .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            return true

        case .Load:
            if not .isInside(step, inst.a)
            {
                return true
            }

            // What is read from the closure can only run it.
            let start = .places.placeOf(inst.a).at(inst.imm)
            return not isOverlapping(step, start.offset, widthOf(inst.type)) or isOnlyCalled(code, inst.dst)

        case .Store:
            return not .isInside(step, inst.b) or .isKeptAddress(step, code, inst)

        case .MemCopy:
            if not .isInside(step, inst.b)
            {
                return true
            }

            let source = .places.placeOf(inst.b)
            if not isOverlapping(step, source.offset, inst.imm)
            {
                return true
            }

            // The whole closure, which goes to another variable of the stack.
            let before = step.place.offset - #wrap source.offset
            let target = .places.placeOf(inst.a)
            if before > inst.imm or
               inst.imm - before < ClosureSize or
               target.root != .Slot or
               .isInside(step, inst.a)
            {
                return false
            }

            .add({function: step.function, place: target.at(before), isHeld: true, from: .from})
            return true

        case .Copy:
            if not .isInside(step, inst.a)
            {
                return true
            }

            return .places.placeOf(inst.dst).isSame(.places.placeOf(inst.a))

        case .Add:

            // Only a constant distance from the start of the object stays known.
            if .isInside(step, inst.b)
            {
                return false
            }

            return not .isInside(step, inst.a) or .isInside(step, inst.dst)

        case .Call:
            if Slice.contains(effects.testCalls(), inst.a)
            {
                return true
            }

            for i in cast(u32, inst.imm) where .isInside(step, code.arguments[inst.b + i])
            {
                if not .isHeldArgument(program, signatures, effects, step, program.owners[inst.a], code.arguments[inst.b + i], i)
                {
                    return false
                }
            }

            return true

        case .CallHost:
            return not .isAnyInside(step, code, inst)

        case .CallIndirect:
            if .isInside(step, inst.a)
            {
                return false
            }

            // A closure of the object receives what it captured, as its last argument: the closure that is followed, or one that
            // is beside it.
            let called = .places.loadedFrom(inst.a)
            for i in cast(u32, inst.imm) where .isInside(step, code.arguments[inst.b + i])
            {
                if inst.detail != ClosureCall or
                   i + 1 != cast(u32, inst.imm) or
                   not .places.placeOf(code.arguments[inst.b + i]).isSame(called.at(CaptureStart)) or
                   not called.isSame(step.place) and isOverlapping(step, called.offset, ClosureSize)
                {
                    return false
                }
            }

            return true

        case .Return:
            return not .isInside(step, inst.a)

        case .Compute, .Device:
            return not .isAnyInside(step, code, inst)

        case .Select, .Vector, .Packed, .Each, .AtomicCompare:
            return not .isInside(step, inst.a) and
                   not .isInside(step, inst.b) and
                   not .isInside(step, cast(u32, inst.imm & 0xFFFF_FFFF))

        default:
            return not .isInside(step, inst.a) and not .isInside(step, inst.b)
        }
    }

    // Returns whether a stored address of the object stays in a variable of the stack that only holds it, and is only read
    // back whole.
    mtd const isKeptAddress(step: ClosureStep, code: *const IrFunction, inst: *const IrInst)->bool
    {
        let target = .places.placeOf(inst.a).at(inst.imm)
        if inst.type != .I64 or
           target.root != .Slot or
           target.offset != 0 or
           code.slots[target.index].size != #sizeof(u64) or
           .isInside(step, inst.a) or
           not .places.isRead(target)
        {
            return false
        }

        for ref other in code.code
        {
            switch other.op
            {
            case .Load where .places.placeOf(other.a).root == .Slot and .places.placeOf(other.a).index == target.index:
                if other.type != .I64 or
                   not .places.placeOf(other.a).at(other.imm).isSame(target) or
                   not .isInside(step, other.dst)
                {
                    return false
                }

            case .MemCopy where .places.placeOf(other.b).root == .Slot and .places.placeOf(other.b).index == target.index:
                return false

            default:
                break
            }
        }

        return true
    }

    // Returns whether a function can receive an address of the object. Adds what it receives, which is then followed in it.
    mtd isHeldArgument(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, step: ClosureStep, callee: u32, value: IrValue, index: u32)->bool
    {
        let info  = ref program.functions[callee]
        let place = .places.placeOf(value)

        // The closure itself, whose body is known.
        if info.isLambda and place.isSame(step.place.at(CaptureStart))
        {
            return true
        }

        let param = paramAt(program, info, index)
        // A function that the compiler makes, such as the one that ends the fields of an object, has no declared parameter.
        if param == NoValue and info.kind != .Hook or
           effects.callOf(callee) != .None or
           program.rareOf(ref info.attributes).foreign != 0 or
           not hasCode(program, info)
        {
            return false
        }

        for ref lend in effects.lendsOf(callee) where lend.param == param
        {
            return false
        }

        // The closure alone, as a value of its type.
        if param != NoValue and isClosure(program, info, param) and place.isSame(step.place)
        {
            if not saysNothing(program, signatures, effects, callee, param)
            {
                return false
            }

            if .isJudged(callee, param)
            {
                return .params[callee] >> param & 1 != 0
            }

            .add({function: callee, place: {.Value, index, 0}, from: .from})
            return true
        }

        // The code of the callee tells what it does with the object, whatever its signature says.
        .add({function: callee, place: {.Value, index, step.place.offset - #wrap place.offset}, isHeld: true, from: .from})
        return true
    }

    mtd addAlias(place: ThreadPlace)
        where ends .aliases
    {
        for item in .aliases where item.isSame(place)
        {
            return
        }

        .aliases.add(place)
    }

    mtd add(step: ClosureStep)
        where ends .steps
    {
        for ref item in .steps where item.function == step.function and item.isHeld == step.isHeld and item.place.isSame(step.place)
        {
            return
        }

        .steps.add(step)
    }
}

private func isClosure(program: *const Program, info: *const FunctionInfo, param: u32)->bool
    where never writes
{
    return program.types.kindOf(program.params[info.firstParam + param].type) == .Closure
}

private func hasCode(program: *const Program, info: *const FunctionInfo)->bool
    where never writes
{
    return info.target < program.module.functions.count and
           info.bodyState == .Done and
           info.kind != .Host and
           info.kind != .Foreign
}

// Returns whether some of the bytes from `start` of the object of a step are those of its closure.
private func isOverlapping(step: ClosureStep, start, size: u64)->bool
    where never writes
{
    // The closure can start before the address that the function received.
    let distance = cast #bit (s64, start - #wrap step.place.offset)
    return distance < cast(s64, ClosureSize) and distance + #wrap cast(s64, size) > 0
}

// Returns whether a value only runs, or is compared.
private func isOnlyCalled(code: *const IrFunction, value: IrValue)->bool
    where never writes
{
    for ref inst in code.code
    {
        var isUsed: bool
        switch inst.op
        {
        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress, .Jump, .Branch, .Trap,
             .Breakpoint, .Eq, .Ne:
            break

        case .Call, .CallHost, .CallIndirect:
            for i in cast(u32, inst.imm) where code.arguments[inst.b + i] == value
            {
                isUsed = true
            }

        case .Select, .Vector, .Packed, .Each, .AtomicCompare:
            isUsed = inst.a == value or inst.b == value or cast(u32, inst.imm & 0xFFFF_FFFF) == value

        case .Compute, .Device:
            isUsed = true

        default:
            isUsed = inst.a == value or inst.b == value
        }

        if isUsed
        {
            return false
        }
    }

    return true
}

// Returns whether nothing says that a parameter can run after the call or in a task.
private func saysNothing(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, function, param: u32)->bool
{
    let info = ref program.functions[function]
    if effects.callOf(function) != .None or
       program.rareOf(ref info.attributes).foreign != 0 or
       info.kind == .Host or
       info.kind == .Foreign
    {
        return false
    }

    for ref lend in effects.lendsOf(function) where lend.param == param
    {
        return false
    }

    let signature = signatures.of(function)
    for ref clause in signature.clauses where clause.kind == .Keeps
    {
        for ref place in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where place.root == .Param and place.index == param
        {
            return false
        }
    }

    // The code of the function tells it better than the default for a result.
    return signature.result >> Math.min(param, 63) & 1 == 0 or not signature.hasResult and hasCode(program, info)
}
