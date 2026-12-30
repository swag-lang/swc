#global internal
#global namespace Semantic

using Core

// Writes the clauses of the signatures from what the analyses found in the bodies.
//
// A clause says more than its default only: what these functions do without saying it is described in `docs/design/safety`. The
// locks, the tasks and the effects are not looked at, except `never writes` where a caller needs it to prove a test, and neither are
// the functions that only their source can call.

// Holds the clauses that one declaration lacks.
struct ProposedClauses
{
    path:   String             // Absolute path of the source
    start:  u32                // Offset of a byte of the line that the declaration starts on
    offset: u32                // Offset where the clauses go
    texts:  Array!{String}     // Each one without its `where`
}

// Holds the clauses that a program lacks.
struct ClauseProposal
{
    items:   Array!{ProposedClauses}
    unknown: u32     // Declarations that the analyses do not know, because of a closure or an interface most often
    unnamed: u32     // Declarations with a place that no name leads to
}

// What the instances of one declaration do.
private struct ClauseDraft
{
    function:  u32      // The one that has the names of the parameters
    result:    u64      // Parameters that the result shows
    hasResult: bool     // This is not what callers expect without a clause
    isUnknown: bool
    isUnnamed: bool
    isQuiet:   bool     // It writes nothing, and callers need to know it
    makes:     Array!{String}     // What a new object that it returns shows
    keeps:     Array!{String}
    ends:      Array!{String}
}

// A place that callers can name.
private struct NamedPlace
{
    param:    u32
    class:    TypeId             // Type whose objects are meant, or `Invalid` for a place of the parameter
    names:    Array!{NameId}     // Fields that lead there
    isClosed: bool               // The rest belongs to what these fields hold
    target:   TypeId             // Type of what is there, or `Invalid`
    isNumber: bool               // What is there is no address
}

// Adds to `result` the clauses that the functions of the program lack.
func proposeClauses(program: *Program, summaries: *BorrowSummaries, result: *ClauseProposal)
    where ends result.items
{
    var writer = ClauseWriter{program, summaries}
    writer.read()
    writer.readWrites()
    writer.write(result)
}

private struct ClauseWriter
{
    program:   *Program
    summaries: *BorrowSummaries
    drafts:    Array!{ClauseDraft}
    known:     HashTable!{u64, u32}     // Draft of each declaration, by its source and its node
}

private impl ClauseWriter
{
    mtd read()
    {
        let program = .program
        let count   = cast(u32, program.functions.count)
        for i in count
        {
            let info = deref program.function(i)
            if info.bodyState != .Done or
               info.target >= program.module.functions.count or
               not hasCallers(program, ref info)
            {
                continue
            }

            // The callers through an interface only see what it declares.
            var target = i
            if program.symbols[info.container].kind == .Implementation
            {
                target = interfaceMethod(program, i)
                if target == NoValue or program.units[program.function(target).unit].isLazy
                {
                    continue
                }
            }

            .readFunction(i, .draftOf(target))
        }
    }

    // Notes the functions that write nothing and have to say it.
    mtd readWrites()
    {
        var proposal = WritesProposal{program: .program}
        proposal.run()
        for function in proposal.needed
        {
            .draftOf(function).isQuiet = true
        }
    }

    // Returns the draft of the declaration of a function.
    mtd draftOf(function: u32)->*ClauseDraft
    {
        let info  = deref .program.function(function)
        let key   = declarationKey(ref info)
        let known = .known.tryFind(key)
        if known != null
        {
            return .drafts.opIndexPtr(known.value)
        }

        .known.add(key, cast(u32, .drafts.count))
        .drafts.add(ClauseDraft{function: function})
        return .drafts.backPtr()
    }

