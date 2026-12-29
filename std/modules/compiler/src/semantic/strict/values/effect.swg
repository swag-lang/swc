#global internal
#global namespace Semantic

using Core

// What a body can do of what a signature says that a function never does: see `never` in `docs/design/safety`.
//
// Each call does all that its callee does not deny. The body of a callee is only read when its source alone can call it, or when the
// compiler wrote it. A test that stops the program counts until [[Compiler.GuardProver]] proves it, on the code as it was
// written: the optimizer and the configuration change nothing here.
struct EffectReader
{
    private
    {
        program:    maybe *const Program
        signatures: maybe *const StrictSignatures
        effects:    maybe *const ThreadEffects     // Tells which closures only run during a call
        found:      Array!{FoundEffects}           // Of each function of the module, once it was read
        addresses:  AddressReader
        graph:      FlowGraph
        prover:     GuardProver
        writes:     WriteReader
        memory:     MemoryReader
        callbacks:  CallbackReader
        isPlain:    bool     // The tests that always pass stay, since only what the code writes is asked
    }
}

// Holds what a body can do.
private struct FoundEffects
{
    state:    ResolveState
    effects:  Effects
    captured: Array!{u64}              // Places of the addresses that a closure captured and writes through
    calls:    Array!{KnownCall}        // Its calls whose function value is known
    given:    Array!{GivenClosure}     // The closures that its calls can run
    hasCalls: bool                     // They were looked for
    isOther:  bool                     // It writes something else too
}

// Everything that a clause can deny.
private const AllEffects = Effects.Panics |
                           .Allocates |
                           .Locks |
                           .Waits |
                           .Recurses |
                           .Varies |
                           .Writes |
                           .Disk |
                           .Network |
                           .Process

impl EffectReader
{
    // Prepares the reading of the functions of a program.
    mtd start(function: *const StrictFunction)
        where .program keeps function
        where .signatures keeps function
        where .effects keeps function
        where ends .found
    {
        if .program == function.program and .found.count == function.program.module.functions.count
        {
            return
        }

        .program    = function.program
        .signatures = function.signatures
        .effects    = function.effects
        .found.clear()
        .found.resize(function.program.module.functions.count)
    }

    // Adds a finding for each operation of a function that does what its signature denies.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
    {
        // The checker of the threads knows what takes a lock or waits.
        // Somebody read a trusted function instead of the compiler, and its clauses are believed.
        let stated = (function.signatures.of(function.index).never | statedNever(function, findings)) & ~(Effects.Locks | .Waits)
        let never  = isTrustedWhole(function.info) ? Effects.Zero : stated
        if never == .Zero and function.marks.conditions.count == 0
        {
            return
        }

        .start(function)
        let owner = function.info.target
        var code  = .prove(owner)
        var left: Array!{u32}
        .readConditions(function, ref code, ref left, findings)
        .visitEffects(owner, ref code)
        {
            var wrong = effects & never
            if wrong & .Writes and inst.op == .Call and endsDropped(function, inst.a)
            {
                wrong &= ~Effects.Writes
            }

            if wrong != .Zero
            {
                let given = .effectsAlone(owner, at, inst) & wrong ? String{} : .describeGiven(owner, at, wrong)
                let place = strictPlace(function, at)
                findings.add(StrictFinding{
                    unit: place.unit,
                    start: place.start,
                    length: place.length,
                    id: .StrictErrEffect,
                    args: [{"what", given.isEmpty() ? .describe(owner, at, inst, wrong) : given}, {"value", String.from(nameOfEffect(wrong))}, {}]})
            }
        }

        // The proofs that these need take the place of the one above.
        for index in left
        {
            .reportCondition(function, ref function.marks.conditions[index], findings)
        }
    }

    // Prepares the reading of the functions of a program again, with what their signatures say now. `isPlain` tells that only what
    // they write is asked. Without `effects`, any closure that a call receives can run.
    mtd restart(program: *const Program, signatures: *const StrictSignatures, isPlain: bool, effects: maybe *const ThreadEffects = null)
        where .program keeps program
        where .signatures keeps signatures
        where .effects keeps effects
        where ends .found
    {
        .program    = program
        .signatures = signatures
        .effects    = effects
        .isPlain    = isPlain
        .found.clear()
        .found.resize(program.module.functions.count)
    }

