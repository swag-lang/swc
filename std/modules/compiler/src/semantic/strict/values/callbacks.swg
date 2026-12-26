#global internal
#global namespace Semantic

using Core

// Finds the closures that the calls of a function can run, for `never`: see the calls in `docs/design/safety`.
//
// A function that calls the closure of a parameter promises for itself only, when this closure only runs during the call. The one that
// gives the closure adds what it does.
struct CallbackReader
{
    private places: ThreadPlaces
}

// Tells what a function gives to a parameter `func||`.
enum GivenKind: u8
{
    Unknown     // Any function value
    Body        // Function `target` of the module
    Passed      // What the function received itself: its caller adds what this closure does
}

// Holds a closure that a call can run, or a call of a closure that the function received.
struct GivenClosure
{
    kind:     GivenKind
    at:       u32      // The call
    target:   u32      // Function of the module
    isCalled: bool     // The call runs the closure itself
    slot:     u32      // Variable that holds the closure, or `NoValue`
    captures: u64      // Place in it of what it captured
}

private const CaptureStart = #sizeof(u64)

impl CallbackReader
{
    // Adds to `result` the closures of the function `target` of the module, whose addresses `addresses` read. `calls` are its calls through
    // a function value that is known.
    //
    // Without `effects`, nothing tells how long a callee keeps what it receives: it can run it.
    mtd read(program: *const Program,
             signatures: *const StrictSignatures,
             effects: maybe *const ThreadEffects,
             target: u32,
             addresses: *const AddressReader,
             calls: *const Array!{KnownCall},
             result: *Array!{GivenClosure})
        where ends result
    {
        if target >= program.owners.count
        {
            return
        }

        let owner = program.owners[target]
        let code  = ref program.module.functions[target]
        .places.readClosure(program, code, ref program.functions[owner], effects != null ? effects.testCalls() : [])
        for ref inst, i in code.code where isCall(inst.op)
        {
            let at     = cast(u32, i)
            var isKnown: bool
            var callee = calleeOf(program, signatures, target, at, inst, calls, ref isKnown)
            if inst.op == .CallIndirect and callee == NoValue
            {
                let param = effects != null ? effects.callbackCalled(program, owner, ref .places, inst) : NoValue
                if param != NoValue and not receivesClosure(program, owner, param)
                {
                    result.add({.Passed, at, NoValue, true, NoValue, 0})
                }
            }

            if callee == NoValue
            {
                continue
            }

            // Another function can stand for a method, with more parameters that it only calls.
            let info = ref program.functions[callee]
            for param in info.paramCount where program.types.kindOf(program.params[info.firstParam + param].type) == .Closure
            {
                if effects != null and isKnown and not effects.runsDuringCall(callee, param)
                {
                    continue
                }

                let value = .places.argumentOf(inst, argumentOf(program, info, param))
                result.add(.givenBy(program, effects, owner, at, value, addresses))
            }
        }

        .places.forget()
    }

    // Returns what the call at `at` gives with the argument `value`.
    private mtd givenBy(program: *const Program, effects: maybe *const ThreadEffects, owner, at: u32, value: IrValue, addresses: *const AddressReader)->GivenClosure
    {
        if value == NoValue
        {
            return {.Unknown, at, NoValue, false, NoValue, 0}
        }

        let place = .places.placeOf(value)
        if effects != null and effects.callbackAt(program, owner, place) != NoValue
        {
            return {.Passed, at, NoValue, false, NoValue, 0}
        }

        let body = effects != null ? effects.closureAt(program, ref .places, place) : NoValue
        if body == NoValue
        {
            return {.Unknown, at, NoValue, false, NoValue, 0}
        }

        // Both readers have to agree on the variable, to look for what the closure captured.
        let target = program.functions[body].target
        let shown  = addresses.placeOf(value)
        let isHere = shown.root == .Slot and addresses.functionIn(program, shown, at) == target
        return {.Body, at, target, false, isHere ? shown.index : NoValue, shown.offset + #wrap CaptureStart}
    }
}

// Returns the function whose signature a call follows, or `NoValue`. `isKnown` tells that no other one can run in its place.
private func calleeOf(program: *const Program, signatures: *const StrictSignatures, owner, at: u32, inst: *const IrInst, calls: *const Array!{KnownCall}, isKnown: *bool)->u32
{
    deref isKnown = false
    if inst.op == .CallHost
    {
        return signatures.ofHost(inst.a)
    }

    for ref mark in program.marksOf(owner).methods where mark.at == at
    {
        return mark.function
    }

    deref isKnown = true
    var target = inst.op == .Call ? inst.a : NoValue
    for ref call in calls where call.at == at
    {
        target = call.target
    }

    return target < program.owners.count ? program.owners[target] : NoValue
}

// Tells whether the closure of a parameter receives closures itself. Nothing says who adds what these do.
private func receivesClosure(program: *const Program, function, param: u32)->bool
{
    let types = ref program.types
    let type  = types.plainOf(program.params[program.functions[function].firstParam + param].type)
    for i in types.get(type).count where types.kindOf(types.paramOf(type, i)) == .Closure
    {
        return true
    }

    return false
}
