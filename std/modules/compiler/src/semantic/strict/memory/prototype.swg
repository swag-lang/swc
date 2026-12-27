#global internal
#global namespace Semantic

using Core

// What a method that implements the one of an interface says more than it. The calls through the interface follow the clauses of the
// interface, so that nothing would tell their callers.

impl MemoryChecker
{
    private mtd judgePrototype()
    {
        let method = .signatures!.prototypeOf(.index)
        if method == NoValue
        {
            return
        }

        let info = unwrap .info
        for ref clause in .signatures.of(.index).clauses where not .isClauseSaid(method, clause)
        {
            .reportPrototype(clause.kind == .Ends ? "ends" : clause.kind == .Keeps ? "keeps" : clause.kind == .Drops ? "drops" : clause.kind == .Apart ? "apart from" : clause.isNew ? "result keeps" : "result from")
            return
        }

        // Without a clause, a method says that its result shows its object.
        let own = .signatures.of(.index)
        if own.hasResult
        {
            return
        }

        for i in info.paramCount where own.result & 1_u64 << Math.min(i, 63)
        {
            let place = StrictPlace{root: .Param, index: cast(u32, i)}
            if not .isResultSaid(method, ref place, false)
            {
                .reportPrototype("result from")
                return
            }
        }
    }

    private mtd reportPrototype(clause: string)
    {
        let program = unwrap .program
        let info    = unwrap .info
        let name    = program.names.get(program.symbols[info.symbol].name)
        .reportAt(.StrictErrMissingClause, positionOf(program, info.unit, info.node), {"sym", String.from(name)}, {"tok", String.from(clause)})
    }

    // Returns whether the method of the interface says the memory clause of the one that implements it.
    private mtd isClauseSaid(method: u32, clause: *const Clause)->bool
    {
        let program = unwrap .program
        let info    = unwrap .info
        let places  = rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
        switch clause.kind
        {
        case .Ends, .Drops:
            for ref other in .signatures!.of(method).clauses where other.kind == clause.kind
            {
                let goal  = placeOf(program, ref program.functions[method], ref program.clausePlaces[other.firstPlace])
                let place = placeOf(program, info, places[0])
                if clause.kind == .Drops ? goal.type == place.type : isAround(ref goal, ref place)
                {
                    return true
                }
            }

            return false

        case .Apart:
            for ref written in places where not .isApartSaid(method, ref clause.subject, written.index)
            {
                return false
            }

            return true

        case .Keeps:
            let subject = placeOf(program, info, ref clause.subject)
            for ref written in places
            {
                let place = placeOf(program, info, written)
                if not .isKeptSaid(method, ref subject, ref place)
                {
                    return false
                }
            }

            return true

        case .Result:
            for ref written in places
            {
                let place = placeOf(program, info, written)
                if not .isResultSaid(method, ref place, clause.isNew)
                {
                    return false
                }
            }

            return true

        default:
            return true
        }
    }

    private mtd const isApartSaid(method: u32, subject: *const ClausePlace, param: u32)->bool
    {
        let program = unwrap .program
        let place   = placeOf(program, unwrap .info, subject)
        for ref clause in .signatures!.of(method).clauses where clause.kind == .Apart and namesParam(program, clause, param)
        {
            let goal = placeOf(program, ref program.functions[method], ref clause.subject)
            if isAround(ref goal, ref place)
            {
                return true
            }
        }

        return false
    }

    private mtd isKeptSaid(method: u32, subject, place: *const StrictPlace)->bool
    {
        let program = unwrap .program
        let info    = ref program.functions[method]
        for ref clause in .signatures!.of(method).clauses where clause.kind == .Keeps
        {
            let goal = placeOf(program, info, ref clause.subject)
            if not isAround(ref goal, subject)
            {
                continue
            }

            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let source = placeOf(program, info, written)
                if isAround(ref source, place)
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether a method says that its result shows a place. A new object is not an old one, and `result keeps y` names `y` only.
    private mtd isResultSaid(method: u32, place: *const StrictPlace, isNew: bool)->bool
    {
        let program   = unwrap .program
        let info      = ref program.functions[method]
        let signature = .signatures!.of(method)
        if not signature.hasResult
        {
            return not isNew and
                   place.root == .Param and
                   signature.result & 1_u64 << Math.min(place.index, 63) != 0
        }

        for ref clause in signature.clauses where clause.kind == .Result and clause.isNew == isNew
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let goal = placeOf(program, info, written)
                if isAround(ref goal, place) and (not isNew or goal.count == place.count)
                {
                    return true
                }
            }
        }

        return false
    }
}

// Returns whether a place of the signature of a method has another one of the signature that implements it.
private func isAround(goal, place: *const StrictPlace)->bool =>
    goal.root == place.root and
    goal.index == place.index and
    (goal.root != .Class or goal.type == place.type) and
    goal.count <= place.count and
    startsPlace(goal, place)
