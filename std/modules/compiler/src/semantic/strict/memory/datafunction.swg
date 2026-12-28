#global internal
#global namespace Semantic

using Core

// Refuses the functions that a constant names when their type does not say what they end or keep: whoever reads the constant calls them
// through this type.
//
// The function that takes an address has its own answer, in [[MemoryChecker.judgeGiven]].
func checkDataFunctions(program: *const Program, signatures: *const StrictSignatures, findings: *Array!{StrictFinding})
    where ends findings
{
    // The module that writes a constant has the answer, and the one that asks for an instance has it for what is in the instance.
    var seen: HashSet!{u64}
    var free: HashSet!{u32}
    for ref known in program.lambdas where known.outer == NoValue
    {
        discard free.add(known.function)
    }

    for ref item in program.dataFunctions where not program.units[item.unit].isLazy or item.isMade
    {
        let function = program.owners[item.target]
        let info     = ref program.functions[function]
        if free.contains(function) or seen.add(cast(u64, item.position) << 32 | item.target) == null
        {
            // The body of a function value written there owes the clause itself.
            continue
        }

        let text = effectOf(signatures.of(function))
        if text.count == 0
        {
            continue
        }

        let unit    = ref program.units[item.unit]
        let start   = item.position - unit.base
        let name    = info.symbol != 0 ? program.names.get(program.symbols[info.symbol].name) : "function"
        var finding = StrictFinding{unit: item.unit, start: start, length: 1, id: .StrictErrMissingClause}
        finding.args[0] = StrictArgument{"sym", String.from(name)}
        finding.args[1] = StrictArgument{"tok", String.from(text)}
        findings.add(#move finding)
    }
}

// Returns the word of a clause that the type of a function cannot say, or nothing.
private func effectOf(signature: *const StrictSignature)->string
{
    for ref clause in signature.clauses where clause.kind == .Keeps or clause.kind == .Ends
    {
        return clause.kind == .Ends ? "ends" : "keeps"
    }

    for ref fact in signature.found where fact.kind != .Result
    {
        return fact.kind == .Ends ? "ends" : fact.kind == .Drops ? "drops" : fact.kind == .Apart ? "apart from" : "keeps"
    }

    return ""
}
