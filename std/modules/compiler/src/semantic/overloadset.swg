#global internal
#global namespace Semantic

using Core, Swag

// Finds the functions of a long list of overloads that a call can choose, without looking at all of them.
//
// An argument that has exactly the type of a parameter fits it better than any other type does, and the first argument
// that tells two functions apart decides. So once a function takes a call whose first argument has the type of its first
// parameter, those that take another type first are not chosen, whatever they accept.
//
// The address of a struct that lends nothing is only taken as such, whether it can be written there or not. So the
// functions that first take the address of another struct refuse the call.

// Number of functions of one name from which this is worth it.
private const FirstLargeSet = 32_u64

// Holds the functions that one name reaches from one source, by the type of their first parameter.
struct OverloadSet
{
    functions: Array!{u32}                         // The functions, in the order of their declarations
    others:    Array!{u32}                         // Places of those that are looked at for every call
    nearest:   HashTable!{TypeId, Array!{u32}}     // Places of the rest, by the type that `keyOf` gives
    open:      Array!{u32}                         // Those in `nearest` that take more than the address of one struct
    inferred:  Array!{u32}                         // Functions whose return type was not known yet
    last:      SymbolId                            // The last declaration, after which another one can still come
}

// Returns whether a name has enough functions for an [[OverloadSet]].
private func isLargeSet(program: *const Program, first: SymbolId)->bool
{
    var symbol = first
    for _ in FirstLargeSet
    {
        if symbol == 0
        {
            return false
        }

        symbol = program.symbols[symbol].next
    }

    return true
}

// Returns the type that finds the functions whose first parameter is a `type`: what a pointer points to stands for
// it, since the address of a receiver is taken without a conversion.
private func keyOf(program: *const Program, type: TypeId)->TypeId
{
    let record = program.types.get(type)
    return record.kind == .Pointer or record.kind == .BlockPointer ? record.element : type
}

// Returns whether a type is the address of a struct, without a type of its own.
private func isStructAddress(program: *const Program, type: TypeId)->bool
{
    let types  = ref program.types
    let record = types.get(type)
    return (record.kind == .Pointer or record.kind == .BlockPointer) and
           record.strict == 0 and
           types.kindOf(record.element) == .Struct and
           types.get(record.element).strict == 0
}

// Returns whether a call has to look at a function whatever its first argument is.
private func isAlwaysTried(program: *Program, function: u32)->bool
{
    let info   = deref program.function(function)
    let params = program.paramsOf(function)
    if info.generic != 0 or info.hasConstraints or params.count == 0
    {
        return true
    }

    // Two function types can be the same for a call, and a value that is moved chooses by itself.
    let first = ref params[0]
    let kind  = program.types.kindOf(first.type)
    if first.isVariadic or first.isMove or first.isForward or kind == .Function or kind == .Closure
    {
        return true
    }

    for ref param in params where isCodeParam(program, info.unit, param)
    {
        return true
    }

    return false
}