    // Returns whether a function writes what others see.
    mtd canWrite(target: u32)->bool => .readBody(target) & .Writes != .Zero

    // Lists the calls of a function that can write what others see, with what they call, when it is known.
    mtd listWriters(target: u32, result: *Array!{KnownWriter})
        where ends result
    {
        .findCalls(target)
        let code = ref .program!.module.functions[target]
        for ref inst, i in code.code where isCall(inst.op)
        {
            let at     = cast(u32, i)
            let callee = .targetOf(target, at, inst)
            if callee != NoValue and
               .effectsAlone(target, at, inst) & .Writes != .Zero and
               not (.effectsGiven(target, at) & .Writes)
            {
                result.add({at, callee})
            }
        }
    }

    // Counts the tests of a function that nothing proves, when its calls at `quiet` write nothing.
    mtd countTests(target: u32, quiet: [..] const u32)->u32
    {
        var result = 0_u32
        let code   = .prove(target, quiet)
        for block in .graph.order
        {
            result += code.terminatorOf(block).op == .Trap ? 1 : 0
        }

        return result
    }
}

// Holds a call that can write what others see.
struct KnownWriter
{
    at:     u32     // Index of the call
    target: u32     // What it calls
}

private impl EffectReader
{
    // Finds the calls of a function whose function value is known.
    mtd findCalls(target: u32)
    {
        if not .found[target].hasCalls
        {
            var code = .program!.module.functions[target]
            .addresses.read(ref code)
            .addresses.findCalls(.program, ref .found[target].calls)
            .callbacks.read(.program, unwrap .signatures, .effects, target, ref .addresses, ref .found[target].calls, ref .found[target].given)
            .found[target].hasCalls = true
        }
    }

    // Returns the code of a function without the tests that always pass. `graph` is then the one of this code.
    //
    // The calls at `quiet` are taken for calls that write nothing.
    mtd prove(target: u32, quiet: [..] const u32 = [])->IrFunction
    {
        // What a call writes can need the body of its callee, with the same graph.
        var code = .program!.module.functions[target]
        .findCalls(target)
        if .isPlain
        {
            .buildGraph(ref code)
            return code
        }

        var writes: Array!{CallWrite}
        writes.resize(code.code.count)
        for ref inst, at in code.code where isCall(inst.op)
        {
            let index = cast(u32, at)
            let isAll = not Slice.contains(quiet, index) and .effectsOf(target, index, inst) & .Writes != .Zero
            writes[at] = .writesOf(inst, .targetOf(target, index, inst), isAll)
        }

        .buildGraph(ref code)
        .memory.run(ref code, ref .graph, ref writes, .program.marksOf(target).allocators)

        // The blocks stay, and the values are others.
        .graph.forgetValues()
        if .prover.run(ref code, ref .graph)
        {
            .buildGraph(ref code)
        }

        return code
    }

    // Returns the function that a call of the function `owner` runs, or `NoValue`.
    mtd const targetOf(owner, at: u32, inst: *const IrInst)->u32
    {
        for ref call in .found[owner].calls where call.at == at
        {
            return call.target
        }

        return inst.op == .Call ? inst.a : NoValue
    }

    // Returns what a call of the function `target` writes. `isAll` tells that it can write what others see.
    mtd const writesOf(inst: *const IrInst, target: u32, isAll: bool)->CallWrite
    {
        let program = unwrap .program
        if target >= program.owners.count
        {
            // Nothing tells which arguments are places for a result.
            return {isAll: isAll, given: inst.op == .Call ? 0 : Swag.U64.Max}
        }

        let function = program.owners[target]
        var result   = CallWrite{isAll: isAll}
        for i in Math.min(inst.imm, 64)
        {
            let index = cast(u32, i)
            let bit   = 1_u64 << index
            if index == 0 and program.module.functions[target].hasNewResult or takesArgument(program, target, index) or i + 1 == inst.imm and program.functions[function].isFallible
            {
                result.given |= bit
            }
            else if not writesArgument(program, function, index)
            {
                result.lent |= bit
            }
        }

        return result
    }

