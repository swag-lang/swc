#global internal
#global namespace Semantic

using Core

// Finds the functions that lack `never writes`, for `fix --clauses`.
//
// Each one writes nothing that others see, and because it does not say it, a caller forgets what proves one of its own tests. The
// functions that this one calls need the clause too, since a strict source reads the clauses only. All the functions are first
// taken to write nothing, then the ones that do are taken out until none is left: the checker, which sees one function at a time,
// has the last word.
struct WritesProposal
{
    program: *Program

    private
    {
        signatures: StrictSignatures
        threads:    ThreadEffects     // Tells which closures only run during a call
        reader:     EffectReader
        quiet:      Array!{bool}     // Functions of the module that write nothing once the clauses are there
        lacking:    HashTable!{u64, bool}     // Declarations that can receive the clause, and whether they keep it
        isVisited:  Array!{bool}     // Functions of the module whose calls were looked at
    }

    needed: Array!{u32}     // Functions of the program to write the clause for, which can be instances of one declaration
}

// Returns a number for the declaration of a function, the same for all its instances.
func declarationKey(info: *const FunctionInfo)->u64 => cast(u64, info.unit) << 32 | info.node

impl WritesProposal
{
    // Reads the functions of the program.
    mtd run()
    {
        .signatures.read(.program)
        var ours: Array!{u32}
        for i in cast(u32, .program.functions.count) where .isOurs(i)
        {
            ours.add(i)
        }

        .threads.read(.program, ref .signatures, ref ours)
        .quiet.resize(.program.module.functions.count)
        .isVisited.resize(.program.module.functions.count)
        .findCandidates()
        .findQuiet()
        .setPromises(false)
        .reader.restart(.program, ref .signatures, false, ref .threads)
        for i in cast(u32, .program.functions.count) where .isOurs(i) and .program.functions[i].kind != .Test
        {
            .readCaller(.program.functions[i].target)
        }
    }
}

private impl WritesProposal
{
    // Tells whether a function has code that comes from a source of the module.
    mtd const isOurs(index: u32)->bool
    {
        let program = .program
        let info    = ref program.functions[index]
        return info.bodyState == .Done and
               program.rareOf(ref info.attributes).foreign == 0 and
               info.node != 0 and
               info.target < program.owners.count and
               program.owners[info.target] == index and
               not program.units[info.unit].isLazy and
               not program.units[info.unit].isOwn
    }

    // Tells whether a function can receive the clause.
    mtd const isCandidate(index: u32)->bool
    {
        const Expanded = AttributeFlags.Macro | .Mixin
        let info = ref .program.functions[index]
        return .isOurs(index) and
               (info.kind == .Normal or info.kind == .Drop) and
               not info.isLambda and
               info.symbol != 0 and
               not (info.never & .Writes) and
               not (info.attributes.flags & Expanded) and
               not hasFoundClauses(.program, info)
    }

    mtd findCandidates()
    {
        for i in cast(u32, .program.functions.count) where .isCandidate(i)
        {
            // A caller through an interface only sees what the interface says.
            let container = .program.functions[i].container
            let isMethod  = .program.symbols[container].kind == .Implementation and knownInterfaceMethod(.program, i) != NoValue
            let key       = declarationKey(ref .program.functions[i])
            if isMethod
            {
                .lacking[key] = false
            }
            else if not .lacking.contains(key)
            {
                .lacking[key] = true
            }
        }
    }

    // Tells whether an instance ends values that write, which its clause leaves to its callers.
    mtd endsLoudly(index: u32)->bool
    {
        for ref clause in .signatures.of(index).clauses where clause.kind == .Drops
        {
            if not (endOf(.program, .program.clausePlaces[clause.firstPlace].type).never & Effects.Writes)
            {
                return true
            }
        }

        return false
    }

    // Gives the clause to the functions that keep it, or takes it back.
    mtd setPromises(isGiven: bool)
    {
        for i in cast(u32, .program.functions.count) where .isCandidate(i)
        {
            let item = .signatures.change(i)
            item.never &= ~Effects.Writes
            if isGiven and .keeps(i) and not .endsLoudly(i)
            {
                item.never |= .Writes
            }
        }
    }

    mtd const keeps(index: u32)->bool
    {
        let known = .lacking.tryFind(declarationKey(ref .program.functions[index]))
        return known != null and known.value
    }

    // Takes out the functions that write, until the others are right together.
    mtd findQuiet()
    {
        var isDone: bool
        while not isDone
        {
            isDone = true
            .setPromises(true)
            .reader.restart(.program, ref .signatures, true, ref .threads)
            for i in cast(u32, .program.functions.count) where .isOurs(i)
            {
                let info = ref .program.functions[i]
                .quiet[info.target] = not .reader.canWrite(info.target)
                if not .quiet[info.target] and .isCandidate(i) and .keeps(i) and not .endsLoudly(i)
                {
                    .lacking[declarationKey(info)] = false
                    isDone = false
                }
            }
        }
    }

    // Lists the calls to functions that write nothing and do not say it.
    mtd listLacking(target: u32)->Array!{KnownWriter}
    {
        var calls, result: Array!{KnownWriter}
        .reader.listWriters(target, ref calls)
        for call in calls where call.target < .quiet.count and .quiet[call.target]
        {
            result.add(call)
        }

        return result
    }

    // Finds the callees whose clause proves a test of a function.
    mtd readCaller(target: u32)
    {
        let calls = .listLacking(target)
        if calls.isEmpty()
        {
            return
        }

        var all: Array!{u32}
        for call in calls
        {
            all.add(call.at)
        }

        let most  = .reader.countTests(target, [])
        let least = most == 0 ? 0 : .reader.countTests(target, all.toSlice())
        if least == most
        {
            return
        }

        for call, i in calls where not .isVisited[call.target]
        {
            var isFirst = true
            var others: Array!{u32}
            for other, j in calls
            {
                isFirst = isFirst and (j >= i or other.target != call.target)
                if other.target != call.target
                {
                    others.add(other.at)
                }
            }

            if isFirst and .reader.countTests(target, others.toSlice()) > least
            {
                .ask(call.target)
            }
        }
    }

    // Asks for the clause of a function, and of what it calls.
    mtd ask(target: u32)
    {
        var pending: Array!{u32}
        pending.add(target)
        while not pending.isEmpty()
        {
            let next = pending.popBack()
            if .isVisited[next]
            {
                continue
            }

            .isVisited[next] = true
            let index = .program.owners[next]
            if .isCandidate(index) and .keeps(index)
            {
                .needed.add(index)
            }

            let calls = .listLacking(next)
            for call in calls
            {
                pending.add(call.target)
            }
        }
    }
}