    mtd readFunction(function: u32, draft: *ClauseDraft)
    {
        let program = .program
        let info    = deref program.function(function)
        let summary = deref ref .summaries.records[info.target]
        if not summary.isKnown
        {
            draft.isUnknown = true
            return
        }

        var made: u64
        var shown = .paramsOf(function, ref summary, summary.places[until summary.resultCount])
        for ref entry in summary.entries where entry.region < ContextEntry
        {
            // A result in memory comes first among the parameters of the code.
            let goal    = rootOf(ref summary, entry.region)
            let sources = .paramsOf(function, ref summary, summary.places[entry.firstPlace until entry.firstPlace + entry.placeCount])
            if goal == 0 and returnsInMemory(program, info.returnType)
            {
                shown |= sources
            }
            else if goal == FreshEntry
            {
                made |= .readMade(function, draft, ref summary, entry, sources, summary.places[entry.firstPlace until entry.firstPlace + entry.placeCount])
            }
            else
            {
                .readKept(function, draft, ref summary, entry, sources, summary.places[entry.firstPlace until entry.firstPlace + entry.placeCount])
            }
        }

        .readResult(function, draft, shown, made)
        for region in summary.ended
        {
            .readEnded(function, draft, ref summary, region)
        }
    }

    // Returns the parameters that lead to some places, one bit for each.
    mtd paramsOf(function: u32, summary: *const CallSummary, places: [..] const BorrowPlace)->u64
    {
        let info   = deref .program.function(function)
        var result = 0_u64
        for ref place in places
        {
            let param = paramAt(.program, ref info, rootOf(summary, place.region))
            if param >= 64
            {
                continue
            }

            // What is read from bytes is a number.
            let type    = .program.types.plainOf(.program.params[info.firstParam + param].type)
            let isInner = summary.regions[place.region].parent != NoValue
            if not isInner or
               TypeTable.isAggregate(.program.types.storageKind(type)) or
               hasAddress(.program, shownType(.program, type))
            {
                result |= 1_u64 << param
            }
        }

        return result
    }

    // A method shows its receiver, and a function its only view.
    mtd readResult(function: u32, draft: *ClauseDraft, shown, made: u64)
    {
        let program = .program
        let info    = deref program.function(function)
        if info.returnType == Native.Void or not showsOthers(program, info.returnType)
        {
            return
        }

        var views, receiver = 0_u64
        var count = 0_u32
        for i in Math.min(info.paramCount, 64)
        {
            let param = deref ref program.params[info.firstParam + i]
            receiver |= param.isMe ? 1_u64 << i : 0
            if param.isMe or showsOthers(program, param.type)
            {
                views |= 1_u64 << i
                count += 1
            }
        }

        let found = shown & views
        draft.result    |= found
        draft.hasResult = draft.hasResult or (receiver != 0 ? (found | made & views) & ~receiver != 0 : count > 1)
    }

    // Notes what a new object shows, at the addresses `shown`, and returns the parameters that lead there. What this object only shows cannot be
    // said to show something.
    mtd readMade(function: u32, draft: *ClauseDraft, summary: *const CallSummary, entry: *const SummaryEntry, sources: u64, shown: [..] const BorrowPlace)->u64
    {
        let program = .program
        let info    = deref program.function(function)
        var result: u64
        var at      = entry.region
        while summary.regions[at].parent != NoValue
        {
            if not summary.regions[at].isOwned
            {
                draft.isUnnamed = draft.isUnnamed or sources != 0
                return 0
            }

            at = summary.regions[at].parent
        }

        for i in Math.min(info.paramCount, 64) where sources >> i & 1 != 0 and showsOthers(program, program.params[info.firstParam + i].type)
        {
            result |= 1_u64 << i
            for ref item in shown where paramAt(program, ref info, rootOf(summary, item.region)) == i
            {
                let source = .madePlace(function, summary, item.region, i)
                addText(ref draft.makes, Format.toString("result keeps %", .placeText(draft.function, ref source)))
            }
        }

        return result
    }

    // Returns the place that `result keeps` names: the object of a parameter, or the field that leads to what it owns or shows.
    mtd madePlace(function: u32, summary: *const CallSummary, region, param: u32)->NamedPlace
    {
        let program = .program
        let info    = deref program.function(function)
        let type    = program.types.plainOf(program.params[info.firstParam + param].type)
        var place   = NamedPlace{param: param, target: TypeTable.isAggregate(program.types.storageKind(type)) ? type : shownType(program, type)}
        discard .addPath(ref info, summary, region, ref place)
        return place
    }