    // Finds how the blocks of a copy follow each other, once the ones that nothing reaches are gone. The instructions stay in place.
    mtd buildGraph(code: *IrFunction)
    {
        var places:  Array!{u32}
        var pending: Array!{u32}
        for _ in code.blocks.count
        {
            places.add(NoValue)
        }

        places[0] = 0
        pending.add(0)
        while not pending.isEmpty()
        {
            let next = successorsOf(code.terminatorOf(pending.popBack()))
            for i in next.count
            {
                let block = i == 0 ? next.first : next.second
                if places[block] == NoValue
                {
                    places[block] = 0
                    pending.add(block)
                }
            }
        }

        var count = 0_u32
        for ref place, i in places where deref place != NoValue
        {
            code.blocks[count] = code.blocks[i]
            deref place        = count
            count              += 1
        }

        code.blocks.resize(count)
        for i in count
        {
            let last = code.terminatorOf(i)
            if last.op == .Jump or last.op == .Branch
            {
                last.a = places[last.a]
                last.b = last.op == .Branch ? places[last.b] : last.b
            }
        }

        .graph.forgetValues()
        .graph.build(code)
    }

    // Adds to `left` each condition that nothing proves. `code` comes from `prove`.
    mtd readConditions(function: *const StrictFunction, code: *const IrFunction, left: *Array!{u32}, findings: *Array!{StrictFinding})
    {
        for ref mark, i in function.marks.conditions
        {
            // The comparison of a value that holds this one is written by the compiler, which proves nothing.
            if i == 0 and isEquality(function)
            {
                let place = strictPlace(function, mark.at)
                findings.add(StrictFinding{
                    unit: place.unit,
                    start: place.start,
                    length: place.length,
                    id: .StrictErrEqualsCondition,
                    args: [{"value", String.from(textOnLine(function.program, mark.unit, mark.node))}, {}, {}]})
            }

            if mark.isGiven
            {
                .checkGiven(function, mark, findings)
            }

            if .readsAllocator(function, mark)
            {
                let place = strictPlace(function, mark.isGiven ? mark.first : mark.at)
                findings.add(StrictFinding{
                    unit: place.unit,
                    start: place.start,
                    length: place.length,
                    id: .StrictErrUnprovenCondition,
                    args: [{"what", String.from("the state of an allocator")}, {}, {}]})
            }
            else if mark.isGiven
            {
                continue
            }
            else if .isReached(code, mark.at)
            {
                left.add(cast(u32, i))
            }
        }
    }

    // Tells whether an instruction is in a block that something reaches. `code` comes from `prove`.
    mtd const isReached(code: *const IrFunction, at: u32)->bool
    {
        for block in .graph.order
        {
            let range = code.blocks[block]
            if range.first <= at and at < range.first + range.count
            {
                return true
            }
        }

        return false
    }

    // Tells whether something reaches an instruction once the calls at `quiet` write nothing.
    mtd isLeft(target, at: u32, quiet: [..] const u32)->bool
    {
        let code = .prove(target, quiet)
        return .isReached(ref code, at)
    }

    mtd reportCondition(function: *const StrictFunction, mark: *const ConditionMark, findings: *Array!{StrictFinding})
    {
        let program = function.program
        let name    = mark.function == NoValue ? "" : program.names.get(program.symbols[program.functions[mark.function].symbol].name)
        let place   = strictPlace(function, mark.at)
        let writer  = .writerBefore(function.info.target, mark.at)
        findings.add(StrictFinding{
            unit: place.unit,
            start: place.start,
            length: place.length,
            id: .StrictErrUnprovenCondition,
            args: [{"value", String.from(textOnLine(program, mark.unit, mark.node))},
                   {name == "" ? "" : "sym", String.from(name)},
                   {writer == "" ? "" : "what", String.from(writer)}]})
    }

