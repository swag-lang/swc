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
        found:      Array!{FoundEffects}     // Of each function of the module, once it was read
        graph:      FlowGraph
        prover:     GuardProver
        writes:     WriteReader
    }
}

// Holds what a body can do.
private struct FoundEffects
{
    state:   ResolveState
    effects: Effects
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
    {
        if .program == function.program and .found.count == function.program.module.functions.count
        {
            return
        }

        .program    = function.program
        .signatures = function.signatures
        .found.clear()
        .found.resize(function.program.module.functions.count)
    }

    // Adds a finding for each operation of a function that does what its signature denies.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
    {
        // The checker of the threads knows what takes a lock or waits.
        let never = function.signatures.of(function.index).never & ~(Effects.Locks | .Waits)
        if never == .Zero
        {
            return
        }

        .start(function)
        let owner = function.info.target
        .visitEffects(owner)
        {
            let wrong = effects & never
            if wrong != .Zero
            {
                let place = strictPlace(function, at)
                findings.add(StrictFinding{
                    unit: place.unit,
                    start: place.start,
                    length: place.length,
                    id: .StrictErrEffect,
                    args: [{"what", .describe(owner, inst)}, {"value", String.from(nameOfEffect(wrong))}, {}]})
            }
        }
    }
}

private impl EffectReader
{
    // Runs `stmt` for each operation of a function that can do something, in the order of the code.
    #[Swag.Macro]
    mtd visitEffects(target: u32, stmt: #code(at: u32, inst: *const IrInst, effects: Effects))
    {
        // The proof writes in its copy.
        var code = .program!.module.functions[target]
        .graph.forgetValues()
        .graph.build(ref code)
        if .prover.run(ref code, ref .graph)
        {
            .graph.forgetValues()
            .graph.build(ref code)
        }

        var isSeen: Array!{bool}
        .writes.read(ref code, ref .program!.marks[target], ref isSeen)

        // What a call does can read another body, with the same graph.
        var blocks = .graph.order
        blocks.sort()
        for index in blocks
        {
            let block = code.blocks[index]
            for at in block.first until block.first + block.count
            {
                let inst    = ref code.code[at]
                let effects = .effectsOf(target, at, inst) | (isSeen[at] ? Effects.Writes : .Zero)
                if effects != .Zero
                {
                    #inject(stmt, at = at, inst = inst, effects = effects)
                }
            }
        }
    }

    // Returns what one operation of the function `owner` can do.
    mtd effectsOf(owner, at: u32, inst: *const IrInst)->Effects
    {
        switch inst.op
        {
        case .Trap, .Breakpoint:
            return .Panics

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            return .Varies

        case .CallIndirect:

            // An allocation writes what nobody had before.
            let marks   = ref .program!.marks[owner]
            let request = marks.requestAt(at)
            if request and request.kind == .Make
            {
                return AllEffects & ~Effects.Writes
            }

            for ref mark in marks.methods where mark.at == at
            {
                return AllEffects & ~.signatures!.of(mark.function).never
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
        if isPanic(program.module.functions[target].name.toString()) or isBorrowGuard(program.module.functions[target].name.toString())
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
            return AllEffects & ~never | circle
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
            .found[target] = {.Done, effects}
        }

        return .found[target].effects | circle
    }

    mtd readBody(target: u32)->Effects
    {
        // The graph and the prover are the ones of the function around, which already has all that it needs of them.
        var result: Effects
        .visitEffects(target)
        {
            result |= effects
        }

        return result
    }

    // Names an operation, for a message.
    mtd const describe(owner: u32, inst: *const IrInst)->String
    {
        let program = unwrap .program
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
    if target >= program.owners.count or owner >= program.owners.count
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

// Returns whether the clauses of a function are what its body does: it says nothing, and only its source can call it.
func hasFoundClauses(program: *const Program, info: *const FunctionInfo)->bool
{
    return info.clauseCount == 0 and
           info.never == .Zero and
           (info.isLambda or info.symbol == 0 or program.symbols[info.symbol].isPrivate)
}

private func isPanic(name: string)->bool
{
    return name == "Swag.__failWith" or name == "Swag.__panic"
}

// Returns whether a function of the runtime looks for a borrowed value, which strict code proves.
private func isBorrowGuard(name: string)->bool
{
    for guard in ["Swag.__holdValue", "Swag.__leaveHeld", "Swag.__guardHeld", "Swag.__guardFree", "Swag.__guardRelease",
                  "Swag.__openBorrow", "Swag.__closeBorrow", "Swag.__guardWrite", "Swag.__guardRange", "Swag.__valueBorrowWrite"] where name == guard
    {
        return true
    }

    return false
}