    // Adds to `place` the names that lead to `region` from the parameter. Tells whether one of the regions on the way is
    // not owned by the one before.
    mtd addPath(info: *const FunctionInfo, summary: *const CallSummary, region: u32, place: *NamedPlace)->bool
    {
        var path:    Array!{u32}
        var isShown: bool
        var at = region
        while summary.regions[at].parent != NoValue
        {
            isShown = isShown or not summary.regions[at].isOwned
            path.add(at)
            at = summary.regions[at].parent
        }

        for i in reversed(path.count)
        {
            addName(.program, info, place.target, summary.regions[path[i]].offset, place)
        }

        return isShown
    }

    // Notes that a place given by the caller shows `sources` after the call, at the addresses `shown`.
    mtd readKept(function: u32, draft: *ClauseDraft, summary: *const CallSummary, entry: *const SummaryEntry, sources: u64, shown: [..] const BorrowPlace)
    {
        let program = .program
        let info    = deref program.function(function)
        for i in Math.min(info.paramCount, 64) where sources >> i & 1 != 0 and showsOthers(program, program.params[info.firstParam + i].type)
        {
            var place: NamedPlace
            if not .findPlace(function, summary, entry.region, ref place)
            {
                draft.isUnnamed = true
                return
            }

            // Only a place of a parameter can keep something.
            if place.class != Native.Invalid
            {
                place = {param: place.param}
            }
            else
            {
                addName(program, ref info, place.target, entry.offset, ref place)
            }

            if place.isNumber or place.param == i or isGiven(program, ref info, place.param)
            {
                continue
            }

            let keeper = .placeText(draft.function, ref place)
            for ref item in shown where paramAt(program, ref info, rootOf(summary, item.region)) == i
            {
                let source = .keptPlace(function, summary, item.region, i)
                addText(ref draft.keeps, Format.toString("% keeps %", keeper, .placeText(draft.function, ref source)))
            }
        }
    }

    // Returns the place that a clause names for the callers to know that a region is kept.
    //
    // The parameter is enough for its object and for what this owns. The callers also look at what the object shows when it has nothing of
    // the type that is kept. The field that shows it is the name in the other cases.
    mtd keptPlace(function: u32, summary: *const CallSummary, region, param: u32)->NamedPlace
    {
        let program = .program
        let info    = deref program.function(function)
        let whole   = NamedPlace{param: param}
        let type    = program.types.plainOf(program.params[info.firstParam + param].type)
        if TypeTable.isAggregate(program.types.storageKind(type))
        {
            return whole
        }

        var place   = NamedPlace{param: param, target: shownType(program, type)}
        let isShown = .addPath(ref info, summary, region, ref place)
        return isShown and hasValue(program, shownType(program, type), place.target) ? place : whole
    }

    mtd readEnded(function: u32, draft: *ClauseDraft, summary: *const CallSummary, region: u32)
    {
        let program = .program
        let info    = deref program.function(function)
        var place: NamedPlace
        if not .findPlace(function, summary, region, ref place)
        {
            draft.isUnnamed = true
            return
        }

        // What is handed over belongs to the function.
        if place.class == Native.Invalid and isGiven(program, ref info, place.param)
        {
            return
        }

        // Several paths can lead to an object that the place does not own.
        let item    = summary.regions[region]
        let isOther = item.parent != NoValue and not item.isOwned
        if isOther and place.target != Native.Invalid and program.types.kindOf(place.target) == .Struct
        {
            place = {param: place.param, class: place.target}
        }

        if place.class != Native.Invalid
        {
            var text = String.from("ends any ")
            if not .appendType(ref text, function, draft.function, place.class)
            {
                draft.isUnnamed = true
                return
            }

            appendNames(program, ref text, ref place)
            addText(ref draft.ends, text)
            return
        }

        // Nothing that a receiver holds ends when it is only read, unless it is reached by a copy of its address.
        let param = deref ref program.params[info.firstParam + place.param]
        if param.isMe and program.types.get(param.type).flags & .Const
        {
            draft.isUnnamed = true
            return
        }

        addText(ref draft.ends, Format.toString("ends %", .placeText(draft.function, ref place)))
    }