    // Returns the name of a function that a clause would let the condition at `at` be proven, or nothing.
    //
    // Its body is not read: the clause can be false.
    mtd writerBefore(target, at: u32)->string
    {
        const MaxCalls = 64
        let program = unwrap .program
        var calls: Array!{KnownWriter}
        var quiet: Array!{u32}
        .listWriters(target, ref calls)
        for call in calls where call.target < program.owners.count and
                                program.functions[program.owners[call.target]].symbol != 0 and
                                not isReadHere(program, target, call.target)
        {
            quiet.add(call.at)
        }

        if quiet.isEmpty() or quiet.count > MaxCalls or .isLeft(target, at, quiet.toSlice())
        {
            return ""
        }

        for ref item in quiet
        {
            let call = deref item
            deref item = NoValue
            if .isLeft(target, at, quiet.toSlice())
            {
                let inst = ref program.module.functions[target].code[call]
                return program.names.get(program.symbols[program.functions[program.owners[.targetOf(target, call, inst)]].symbol].name)
            }

            deref item = call
        }

        return ""
    }

    // Tells whether a condition reads what an allocator holds.
    mtd const readsAllocator(function: *const StrictFunction, mark: *const ConditionMark)->bool
    {
        for ref state in function.marks.allocators where mark.first <= state.at and state.at <= mark.at
        {
            return true
        }

        return false
    }

    // Refuses a condition that does more than read, in the function that asks for it.
    mtd checkGiven(function: *const StrictFunction, mark: *const ConditionMark, findings: *Array!{StrictFinding})
    {
        let owner = function.info.target
        for at in mark.first until mark.at
        {
            let inst = ref function.code.code[at]
            if isCall(inst.op) and .effectsOf(owner, at, inst) & .Writes
            {
                let place = strictPlace(function, at)
                findings.add(StrictFinding{
                    unit: place.unit,
                    start: place.start,
                    length: place.length,
                    id: .StrictErrUnprovenCondition,
                    args: [{"what", .describe(owner, at, inst, .Writes)}, {}, {}]})
            }
        }
    }

