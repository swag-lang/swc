#global internal
#global namespace Semantic

using Core

// Chooses the function that fits a call best among those of a name.

// Returns whether the runtime copies an error here, which the errors of this compiler need help for.
private func isCopyOfError(body: *Body, function: SymbolId, site: *CallSite)->bool
{
    let program = body.program
    return not program.hasRuntime and
           site.arguments.count == 1 and
           program.units[program.symbols[function].unit].isOwn and
           program.names.get(program.symbols[function].name) == "__copyErrRecord" and
           program.symbols[program.find(runtimeScope(program), program.names.intern("__recordOfError"))].unit != body.unit
}

// Takes an array without a value yet as filled by the call when every function receives it as a slice to write in.
private func assignFilled(body: *Body, argument: *const CallArgument, index: u64, functions: [..] const u32)
{
    let program = body.program
    if not isUnfilled(body, argument)
    {
        return
    }

    for function in functions
    {
        let info = deref program.function(function)
        let type = index < info.paramCount ? program.params[info.firstParam + index].type : Native.Invalid
        if body.kindOf(type) != .Slice or program.types.get(type).flags & .Const
        {
            return
        }
    }

    if functions.count != 0
    {
        markAssigned(body, pathOf(body, argument.node))
    }
}

// Calls the function that fits a call best among those that start at `first`, or that come after them.
//
// `isWhole` asks to look at each of them, even when they are many.
func callFunctions(body: *Body, first, second: SymbolId, site: *CallSite, isWhole = false)->Operand
{
    let program = body.program
    if not program.hasRuntime and
       site.arguments.count == 1 and
       program.units[program.symbols[first].unit].isOwn and
       program.names.get(program.symbols[first].name) == "__setOwnedErrRecord"
    {
        return failWithRecord(body, site.arguments[0].node, site.node)
    }

    if isCopyOfError(body, first, site)
    {
        return callLibrary(body, "__recordOfError", [evaluateValue(body, site.arguments[0].node)], site.node)
    }

    if program.function(program.symbols[first].index).slot != 0 and not site.hasReceiver
    {
        // The methods of an interface have no name for the object they are called on.
        let name = program.names.get(program.symbols[first].name)
        if body.tree().kindOf(site.calleeNode) == .Identifier
        {
            return body.reject(.SemaErrUnknownSymbol, site.calleeNode, {"sym", name})
        }

        return site.arguments.count == 0
               ? body.unsupported(site.node, "a method of an interface without its object")
               : body.reject(.SemaErrTooManyArguments, site.arguments[0].node, {"sym", name}, {"what", countText(0)}, {"value", Format.toString("%", site.arguments.count)})
    }

    // A function called on a type rather than on a value does not get a receiver.
    var candidates = program.takeList()
    var fitting    = program.takeList()
    var order      = program.takeList()
    defer
    {
        program.giveList(#move candidates)
        program.giveList(#move fitting)
        program.giveList(#move order)
    }

    let place   = program.symbols[program.symbols[first].parent].kind
    let isOwned = place == .Struct or place == .Enum or place == .Implementation or place == .Interface
    let isNear  = not isWhole and chooseNearest(body, first, site, ref candidates)
    var symbol  = isNear ? 0_u32 : first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and (isReachable(program, body.unit, symbol) or isOwned and isInsideType(body, item.parent))
        {
            // Arguments between braces are for a generic function.
            if site.explicit == null and site.lender == 0 or program.function(item.index).generic != 0
            {
                resolveSignature(program, item.index)
                candidates.add(item.index)

                // Choosing between overloads needs the types of all of them.
                let info    = program.function(item.index)
                let isAlone = symbol == first and item.next == 0
                if info.isInferred and
                   info.bodyState == .Running and
                   not isAlone and
                   info.returnType == Native.Invalid
                {
                    discard returnTypeOf(body, item.index, site.node)
                    return Operand.error()
                }
            }
        }

        symbol = item.next
    }

    if candidates.count == 0 and (site.explicit != null or site.lender != 0)
    {
        return body.unsupported(site.calleeNode, "generic arguments for a function without generic parameters")
    }

    if not markCode(body, site, candidates.toSlice())
    {
        return Operand.error()
    }

    for index in candidates where not site.hasReceiver or takesReceiver(program, index, site)
    {
        if matchArguments(body, site, index, ref order)
        {
            fitting.add(index)
        }
    }

    // A leading dot writes no value: it can name a function of the type that takes no receiver.
    if site.hasReceiver and
       fitting.count == 0 and
       body.tree().kindOf(site.calleeNode) == .AutoMemberAccessExpr
    {
        let receiver = site.arguments[0]
        var takes    = false
        var members: Array!{u32}
        for index in candidates
        {
            if takesReceiver(program, index, site)
            {
                takes = true
            }
            else
            {
                members.add(index)
            }
        }

        if not members.isEmpty()
        {
            site.arguments.removeAtOrdered(0)
            site.hasReceiver = false
            for index in members
            {
                if matchArguments(body, site, index, ref order)
                {
                    fitting.add(index)
                }
            }

            if takes and fitting.count == 0
            {
                site.arguments.insertAt(0, receiver)
                site.hasReceiver = true
            }
        }
    }

    for ref argument, i in site.arguments
    {
        assignFilled(body, argument, i, candidates.toSlice())
    }

    let hasGenerics = narrowFitting(body, site, ref fitting, second != 0)
    if hasGenerics and evaluateArguments(body, site) == false
    {
        return Operand.error()
    }

    let isNamed = body.tree().kindOf(site.calleeNode) == .Identifier
    let isPart  = site.hasReceiver and fitting.count == 0
    var next    = second == 0 and (isNamed or isPart) ? findNextFunctions(body, program.symbols[first].name, first) : second
    if next != 0 and evaluateArguments(body, site) and not hasAccepted(body, site, fitting.toSlice())
    {
        // Those of the scopes that lend their names, then of those around, come after. The first ones are named
        // in the error when none can take the call.
        while next != second and next != 0 and not canTake(body, site, next)
        {
            next = findNextFunctions(body, program.symbols[first].name, next)
        }

        if next != 0
        {
            return callFurther(body, site, first, second, next)
        }
    }

    if next != 0 and fitting.count != 0 and suitsBetter(body, site, next, fitting.toSlice())
    {
        return callFurther(body, site, first, second, next)
    }

    // A value written before the dot is never dropped.
    if site.hasReceiver and
       fitting.count == 0 and
       not hasReceiverParam(body, candidates.toSlice(), site)
    {
        return body.reject(.SemaErrNoReceiver, site.calleeNode, {"sym", program.names.get(program.symbols[first].name)})
    }

    // One function that has the right parameters is the one, unless its name is known to have others.
    let name     = program.symbols[first].name
    let isSingle = not isNear and candidates.count == 1 and fitting.count == 1 and not isSharedName(program, name)
    if second == 0 and
       isNamed and
       not isSingle and
       evaluateArguments(body, site) and
       not hasAccepted(body, site, fitting.toSlice())
    {
        let last = findRuntimeFunctions(body, name, first)
        if last != 0 and canTake(body, site, last)
        {
            return callFunctions(body, last, 0, site)
        }
    }

    if not isNear and candidates.count == 1
    {
        return callFunction(body, fitting.count == 1 ? fitting[0] : candidates[0], site)
    }

    if fitting.count == 1
    {
        if isNear and not takesAsGiven(body, site, fitting[0])
        {
            return callFunctions(body, first, second, site, true)
        }

        site.fillsLanes = true
        return takesArguments(body, site, fitting[0])
               ? callFunction(body, fitting[0], site)
               : rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    if fitting.count == 0
    {
        for ref argument in site.arguments where argument.node != 0
        {
            discard evaluateQuietly(body, argument.node)
        }

        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    // The arguments that have a type of their own choose the function.
    if not evaluateArguments(body, site)
    {
        return Operand.error()
    }

    for ref argument in site.arguments where not argument.isEvaluated and argument.node != 0
    {
        let node = insideParens(body.tree(), argument.node)
        if body.tree().kindOf(node) == .ArrayLiteral
        {
            // The first element names the type, unless a parameter does, and none is chosen yet.
            let children = body.tree().childList(node, Slot.ArrayLiteral.Children)
            if children.count != 0 and body.tree().kindOf(children[0]) == .AutoMemberAccessExpr
            {
                return body.reject(.SemaErrCannotComputeAutoScope, children[0])
            }

            argument.element   = elementOfLiteral(body, node, ref argument.least)
            argument.isLiteral = argument.element.isValue()
        }
    }

    var accepted = program.takeList()
    defer program.giveList(#move accepted)
    for index in fitting where acceptsArguments(body, site, index)
    {
        accepted.add(index)
    }

    // The one that no other fits better. Two that nothing tells apart can both be worse than a third one.
    var best      = accepted.count != 0 ? accepted[0] : NoValue
    var choices: Array!{SymbolId}     // The functions that no other one beats
    var unbeaten  = 0_u32
    var strongest = NoValue
    var isOwnBest = false
    var isRanked  = accepted.count > 1 and hasRanks(body, site)
    var ranks:   Array!{u64}
    var highest   = 0_u64
    for index in accepted where isRanked
    {
        ranks.add(rankOf(body, site, index, ref order))
        highest  = Math.max(highest, ranks.back())
        isRanked = highest != NoRank
    }

    for index, i in accepted
    {
        // What fits better than one function often does than the next ones.
        var isBeaten = not isRanked and strongest != NoValue and compareFunctions(body, site, strongest, index) > 0
        if isRanked
        {
            // The highest rank is never beaten, but it does not beat all the lower ones.
            for other in ranks where ranks[i] < highest and outranks(other, ranks[i])
            {
                isBeaten = true
                break
            }
        }
        else if not isBeaten
        {
            for other, j in accepted where i != j
            {
                if compareFunctions(body, site, other, index) > 0
                {
                    isBeaten  = true
                    strongest = other
                    break
                }
            }
        }

        if not isBeaten
        {
            // What the source keeps for itself comes before what the others declare.
            let symbol = ref program.symbols[program.function(index).symbol]
            let isOwn  = symbol.isPrivate and symbol.unit == body.unit
            if isOwn and not isOwnBest
            {
                isOwnBest = true
                unbeaten  = 0
                choices.clear()
            }

            if isOwn == isOwnBest
            {
                best     = index
                unbeaten += 1
                choices.add(program.function(index).symbol)
            }
        }
    }

    if best == NoValue and not site.fillsLanes and hasVector(body, site)
    {
        site.fillsLanes = true
        return callFunctions(body, first, second, site, true)
    }

    if best == NoValue
    {
        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    if isNear and (unbeaten != 1 or copiesUnique(body, site, best) or not takesAsGiven(body, site, best))
    {
        // Every function has a part in what is said then.
        return callFunctions(body, first, second, site, true)
    }

    if unbeaten != 1
    {
        // The function that the source keeps for itself comes before one of the module that takes the same.
        best = ownedBy(program, body.unit, accepted.toSlice())
    }

    if best == NoValue
    {
        return rejectAmbiguous(body, site.calleeNode, program.symbols[first].name, choices.toSlice())
    }

    if copiesUnique(body, site, best)
    {
        // The form that copies does not exist for this type.
        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    return callFunction(body, best, site)
}

private func hasVector(body: *Body, site: *const CallSite)->bool
{
    for ref argument in site.arguments where argument.isEvaluated and argument.value.isValue() and isVector(body.program, argument.value.type)
    {
        return true
    }

    return false
}

// Returns whether no function can take an argument after the first one more directly than `function` does.
// [[chooseNearest]] keeps of a large set the functions that suit the first argument, which leaves out none that
// takes this one better.
private func takesAsGiven(body: *Body, site: *CallSite, function: u32)->bool
{
    let start = site.hasReceiver ? 2_u64 : 1_u64
    if site.arguments.count <= start
    {
        return true
    }

    if not evaluateArguments(body, site)
    {
        return true
    }

    var order = body.program.takeList()
    defer body.program.giveList(#move order)
    discard matchArguments(body, site, function, ref order)
    for i in start until site.arguments.count
    {
        // Nothing is written with the type of a literal, so one that goes where it is taken fits at its best.
        let given = body.kindOf(site.arguments[i].value.type)
        let best  = site.arguments[i].isEvaluated and TypeTable.isLiteral(given) ? AskedFit : ExactFit
        if fitOf(body, ref site.arguments[i], paramFor(body, function, ref order, i)) < best
        {
            return false
        }
    }

    return true
}

// Returns the only one of the functions that is private to a source, or `NoValue`.
private func ownedBy(program: *const Program, unit: u32, functions: [..] const u32)->u32
{
    var result = NoValue
    for index in functions
    {
        let info   = ref program.functions[index]
        let symbol = ref program.symbols[info.symbol]
        if not symbol.isPrivate or symbol.unit != unit
        {
            continue
        }

        if result != NoValue
        {
            return NoValue
        }

        result = index
    }

    return result
}

// Replaces the generic functions by the instance that the call asks for, and removes those that
// refuse it. Returns whether one of them is generic or has constraints.
//
// A function that is alone is left as it is, unless `hasOthers` tells that another scope lends some:
// calling it tells what is wrong.
private func narrowFitting(body: *Body, site: *CallSite, fitting: *Array!{u32}, hasOthers: bool)->bool
{
    let program = body.program
    var isOpen  = false
    for index in deref fitting
    {
        isOpen = isOpen or program.function(index).generic != 0 or program.function(index).hasConstraints
    }

    if not isOpen or fitting.count < 2 and not hasOthers or not evaluateArguments(body, site)
    {
        return isOpen
    }

    var kept: Array!{u32}
    for index in deref fitting
    {
        let tried    = beginAttempt(program)
        let instance = specializeFor(body, index, site)
        endAttempt(program, tried)
        if instance != NoValue
        {
            kept.add(instance)
        }
        else
        {
            site.rejected.add({index, program.lastHushed})
        }
    }

    deref fitting = kept
    return true
}

// Returns the function that a call reaches in `function`, which is another one when it is generic.
//
// Returns `NoValue` after an error. One that takes another number of arguments is returned as it is.
func specializeFor(body: *Body, function: u32, site: *CallSite)->u32
{
    let program = body.program
    let info    = deref program.function(function)
    var request = GenericRequest{node: site.node, hasMe: site.hasReceiver}
    if info.generic == 0 and not info.hasConstraints
    {
        return function
    }

    var order = program.takeList()
    defer program.giveList(#move order)
    if not matchArguments(body, site, function, ref order)
    {
        return function
    }

    if not evaluateArguments(body, site)
    {
        return NoValue
    }

    for ref argument in site.arguments
    {
        request.values.add(argument.value.isValue() ? argument.value : Operand.nothing())
        request.nodes.add(argument.node)
    }

    request.explicit = site.explicit
    request.lender   = site.lender
    request.given    = site.given
    request.order    = #move order
    return specialize(body, function, ref request)
}

// Returns whether one of the functions that start at `first` can take a call.
private func canTake(body: *Body, site: *CallSite, first: SymbolId)->bool
{
    let program = body.program
    var order   = program.takeList()
    var fitting = program.takeList()
    defer
    {
        program.giveList(#move order)
        program.giveList(#move fitting)
    }

    var symbol = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and isReachable(program, body.unit, symbol)
        {
            resolveSignature(program, item.index)
            if matchArguments(body, site, item.index, ref order)
            {
                // A short name only means something once the arguments decided the types of a generic function.
                let isOpen   = program.function(item.index).generic != 0
                let tried    = beginAttempt(program)
                let instance = isOpen ? specializeFor(body, item.index, site) : item.index
                endAttempt(program, tried)
                if instance != NoValue
                {
                    fitting.add(instance)
                }
            }
        }

        symbol = item.next
    }

    return hasAccepted(body, site, fitting.toSlice())
}

// Returns whether one of the functions that start at `first` takes the arguments more directly than all of `known`.
private func suitsBetter(body: *Body, site: *CallSite, first: SymbolId, known: [..] const u32)->bool
{
    let program = body.program
    var symbol  = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        symbol = item.next
        if item.kind != .Function or
           program.function(item.index).generic != 0 or
           program.function(item.index).hasConstraints or
           not canTakeOne(body, site, item.index)
        {
            continue
        }

        var isBest = true
        for other in known where isBest and acceptsArguments(body, site, other)
        {
            var leftOrder, rightOrder: Array!{u32}
            discard matchArguments(body, site, item.index, ref leftOrder)
            discard matchArguments(body, site, other, ref rightOrder)
            isBest = compareArguments(body, site, item.index, other, ref leftOrder, ref rightOrder) > 0
        }

        if isBest
        {
            return true
        }
    }

    return false
}

private func canTakeOne(body: *Body, site: *CallSite, function: u32)->bool
{
    var order: Array!{u32}
    resolveSignature(body.program, function)
    return matchArguments(body, site, function, ref order) and
           evaluateArguments(body, site) and
           acceptsArguments(body, site, function)
}

// Returns whether one of the functions accepts the arguments, which are only looked at.
private func hasAccepted(body: *Body, site: *CallSite, functions: [..] const u32)->bool
{
    for index in functions
    {
        if acceptsArguments(body, site, index)
        {
            return true
        }
    }

    return false
}

// Returns whether a function can be called on a value, which is its first argument.
private func takesReceiver(program: *Program, function: u32, site: *const CallSite)->bool
{
    let known = program.function(function)
    if known.paramCount != 0 and site.hasReceiver
    {
        // One without `me` also accepts a value of its own type first.
        let type   = program.types.get(program.params[known.firstParam].type)
        let given  = site.arguments[0].value.type
        let isSame = program.params[known.firstParam].type == given or
                     type.kind == .Pointer and
                     type.element == given
        if isSame
        {
            return true
        }
    }

    return known.receiver == Native.Invalid or known.paramCount != 0 and program.params[known.firstParam].isMe
}

// Returns whether one of the functions has a parameter for the value before the dot.
//
// When the arguments do not fit, a function whose first parameter cannot take the value is reported for the
// receiver it lacks, not for a count of arguments that includes it.
private func hasReceiverParam(body: *Body, candidates: [..] const u32, site: *const CallSite)->bool
{
    let program = body.program
    let isAuto  = body.tree().kindOf(site.calleeNode) == .AutoMemberAccessExpr
    for index in candidates where takesReceiver(program, index, site)
    {
        let known = program.function(index)
        if known.paramCount == 0
        {
            continue
        }

        let param = deref ref program.params[known.firstParam]

        // With room for the value, a written one is reported on the type of that parameter.
        let hasRoom = not isAuto and known.paramCount >= site.arguments.count
        if hasRoom or param.isMe or known.generic != 0
        {
            return true
        }

        let given  = site.arguments[0].value
        let record = body.typeOf(param.type)
        if record.kind == .Pointer and record.element == given.type or acceptsReceiver(body, given, param.type, false)
        {
            return true
        }
    }

    return false
}