    // Finds the name of what a region of a summary is. Returns false when it has none.
    mtd findPlace(function: u32, summary: *const CallSummary, region: u32, place: *NamedPlace)->bool
    {
        let program = .program
        let info    = deref program.function(function)
        var path: Array!{u32}
        var at      = region
        while at < ContextEntry
        {
            path.add(at)
            at = summary.regions[at].parent
        }

        if path.isEmpty()
        {
            return false
        }

        place.param = paramAt(program, ref info, summary.regions[path.back()].index)
        if place.param == NoValue
        {
            return false
        }

        let type = program.types.plainOf(program.params[info.firstParam + place.param].type)
        place.target = TypeTable.isAggregate(program.types.storageKind(type)) ? type : shownType(program, type)

        // What a collection has inside is for its own methods only.
        place.isClosed = place.target != info.receiver and
                         place.target != Native.Invalid and
                         (isArgument(program, ref info, place.target) or
                          program.types.kindOf(place.target) == .Struct and
                          hookOf(program, place.target, .Drop) != 0)
        for i in reversed(path.count - 1)
        {
            // What the parameter does not own can be reached from elsewhere.
            let holder = summary.regions[path[i + 1]]
            if holder.parent != NoValue and not holder.isOwned
            {
                if place.target == Native.Invalid or
                   program.types.kindOf(place.target) != .Struct or
                   isHidden(program, ref info, place.target)
                {
                    return false
                }

                deref place = {param: place.param, class: place.target, target: place.target}
            }

            addName(program, ref info, place.target, summary.regions[path[i]].offset, place)
        }

        return true
    }

    // ------------------------------------------------------------------------------------------------
    // Texts

    // Writes a place of a parameter with the names of the declaration `function`.
    mtd placeText(function: u32, place: *const NamedPlace)->String
    {
        let program = .program
        let info    = deref program.function(function)
        let param   = deref ref program.params[info.firstParam + place.param]
        var result: String

        // An interface has no field.
        if param.isMe and (place.names.isEmpty() or info.kind == .Prototype)
        {
            return "me"
        }

        if not param.isMe or not info.isMethod
        {
            result.append(param.isMe ? "me" : program.names.get(param.name))
        }

        appendNames(program, ref result, place)
        return result
    }

    // Writes the name of a parameter of the declaration `function`.
    mtd paramText(function, param: u32)->String
    {
        let place = NamedPlace{param: param}
        return .placeText(function, ref place)
    }

    // Writes the name of a type as the declaration `goal` can read it. Returns false when it cannot.
    mtd appendType(text: *String, function, goal: u32, type: TypeId)->bool
    {
        let program = .program
        let from    = deref program.function(function)
        let info    = deref program.function(goal)
        let layout  = deref program.types.structOf(type)
        let symbol  = deref ref program.symbols[layout.symbol]
        if type == from.receiver and function == goal
        {
            text.append(program.names.get(symbol.name))
            return true
        }

        // The arguments of an instance are not those that its generic declaration writes.
        if symbol.index != 0 or from.bindings != 0
        {
            return false
        }

        var body = Body.forConstants(program, info.unit, info.container)
        if names(ref body, symbol.name, layout.symbol)
        {
            text.append(program.names.get(symbol.name))
            return true
        }

        let parent = deref ref program.symbols[symbol.parent]
        if parent.name == 0 or not names(ref body, parent.name, symbol.parent)
        {
            return false
        }

        text.append(program.names.get(parent.name))
        text.append(".")
        text.append(program.names.get(symbol.name))
        return true
    }

    // ------------------------------------------------------------------------------------------------
    // Sources