    // Runs `stmt` for each operation of a function that can do something, in the order of the code that `prove` gave.
    #[Swag.Macro]
    mtd visitEffects(target: u32, code: *IrFunction, stmt: #code(at: u32, inst: *const IrInst, effects: Effects, state: WriteState))
    {
        var seen, lent: Array!{WriteState}
        .writes.read(unwrap .program, unwrap .signatures, target, code, ref seen)
        .readCaptures(target, code, ref seen, ref lent)

        // What a call does can read another body, with the same graph.
        var blocks = .graph.order
        blocks.sort()
        let marks = .program!.marksOf(target)
        for index in blocks
        {
            let block = code.blocks[index]
            for at in block.first until block.first + block.count
            {
                let inst = ref code.code[at]
                if inst.op == .Trap and isCondition(ref marks, at)
                {
                    continue
                }

                // A call of what the function received is its caller's, which gave it.
                var effects = .isReceived(target, at) ? Effects.Zero : .effectsAlone(target, at, inst)
                var state   = seen[at]
                switch state
                {
                case .Unknown: break
                case .Own:     effects &= ~Effects.Writes
                case .Captured, .Other: effects |= .Writes
                }

                effects |= Slice.contains(marks.digits, at) ? .Varies : .Zero
                for ref given, i in .found[target].given where given.at == at and given.kind != .Passed
                {
                    var added = .effectsOfGiven(target, given)
                    if lent[i] == .Own
                    {
                        added &= ~Effects.Writes
                    }

                    if added & .Writes
                    {
                        // One that writes for its caller only does not hide another one.
                        let isFirst = not (effects & .Writes)
                        let mine    = lent[i] == .Captured ? WriteState.Captured : .Other
                        state = isFirst ? mine : worst(state == .Unknown ? .Other : state, mine)
                    }

                    effects |= added
                }

                if effects != .Zero
                {
                    #inject(stmt, at = at, inst = inst, effects = effects, state = state)
                }
            }
        }
    }

    // Tells in `seen` who sees what the closures that a function calls write, when they only write what it gave them, and in `lent`
    // the same for each closure that it gives.
    mtd readCaptures(target: u32, code: *const IrFunction, seen, lent: *Array!{WriteState})
    {
        for ref call in .found[target].calls
        {
            let taken = .writes.stateOfTaken(code.code.opIndexPtr(call.at), call.target)
            let state = taken != .Unknown ? taken : .stateOfCaptures(call.target, call.slot, call.captures)
            seen[call.at] = state != .Unknown ? state : seen[call.at]
        }

        for ref given in .found[target].given
        {
            lent.add(given.kind == .Body ? .stateOfCaptures(given.target, given.slot, given.captures) : .Unknown)
        }
    }

    // Tells who sees what the function `body` of a closure writes, when it only writes what it captured by reference. `captures` is the
    // place of what it captured in the variable `slot`.
    mtd stateOfCaptures(body, slot: u32, captures: u64)->WriteState
    {
        let found = ref .found[body]
        if slot == NoValue or found.state != .Done or found.isOther or found.captured.isEmpty()
        {
            return .Unknown
        }

        var state = WriteState.Own
        for offset in found.captured
        {
            var values: Array!{IrValue}
            if not .writes.valuesIn({.Slot, slot, captures + #wrap offset}, ref values)
            {
                state = .Other
            }

            for value in values
            {
                state = worst(state, .writes.stateOf(value))
            }
        }

        return state
    }

    // Tells whether a call runs a closure that the function received, and that only runs during the call.
    mtd const isReceived(target, at: u32)->bool
    {
        for ref given in .found[target].given where given.at == at and given.isCalled
        {
            return true
        }

        return false
    }

    // Returns what the closures that a call receives can do.
    mtd effectsGiven(owner, at: u32)->Effects
    {
        var result: Effects
        for i in .found[owner].given.count
        {
            let given = .found[owner].given[i]
            if given.at == at and not given.isCalled
            {
                result |= .effectsOfGiven(owner, ref given)
            }
        }

        return result
    }

    mtd effectsOfGiven(owner: u32, given: *const GivenClosure)->Effects
    {
        // The circles of calls do not see it.
        return given.kind == .Body ? .effectsOfCall(owner, given.target) | .Recurses : AllEffects
    }

    // Returns what one operation of the function `owner` can do, with the closures that a call runs.
    mtd effectsOf(owner, at: u32, inst: *const IrInst)->Effects => .effectsAlone(owner, at, inst) | (isCall(inst.op) ? .effectsGiven(owner, at) : Effects.Zero)

    // Returns what one operation of the function `owner` can do. A callee does not say what the closures that it receives do.
    mtd effectsAlone(owner, at: u32, inst: *const IrInst)->Effects
    {
        switch inst.op
        {
        case .Trap, .Breakpoint:
            return .Panics

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            return .Varies

        case .CallIndirect:

            // An allocation writes what nobody had before, and a release what nobody has after. The rest is the state of the allocator.
            let marks = .program!.marksOf(owner)
            if marks.requestAt(at)
            {
                return AllEffects & ~Effects.Writes
            }

            for ref mark in marks.methods where mark.at == at
            {
                return AllEffects & ~.signatures!.of(mark.function).never
            }

            // The circles of calls do not see these ones.
            for ref call in .found[owner].calls where call.at == at
            {
                return .effectsOfCall(owner, call.target) | .Recurses
            }

            return AllEffects

        case .CallHost:
            let index = .signatures!.ofHost(inst.a)
            return index == NoValue ? AllEffects : AllEffects & ~.signatures.of(index).never

        case .Call:
            return .effectsOfCall(owner, inst.a)

        default:
            return .Zero
        }
    }

    mtd effectsOfCall(owner, target: u32)->Effects
    {
        // The trap that follows says that the program stops, and these guards are not in a program that is all strict.
        let program = unwrap .program
        if isAdded(program.module.functions[target].name.toString()) or isBorrowGuard(program.module.functions[target].name.toString())
        {
            return .Zero
        }

        let circle = .signatures!.isCircle(owner, target) ? Effects.Recurses : .Zero
        if target == owner and isReadHere(program, owner, target)
        {
            return circle
        }

        if not isReadHere(program, owner, target)
        {
            let never = target < program.owners.count ? .signatures.of(program.owners[target]).never : Effects.Zero
            let left  = AllEffects & ~never | circle
            return target < program.owners.count and leavesForGood(ref program.functions[program.owners[target]]) ? left & ~Effects.Writes : left
        }

        // Functions that call each other need the clauses of one of them.
        let state = .found[target].state
        if state != .Done
        {
            if state == .Running
            {
                return AllEffects
            }

            .found[target].state = .Running
            let effects = .readBody(target)
            .found[target].effects = effects
            .found[target].state   = .Done
        }

        return .found[target].effects | circle
    }

    mtd readBody(target: u32)->Effects
    {
        // The graph and the prover are the ones of the function around, which already has all that it needs of them.
        var result: Effects
        var code   = .prove(target)
        let isBack = .comesBack(ref code)
        .visitEffects(target, ref code)
        {
            result |= effects
            .found[target].isOther = .found[target].isOther or effects & .Writes and state != .Captured
        }

        .found[target].captured = .writes.captured

        // Nobody reads what it writes when nothing runs after it.
        if not isBack
        {
            .found[target].isOther = false
            result                 &= ~Effects.Writes
        }

        return result
    }

    // Returns whether a function can go back to who calls it. `code` comes from `prove`.
    mtd const comesBack(code: *IrFunction)->bool
    {
        for block in .graph.order where code.terminatorOf(block).op == .Return
        {
            return true
        }

        return false
    }

    // Names the closure that makes a call do something, for a message, or returns nothing.
    mtd describeGiven(owner, at: u32, wrong: Effects)->String
    {
        for i in .found[owner].given.count
        {
            let given = .found[owner].given[i]
            if given.at == at and given.kind == .Unknown
            {
                return "function value given to this call"
            }

            if given.at == at and given.kind == .Body and .effectsOfGiven(owner, ref given) & wrong
            {
                return "closure given to this call"
            }
        }

        return {}
    }

    // Names an operation, for a message.
    mtd const describe(owner, at: u32, inst: *const IrInst, wrong: Effects)->String
    {
        let program = unwrap .program
        if wrong == .Varies and Slice.contains(program.marksOf(owner).digits, at)
        {
            return "address used as a number"
        }

        switch inst.op
        {
        case .Trap:
            return Format.toString("test for '%'", trapText(cast #bit (IrTrap, cast(u8, inst.imm))))

        case .Breakpoint:
            return "breakpoint"

        case .CallIndirect:
            return "call through a function value"

        case .Store, .MemCopy, .MemZero, .Vector:
            return "store that the caller can see"

        case .CallHost:
            return Format.toString("call to '%'", program.module.hosts[inst.a].name)

        case .Call:
            let symbol = inst.a < program.owners.count ? program.functions[program.owners[inst.a]].symbol : 0_u32
            if symbol == 0
            {
                return "call to a function without a name"
            }

            return Format.toString(owner == inst.a ? "recursive call to '%'" : "call to '%'", program.names.get(program.symbols[symbol].name))

        default:
            return "atomic operation"
        }
    }
}

// Returns whether the callers of a function read its body in place of its clauses.
private func isReadHere(program: *const Program, owner, target: u32)->bool
{
    // The code of a body with an error is not complete, or is missing.
    if target >= program.owners.count or
       owner >= program.owners.count or
       program.module.functions[target].code.count == 0 or
       program.functions[program.owners[target]].bodyState == .Failed
    {
        return false
    }

    let info = ref program.functions[program.owners[target]]
    switch info.kind
    {
    case .Preset, .Equal, .Fields, .Hook, .View, .Entry: return true
    case .Normal, .Drop: return info.unit == program.functions[program.owners[owner]].unit and hasFoundClauses(program, info)
    default: return false
    }
}

// Returns what the interface says that a method never does, when a function implements one.
//
// The tests that `never panics` proves are only written where the source of the function says it, so that the function repeats it.
private func statedNever(function: *const StrictFunction, findings: *Array!{StrictFinding})->Effects
{
    let method = function.signatures.prototypeOf(function.index)
    if method == NoValue
    {
        return .Zero
    }

    let program = function.program
    let info    = function.info
    let stated  = function.signatures.of(method).never
    if stated & .Panics and not (info.never & .Panics)
    {
        addFinding(findings,
                   function,
                   .StrictErrMissingClause,
                   positionOf(program, info.unit, info.node),
                   {"sym", String.from(program.names.get(program.symbols[info.symbol].name))},
                   {"what", String.from("never panics")})
    }

    return stated & ~Effects.Panics
}

// Returns whether the clauses of a function are what its body does: it says nothing, and only its source can call it.
func hasFoundClauses(program: *const Program, info: *const FunctionInfo)->bool
{
    return info.clauseCount == 0 and
           info.never == .Zero and
           (info.isLambda or info.symbol == 0 or program.symbols[info.symbol].isPrivate)
}

// Returns whether a function is the `opEquals` that compares two values of its type.
private func isEquality(function: *const StrictFunction)->bool
{
    let program = function.program
    let info    = function.info
    if not info.isMethod or
       info.symbol == 0 or
       info.paramCount != 2 or
       program.names.get(program.symbols[info.symbol].name) != "opEquals"
    {
        return false
    }

    let other = program.types.plainOf(program.params[info.firstParam + 1].type)
    return other == program.types.plainOf(info.receiver)
}

// Returns whether a trap is the one of a condition, which its caller has proven or which has its own message.
private func isCondition(marks: *const KeptMarks, at: u32)->bool
{
    for ref mark in marks.conditions where mark.at == at
    {
        return true
    }

    return false
}

// Returns whether the compiler adds the calls of a function of the runtime around what the source does: it stops the program after a
// test that fails, or it frees the texts that the value of a `fail` made.
//
// Which ones it adds depends on the other sources: a program that catches its panics has a message for each kind of test.
private func isAdded(name: string)->bool
{
    for added in ["Swag.__failWith", "Swag.__panic", "Swag.__indexPanic", "Swag.__sliceBoundsPanic", "Swag.__loopCountPanic",
                  "Swag.__stopWithError", "Swag.__messagePlace", "Swag.__messageBlock", "Swag.__closeMessages"] where name == added
    {
        return true
    }

    return false
}

// Returns whether nothing runs after a call of a function: `Swag.NoReturn` says it, and the compiler checks it in each body.
private func leavesForGood(info: *const FunctionInfo)->bool => info.attributes.flags & .NoReturn and not info.isFallible

// Returns whether a call runs the end of a value whose type the function says to drop: its callers add what this end writes.
//
// The storage itself is in a clause `ends`, else the checker of the memory refuses this call.
private func endsDropped(function: *const StrictFunction, target: u32)->bool
{
    let program = function.program
    if target >= program.owners.count or not endsReceiver(program, target)
    {
        return false
    }

    let type = program.types.plainOf(program.functions[program.owners[target]].receiver)
    for ref clause in function.signatures.of(function.index).clauses where clause.kind == .Drops
    {
        if program.types.plainOf(program.clausePlaces[clause.firstPlace].type) == type
        {
            return true
        }
    }

    return false
}

// Returns whether a function of the runtime looks for a borrowed value, which strict code proves.
func isBorrowGuard(name: string)->bool
{
    for guard in ["Swag.__holdValue", "Swag.__leaveHeld", "Swag.__guardHeld", "Swag.__guardFree", "Swag.__guardRelease",
                  "Swag.__openBorrow", "Swag.__closeBorrow", "Swag.__BorrowRecord.opDrop", "Swag.__guardWrite", "Swag.__guardRange", "Swag.__valueBorrowStore", "Swag.__valueBorrowWrite"] where name == guard
    {
        return true
    }

    return false
}
