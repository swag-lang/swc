#global internal
#global namespace Semantic

using Core

// Refuses the global variables that every task can write: one that changes is atomic, guarded, or `tls`.
//
// This is a fact of the module and not of one function, so that it is read once for all, in the functions that name such a
// variable. What `#init` writes before any task starts is right.

// Adds a mistake for each global variable of a strict source that some code can write.
func checkGlobals(program: *const Program, signatures: *const StrictSignatures, effects: *const ThreadEffects, findings: *Array!{StrictFinding})
    where ends findings
{
    // No task owes what a variable of the program has.
    for ref symbol, i in program.symbols where effects.hasPromises() and
                                               symbol.kind == .Global and
                                               symbol.state == .Done and
                                               program.units[symbol.unit].isStrict and
                                               hasGiver(program, symbol.type)
    {
        addAt(program, cast(u32, i), .StrictErrNotSendable, "param", findings)
    }

    var waiting: Array!{bool}
    var isAny = false
    waiting.resize(program.symbols.count)
    for ref symbol, i in program.symbols where symbol.kind == .Global and
                                               symbol.state == .Done and
                                               symbol.value.type != Native.Invalid and
                                               symbol.value.count == 0 and
                                               symbol.value.flags & .Mutable != .Zero and
                                               program.units[symbol.unit].isStrict and
                                               effects.levels.guardOf(program, symbol.attributes.uses) == 0 and
                                               effects.executors.boundOf(program, symbol.attributes.uses) == 0 and
                                               not effects.isShareable(program, symbol.type) and
                                               not hasGiver(program, symbol.type)
    {
        waiting[i] = true
        isAny      = true
    }

    if not isAny
    {
        return
    }

    var origins: ThreadOrigins
    for ref info, i in program.functions where info.bodyState == .Done and
                                               info.target < program.module.functions.count and
                                               runsWithOthers(info.kind)
    {
        let code = ref program.module.functions[info.target]
        if not effects.canNameGlobal(cast(u32, i)) or not namesOne(effects, code, ref waiting)
        {
            continue
        }

        origins.read(code, info, effects.testCalls())
        for ref inst in code.code
        {
            readWrites(program, signatures, effects, ref origins, inst, code, info, ref waiting, findings)
        }
    }
}

// Returns whether other tasks can run at the same time as a function of this kind.
private func runsWithOthers(kind: FunctionKind)->bool
{
    return kind != .Init and
           kind != .PreMain and
           kind != .Drop and
           kind != .End
}

// Returns whether the code names a variable that is not judged yet.
private func namesOne(effects: *const ThreadEffects, code: *const IrFunction, waiting: *const Array!{bool})->bool
{
    for ref inst in code.code where inst.op == .GlobalAddress and inst.detail != 1
    {
        let known = effects.globalAt(inst.imm)
        if known and waiting[known.symbol]
        {
            return true
        }
    }

    return false
}

// Judges the variables that an instruction can write, or whose address it leaves to something else.
private func readWrites(program: *const Program,
                        signatures: *const StrictSignatures,
                        effects: *const ThreadEffects,
                        origins: *ThreadOrigins,
                        inst: *const IrInst,
                        code: *const IrFunction,
                        info: *const FunctionInfo,
                        waiting: *Array!{bool},
                        findings: *Array!{StrictFinding})
{
    var found: Array!{ThreadOrigin}
    switch inst.op
    {
    case .Store:
        origins.find(program, signatures, inst.a, ref found)
        origins.find(program, signatures, inst.b, ref found)

    case .MemCopy, .MemZero, .Vector, .AtomicStore, .AtomicAdd, .AtomicAnd,
         .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
        origins.find(program, signatures, inst.a, ref found)

    case .Return where inst.type == .I64 and canWrite(program, info.returnType):
        origins.find(program, signatures, inst.a, ref found)

    case .CallHost, .CallIndirect:
        for i in cast(u32, inst.imm)
        {
            origins.find(program, signatures, code.arguments[inst.b + i], ref found)
        }

    case .Call:
        for i in cast(u32, inst.imm) where writesArgument(program, program.owners[inst.a], i)
        {
            origins.find(program, signatures, code.arguments[inst.b + i], ref found)
        }

    default:
        break
    }

    for ref origin in found where origin.root == .Global
    {
        let known = effects.globalAt(origin.offset)
        if known == null or not waiting[known.symbol]
        {
            continue
        }

        waiting[known.symbol] = false
        addAt(program, known.symbol, .StrictErrUnguardedStorage, "type", findings)
    }
}

// Adds a mistake about a variable, at its declaration.
private func addAt(program: *const Program, variable: SymbolId, id: DiagnosticId, name: string, findings: *Array!{StrictFinding})
    where ends findings
{
    let symbol = ref program.symbols[variable]
    let tokens = ref program.units[symbol.unit].syntax.tokens
    var item   = StrictFinding{
        unit: symbol.unit,
        start: tokens.items[symbol.token].start,
        length: tokens.lengthOf(symbol.token),
        id: id}
    item.args[0] = StrictArgument{name, String.from(program.names.get(symbol.name))}
    findings.add(#move item)
}
