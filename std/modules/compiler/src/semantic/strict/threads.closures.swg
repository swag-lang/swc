#global internal
#global namespace Semantic

using Core

// The closures that only run during a call.
//
// A closure given to a parameter that the callee neither keeps, nor shows by its result, nor gives to a task runs during the
// call, on the thread of the caller. It has the executor of the caller, and the locks that the caller holds there.
//
// Only a parameter `func||` counts: a plain function owns nothing and shows nothing, so that no clause says who keeps it.

private const ClosureSize  = 72_u64
private const CaptureStart = #sizeof(u64)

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
    place:    ThreadPlace
}

struct ClosureUses
{
    private
    {
        places:  ThreadPlaces
        params:  HashTable!{u64, bool}     // By function and parameter: whether what it receives only runs during the call
        escapes: HashTable!{u32, ClosureEscape}     // By function that does more than its signature says: the instruction
        uses:    Array!{ClosureUse}
        ranges:  HashTable!{u32, {a, b: u32}}     // By function: the closures that it makes
        steps:   Array!{ClosureStep}
        aliases: Array!{ThreadPlace}
    }
}

impl ClosureUses
{
    // Returns whether a closure given to a parameter can only run during the call, on the thread of the caller.
    mtd const runsDuringCall(function, param: u32)->bool
    {
        let known = .params.tryFind(keyOf(function, param))
        return known != null and known.value
    }

    // Returns where a closure is given, when it only runs during calls of the function that makes it, or null.
    mtd const useOf(body: u32)->maybe *const ClosureUse
    {
        for ref use in .uses where use.body == body
        {
            return use
        }

        return null
    }

    // Returns the closures that only run during the calls of a function that [[readUses]] read.
    mtd const madeIn(function: u32)->[..] const ClosureUse
    {
        let known = .ranges.tryFind(function)
        return known == null ? [] : .uses[known.value.a until known.value.b]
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
        for ref info, i in program.functions
        {
            for param in info.paramCount where isClosure(program, info, param)
            {
                let function = cast(u32, i)
                let place    = ThreadPlace{.Value, argumentOf(program, info, param), 0}
                var result   = saysNothing(program, signatures, effects, function, param)
                if result and hasCode(program, info)
                {
                    let escape = .follow(program, signatures, effects, {function, place})
                    let isSaid = program.units[info.unit].isStrict and not signatures.of(function).isInferred
                    result = escape == NoValue
                    if not result and
                       isSaid and
                       signatures.of(function).result >> Math.min(param, 63) & 1 == 0
                    {
                        .escapes.add(function, {escape, param})
                    }
                }

                .params.add(keyOf(function, param), result)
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
        for ref inst, at in code.code where inst.op == .Call
        {
            let callee = program.owners[inst.a]
            let called = ref program.functions[callee]
            for param in called.paramCount where .runsDuringCall(callee, param)
            {
                // The search of the previous one read other functions.
                .places.readClosure(program, code, info, effects.testCalls())
                let place = .places.placeOf(code.arguments[inst.b + argumentOf(program, called, param)])
                let body  = .places.closureAt(program, place)
                if body == NoValue or not program.functions[body].isLambda
                {
                    continue
                }

                var isKnown: bool
                for ref use in .uses where use.body == body
                {
                    use.at  = NoValue
                    isKnown = true
                }

                if not isKnown and
                   .isMadeOnce(program, code, program.functions[body].target, place) and
                   .follow(program, signatures, effects, {function, place}) == NoValue
                {
                    .uses.add({body, function, cast(u32, at), param})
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
        var done:  u64
        var start: u32
        while done < .steps.count
        {
            let step  = .steps[done]
            let count = .steps.count
            let found = .followIn(program, signatures, effects, step)
            if found != NoValue
            {
                return done == 0 ? found : start
            }

            // What the first function does with it is told there.
            start = done == 0 and .steps.count > count ? .firstCall(program, step) : start
            done  += 1
        }

        return NoValue
    }

    // Returns the first instruction of a function that gives the closure of a step to another one.
    mtd const firstCall(program: *const Program, step: ClosureStep)->u32
    {
        let code = ref program.module.functions[program.functions[step.function].target]
        for ref inst, i in code.code where inst.op == .Call or inst.op == .Store
        {
            if inst.op == .Store and .isAlias(.places.placeOf(inst.b))
            {
                return cast(u32, i)
            }

            for k in cast(u32, inst.op == .Call ? inst.imm : 0) where .isAlias(.places.placeOf(code.arguments[inst.b + k]))
            {
                return cast(u32, i)
            }
        }

        return 0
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

    mtd followIn(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, step: ClosureStep)->u32
    {
        let info = ref program.functions[step.function]
        let code = ref program.module.functions[info.target]
        .places.readClosure(program, code, info, effects.testCalls())
        .aliases.clear()
        .aliases.add(step.place)

        // A copy can come before the code that it is for.
        var known: u64
        while known != .aliases.count
        {
            known = .aliases.count
            for ref inst, i in code.code
            {
                if not .isKept(program, signatures, effects, code, inst)
                {
                    return cast(u32, i)
                }
            }
        }

        return NoValue
    }

    // Returns whether an instruction lets nothing else than this call run the closure. Adds where it goes.
    mtd isKept(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, code: *const IrFunction, inst: *const IrInst)->bool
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

                if hasCode(program, info)
                {
                    .add({callee, {.Value, i, 0}})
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
            if target.root != .Slot or target.offset != 0 or inst.imm != ClosureSize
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
            if capture.isAddress and capture.offset == target.offset - CaptureStart
            {
                .addAlias({.Slot, target.index, 0})
                .add({index, {.Capture, cast(u32, capture.offset), 0}})
                return true
            }
        }

        return false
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
        for ref item in .steps where item.function == step.function and item.place.isSame(step.place)
        {
            return
        }

        .steps.add(step)
    }
}

impl ThreadPlaces
{
    // Returns the function of the closure at a place, or `NoValue`.
    mtd const closureAt(program: *const Program, place: ThreadPlace)->u32
    {
        var target = NoValue
        if place.root == .Global
        {
            let known = program.relocationAt(place.offset)
            target = known != null and known.isFunction ? cast(u32, known.target) : NoValue
        }
        else if place.root == .Slot
        {
            target = .functionIn(place)
        }

        return target == NoValue ? NoValue : program.owners[target]
    }
}

private func keyOf(function, param: u32)->u64 => cast(u64, function) << 32 | param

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

// Returns whether nothing says that a parameter can run after the call or in a task.
private func saysNothing(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, function, param: u32)->bool
{
    let info = ref program.functions[function]
    if effects.callOf(function) != .None or
       info.attributes.foreign != 0 or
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