// Returns the functions that start at `first`, as the source of `body` sees them.
private func overloadsOf(body: *Body, first: SymbolId)->*OverloadSet
{
    let program = body.program
    let key     = cast(u64, first) << 32 | body.unit
    let known   = program.overloadSets.tryFind(key)
    if known and program.symbols[known.value.last].next == 0
    {
        return ref known.value
    }

    var result: OverloadSet
    var symbol = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and isReachable(program, body.unit, symbol)
        {
            resolveSignature(program, item.index)
            let info  = deref program.function(item.index)
            let place = cast(u32, result.functions.count)
            result.functions.add(item.index)
            if info.isInferred and info.returnType == Native.Invalid
            {
                result.inferred.add(item.index)
            }

            if isAlwaysTried(program, item.index)
            {
                result.others.add(place)
            }
            else
            {
                let given = program.params[info.firstParam].type
                let type  = keyOf(program, given)
                let entry = result.nearest.tryFind(type)
                if not isStructAddress(program, given)
                {
                    result.open.add(place)
                }

                if entry
                {
                    entry.value.add(place)
                }
                else
                {
                    var places: Array!{u32}
                    places.add(place)
                    result.nearest.add(type, #move places)
                }
            }
        }

        result.last = symbol
        symbol      = item.next
    }

    return ref program.overloadSets.add(key, #move result).value
}

// Returns whether the return type of one of the functions is being looked for, which a call reports.
private func isLookingForResult(program: *Program, set: *OverloadSet)->bool
{
    for i in reversed(set.inferred.count)
    {
        let info = program.function(set.inferred[i])
        if info.returnType != Native.Invalid
        {
            set.inferred.removeAt(i)
        }
        else if info.bodyState == .Running
        {
            return true
        }
    }

    return false
}

// Returns whether what a call gives can be computed before all its functions are looked at.
private func isPlainSite(body: *Body, site: *const CallSite)->bool
{
    if site.hasReceiver or site.explicit != null or site.lender != 0 or site.arguments.count == 0
    {
        return false
    }

    for ref argument, i in site.arguments
    {
        if argument.isTrailing or i == 0 and argument.name != 0
        {
            return false
        }

        // The functions decide together whether they fill an array without a value, and what a literal holds.
        if isUnfilled(body, argument) or
           argument.node != 0 and
           body.tree().kindOf(insideParens(body.tree(), argument.node)) == .ArrayLiteral
        {
            return false
        }
    }

    return true
}

// Puts in `functions` those that a call can choose, in their order, when there are many of the name `first`. Returns
// false when all of them have to be looked at, `functions` being then empty.
//
// One of these functions takes the call. More than one can still fit it as well as the others.
func chooseNearest(body: *Body, first: SymbolId, site: *CallSite, functions: *Array!{u32})->bool
{
    let program = body.program
    let place   = program.symbols[program.symbols[first].parent].kind
    if place == .Struct or
       place == .Enum or
       place == .Implementation or
       place == .Interface or
       not isLargeSet(program, first) or
       not isPlainSite(body, site)
    {
        return false
    }

    var set = overloadsOf(body, first)
    if isLookingForResult(program, set)
    {
        return false
    }

    // The arguments of a call that has too many or too few of them are not computed.
    var order = program.takeList()
    defer program.giveList(#move order)
    var hasShape: bool
    for index in set.functions
    {
        if matchArguments(body, site, index, ref order)
        {
            hasShape = true
            break
        }
    }

    var others: Array!{u32}
    for item in set.others
    {
        others.add(set.functions[item])
    }

    if not hasShape or not markCode(body, site, others.toSlice()) or not evaluateArguments(body, site)
    {
        return false
    }

    let argument = ref site.arguments[0]
    if not argument.isEvaluated or not argument.value.isValue()
    {
        return false
    }

    // Computing the arguments can declare something else.
    set = overloadsOf(body, first)
    let type = argument.value.type
    if takeNearest(body, site, set, functions, true)
    {
        return true
    }

    if program.hasErased or not isStructAddress(program, type)
    {
        return false
    }

    let pointed = keyOf(program, type)
    completeType(program, pointed)
    return not program.types.structOf(pointed).isLending and takeNearest(body, site, set, functions, false)
}

// Puts in `functions` those whose first parameter is about the type of the first argument, and those that are always
// tried. Returns whether one of the former takes the call.
//
// With `asksExact`, it must take the first argument as it is. Without, those that are in `open` are tried too.
private func takeNearest(body: *Body, site: *CallSite, set: *const OverloadSet, functions: *Array!{u32}, asksExact: bool)->bool
{
    let program = body.program
    let value   = site.arguments[0].value
    let key     = keyOf(program, value.type)
    var places  = set.others
    for known, i in [value.type, key] where i == 0 or key != value.type
    {
        if let entry = set.nearest.tryFind(known)
        {
            places.add(entry.value.toSlice())
        }
    }

    if not asksExact
    {
        places.add(set.open.toSlice())
    }

    places.sort()
    var order   = program.takeList()
    var isTaken = false
    defer program.giveList(#move order)
    for place, i in places where i == 0 or places[i - 1] != place
    {
        let index = set.functions[place]
        functions.add(index)
        isTaken = isTaken or
                  not isAlwaysTried(program, index) and
                  (not asksExact or isExact(body, value, program.paramsOf(index)[0].type)) and
                  matchArguments(body, site, index, ref order) and
                  acceptsArguments(body, site, index)
    }

    if not isTaken
    {
        functions.clear()
    }

    return isTaken
}