    mtd write(result: *ClauseProposal)
    {
        let program = .program
        var groups: GroupTexts
        for ref draft in .drafts
        {
            result.unknown += draft.isUnknown ? 1 : 0
            result.unnamed += draft.isUnnamed ? 1 : 0
            let info  = deref program.function(draft.function)
            let place = signatureEnd(program, ref info)
            if draft.isUnknown and not draft.isQuiet or place == NoToken
            {
                continue
            }

            var written = readWritten(program, ref info, place)
            var item    = ProposedClauses{path: program.units[info.unit].source.path}
            var hasOwn: bool
            for ref text in written
            {
                hasOwn = hasOwn or
                         Utf8.startsWith(text.toString(), "resultfrom") or
                         Utf8.startsWith(text.toString(), "resultkeeps")
            }

            Slice.sort(draft.makes.toSlice())
            if draft.hasResult and not hasOwn and not draft.isUnknown
            {
                if draft.result != 0 or draft.makes.isEmpty()
                {
                    item.texts.add(.resultText(draft))
                }

                for ref text in draft.makes
                {
                    item.texts.add(text.toString())
                }
            }

            Slice.sort(draft.keeps.toSlice())
            Slice.sort(draft.ends.toSlice())
            let said = endsAnyOf(program, ref info)
            for ref text in draft.keeps where not draft.isUnknown and not hasClause(ref written, text.toString())
            {
                item.texts.add(text.toString())
            }

            var ended: Array!{String}
            for ref text, i in draft.ends where not draft.isUnknown and
                                                not isIncluded(ref draft.ends, i) and
                                                not hasClause(ref written, text.toString()) and
                                                not says(ref said, text.toString())
            {
                ended.add(text.toString())
            }

            groups.fold(program, draft.function, ref ended)
            for ref text in ended
            {
                item.texts.add(#move text)
            }

            if draft.isQuiet and not hasClause(ref written, "never writes")
            {
                item.texts.add("never writes")
            }

            if item.texts.isEmpty()
            {
                continue
            }

            let tokens = ref program.units[info.unit].syntax.tokens
            item.start  = tokens.items[program.treeOf(info.unit).node(info.node).token].start
            item.offset = tokens.items[place - 1].start + tokens.lengthOf(place - 1)
            result.items.add(#move item)
        }
    }

    mtd resultText(draft: *const ClauseDraft)->String
    {
        let info   = deref .program.function(draft.function)
        var result = String.from("result from ")
        var count  = 0_u32
        for i in Math.min(info.paramCount, 64) where draft.result >> i & 1 != 0
        {
            result.append(count != 0 ? " or " : "")
            result.append(.paramText(draft.function, i))
            count += 1
        }

        result.append(count == 0 ? "nothing" : "")
        return result
    }
}

// Returns whether other sources can call a function by its declaration.
private func hasCallers(program: *const Program, info: *const FunctionInfo)->bool
{
    const Expanded = AttributeFlags.Macro | .Mixin
    return info.node != 0 and
           not program.units[info.unit].isLazy and
           not program.units[info.unit].isOwn and
           not (info.attributes.flags & Expanded) and
           isExported(program, info)
}

// Returns the parameter of the code that leads to a region, or `NoValue`.
private func rootOf(summary: *const CallSummary, region: u32)->u32
{
    var at = region
    if at >= ContextEntry
    {
        return NoValue
    }

    while summary.regions[at].parent != NoValue
    {
        at = summary.regions[at].parent
    }

    return summary.regions[at].index
}

// Returns whether what a parameter holds belongs to the function, and not to its caller.
private func isGiven(program: *const Program, info: *const FunctionInfo, index: u32)->bool
{
    let param = ref program.params[info.firstParam + index]
    return param.isMove or
           param.isForward or
           not param.isMe and
           TypeTable.isAggregate(program.types.storageKind(param.type))
}

// Returns the type of what an address leads to, or `Invalid`.
private func shownType(program: *const Program, type: TypeId)->TypeId
{
    let record = program.types.get(program.types.plainOf(type))
    switch record.kind
    {
    case .Pointer, .BlockPointer, .Slice: return program.types.plainOf(record.element)
    case .String, .CString: return Native.U8
    default: return Native.Invalid
    }
}

// Adds to a place the fields at an offset of a type, down to the first one that owns the rest. Its target becomes what
// this word leads to.
//
// A name also stops where the declaration of the function could not write the next one: a field that is private to another
// type, or one of a generic argument.
private func addName(program: *Program, info: *const FunctionInfo, type: TypeId, offset: u64, place: *NamedPlace)
{
    var item = type
    var rest = offset
    place.isClosed = place.isClosed or type != Native.Invalid and isArgument(program, info, type)
    place.target   = Native.Invalid
    while item != Native.Invalid
    {
        let record = deref program.types.get(item)
        if record.kind == .Array
        {
            let size = program.types.sizeOf(record.element)
            rest = size == 0 ? 0_u64 : rest % size
            item = program.types.plainOf(record.element)

            // An array and its elements are one place.
            place.isClosed = true
            continue
        }

        if record.kind != .Struct and record.kind != .Record
        {
            place.target   = rest == 0 ? shownType(program, item) : Native.Invalid
            place.isNumber = not hasAddress(program, item)
            break
        }

        // The elements of a block follow each other.
        let size = program.types.sizeOf(item)
        rest = size == 0 ? 0_u64 : rest % size
        let layout = deref program.types.structOf(item)
        var found  = NoValue
        var count  = 0_u32
        for i in layout.fieldCount
        {
            let field = ref program.types.fields[layout.firstField + i]
            if field.offset <= rest and rest < field.offset + program.types.sizeOf(field.type)
            {
                found = found == NoValue ? layout.firstField + i : found
                count += 1
            }
        }

        // The fields of a union are at the same place.
        if layout.state != .Done or count != 1
        {
            break
        }

        let field   = deref ref program.types.fields[found]
        let inner   = program.types.plainOf(field.type)
        let isInner = program.types.kindOf(inner) == .Struct
        let isOther = layout.symbol != 0 and program.units[program.symbols[layout.symbol].unit].module != program.units[info.unit].module
        place.isClosed = place.isClosed or
                         field.isPrivate and
                         layout.symbol != 0 and
                         not isInside(program, info, layout.symbol) or
                         isOther and
                         not field.isPublic
        if not place.isClosed and not (isInner and field.isUsing)
        {
            if field.name == 0
            {
                place.isClosed = true
            }
            else
            {
                place.names.add(field.name)
            }
        }

        place.isClosed = place.isClosed or
                         isArgument(program, info, inner) or
                         not place.names.isEmpty() and
                         isInner and
                         hookOf(program, inner, .Drop) != 0
        rest -= field.offset
        item = inner
    }
}

// Returns whether a name alone means a declaration.
func names(body: *Body, name: NameId, symbol: SymbolId)->bool
{
    let found = findName(body, name)
    return found.symbol == symbol and not found.isMany
}

// Returns whether a struct is private to another source than the one of a function.
private func isHidden(program: *const Program, info: *const FunctionInfo, type: TypeId)->bool
{
    var at = program.types.structOf(type).symbol
    while at != 0
    {
        let symbol = ref program.symbols[at]
        if symbol.isPrivate and symbol.unit != info.unit
        {
            return true
        }

        at = symbol.parent == at ? 0_u32 : symbol.parent
    }

    return false
}

// Returns whether the source of a function can use what a type hides.
private func isInside(program: *const Program, info: *const FunctionInfo, owner: SymbolId)->bool
{
    return program.symbols[owner].unit == info.unit or isImplementer(program, owner, info.unit)
}

// Returns the number of the generic instance that the struct of a method is, or zero.
func instanceAround(program: *const Program, info: *const FunctionInfo)->u32
{
    let isStruct = info.receiver != Native.Invalid and program.types.kindOf(info.receiver) == .Struct
    return isStruct ? program.symbols[program.types.structOf(info.receiver).symbol].index : 0
}

// Returns whether a type is a generic argument of a function, or of the type that it belongs to.
func isArgument(program: *const Program, info: *const FunctionInfo, type: TypeId)->bool
{
    for instance in [info.bindings, instanceAround(program, info)] where instance != 0
    {
        let item  = ref program.instances[instance - 1]
        let count = program.generics[item.generic].paramCount
        for i in count where program.genericArgs[item.firstArg + i].type == type
        {
            return true
        }
    }

    return false
}

// Returns whether a value holds the address of something, its own content included.
private func hasAddress(program: *const Program, type: TypeId, depth = 0_u32)->bool
{
    const MaxDepth = 6
    if type == Native.Invalid
    {
        return false
    }

    let record = deref program.types.get(program.types.plainOf(type))
    if record.kind == .Array
    {
        return hasAddress(program, record.element, depth)
    }

    if record.kind != .Struct and record.kind != .Record
    {
        return TypeTable.isAddress(record.kind) or TypeTable.isPair(record.kind) or record.kind == .Closure
    }

    let layout = deref program.types.structOf(program.types.plainOf(type))
    for i in layout.fieldCount where depth >= MaxDepth or hasAddress(program, program.types.fields[layout.firstField + i].type, depth + 1)
    {
        return true
    }

    return false
}

// Returns whether a value can show something that it does not own.
private func showsOthers(program: *Program, type: TypeId, depth = 0_u32)->bool
{
    const MaxDepth = 6
    let plain  = program.types.plainOf(type)
    let record = deref program.types.get(plain)
    switch record.kind
    {
    case .Pointer, .BlockPointer, .CString, .Slice, .String, .Any, .Interface, .Variadic, .Closure:
        return true

    case .Array:
        return depth < MaxDepth and showsOthers(program, record.element, depth + 1)

    case .Struct, .Record:
        if depth >= MaxDepth
        {
            return false
        }

        let layout = deref program.types.structOf(plain)
        let owns   = record.kind == .Struct and hookOf(program, plain, .Drop) != 0
        for i in layout.fieldCount
        {
            let field = program.types.plainOf(program.types.fields[layout.firstField + i].type)
            if not owns or not TypeTable.isAddress(program.types.kindOf(field)) and not TypeTable.isPair(program.types.kindOf(field))
            {
                if showsOthers(program, field, depth + 1)
                {
                    return true
                }

                continue
            }

            // What it owns can be views, as in a list of addresses.
            let target = shownType(program, field)
            if target != Native.Invalid and
               program.types.kindOf(target) != .Struct and
               showsOthers(program, target, depth + 1)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// Returns whether a value of a type has one of type `goal`, by itself or in what it owns.
private func hasValue(program: *Program, type, goal: TypeId, depth = 0_u32)->bool
{
    const MaxDepth = 6
    if type == Native.Invalid or goal == Native.Invalid or depth >= MaxDepth
    {
        return false
    }

    let plain  = program.types.plainOf(type)
    let record = deref program.types.get(plain)
    if plain == goal
    {
        return true
    }

    if record.kind == .Array
    {
        return hasValue(program, record.element, goal, depth + 1)
    }

    if record.kind != .Struct and record.kind != .Record
    {
        return false
    }

    let layout = deref program.types.structOf(plain)
    let owns   = record.kind == .Struct and hookOf(program, plain, .Drop) != 0
    for i in layout.fieldCount
    {
        let field = program.types.fields[layout.firstField + i].type
        if hasValue(program, field, goal, depth + 1) or owns and hasValue(program, shownType(program, field), goal, depth + 1)
        {
            return true
        }
    }

    return false
}

private func appendNames(program: *const Program, text: *String, place: *const NamedPlace)
{
    for name in place.names
    {
        text.append(".")
        text.append(program.names.get(name))
    }
}

private func addText(list: *Array!{String}, text: String)
{
    for ref known in list where known.toString() == text.toString()
    {
        return
    }

    list.add(text)
}

// Returns whether another place of the list leads to the one at `index`.
private func isIncluded(list: *const Array!{String}, index: u64)->bool
{
    let text = list[index]
    for ref other, i in list where i != index and text.count > other.count
    {
        if text[other.count] == '.'_u8 and Utf8.startsWith(text.toString(), other.toString())
        {
            return true
        }
    }

    return false
}

// Returns the token that follows a signature and its clauses, or `NoToken`.
private func signatureEnd(program: *const Program, info: *const FunctionInfo)->TokenId
{
    let tree   = program.treeOf(info.unit)
    let tokens = ref program.units[info.unit].syntax.tokens
    let body   = tree.slot(info.node, cast(u32, Slot.FunctionDecl.Body))
    if body != 0
    {
        var first, last = tree.node(body).token
        extend(tree, body, ref first, ref last)
        while tree.node(info.node).flags & NodeFlag.FuncShort != 0 and
              first > 0 and
              tokens.items[first].kind != .SymEqualGreater
        {
            first -= 1
        }

        return first
    }

    // Without a body, it goes to the end of the line.
    var first, last = tree.node(info.node).token
    extend(tree, info.node, ref first, ref last)
    last += 1
    while last < tokens.items.count and
          not (tokens.items[last].flags & .EolBefore) and
          tokens.items[last].kind != .SymSemiColon and
          tokens.items[last].kind != .SymRightCurly
    {
        last += 1
    }

    return last
}

// Finds the first and the last token of the nodes under one.
private func extend(tree: *const SyntaxTree, node: NodeId, first, last: *TokenId)
{
    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children
    {
        let token = tree.node(child).token
        if token != NoToken
        {
            deref first = Math.min(deref first, token)
            deref last  = Math.max(deref last, token)
        }

        extend(tree, child, first, last)
    }
}

// Returns the clauses that a declaration has, each one without a blank.
private func readWritten(program: *const Program, info: *const FunctionInfo, end: TokenId)->Array!{String}
{
    var result: Array!{String}
    let tree  = program.treeOf(info.unit)
    let nodes = tree.childList(info.node, Slot.FunctionDecl.Constraints)
    var i = 0_u64
    while i < nodes.count
    {
        let node = nodes[i]
        let head = tree.node(node).token
        let first = i
        i += 1
        while i < nodes.count and tree.node(nodes[i]).token == head
        {
            i += 1
        }

        if tree.kindOf(node) != .ClauseDecl
        {
            continue
        }

        let last = i < nodes.count ? tree.node(nodes[i]).token : end
        let word = tree.child(node, Slot.ClauseDecl.Word)
        let name = program.tokenText(info.unit, word)
        if i == first + 1 or name == "lends"
        {
            // The writer makes no lends clauses, so it only needs their raw text.
            result.add(writtenTokens(program, info.unit, head + 1, last))
            continue
        }

        let hasQualifier = name == "result" or tree.node(node).flags & NodeFlag.ClauseAny != 0
        let start = word + (hasQualifier ? 2_u32 : 1_u32)
        let prefix = writtenTokens(program, info.unit, head + 1, start)
        let tokens = ref program.units[info.unit].syntax.tokens
        var nested = 0_u32
        var place  = start
        for token in start until last
        {
            switch tokens.items[token].kind
            {
            case .SymLeftParen, .SymLeftBracket, .SymLeftCurly:
                nested += 1

            case .SymRightParen, .SymRightBracket, .SymRightCurly where nested != 0:
                nested -= 1

            case .SymComma where nested == 0:
                result.add(writtenTokens(program, info.unit, place, token, prefix.toString()))
                place = token + 1

            default:
                break
            }
        }

        result.add(writtenTokens(program, info.unit, place, last, prefix.toString()))
    }

    return result
}

private func writtenTokens(program: *const Program, unit: u32, first, last: TokenId, prefix = "")->String
{
    var result = String.from(prefix)
    for token in first until last
    {
        result.append(program.tokenText(unit, token))
    }

    return result
}

// Returns whether one of the written clauses is `text`, blanks aside.
private func hasClause(written: *const Array!{String}, text: string)->bool
{
    var plain = String.from(text)
    plain.replace(" ", "")
    return written.contains(plain)
}
