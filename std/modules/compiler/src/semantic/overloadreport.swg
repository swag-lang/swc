#global internal
#global namespace Semantic

using Core

// Tells why no function of a name takes a call.
//
// Each candidate is tried again, and the error that calling it alone would give is kept instead of being
// shown. It becomes the reason of a note, or the main message when a generic function comes closest.

// Holds a message of an attempt, with what fills its template.
struct KeptMessage
{
    unit:   u32                   // Source it is about
    id:     DiagnosticId          // Which message this is
    start:  u32                   // Byte offset of its range
    length: u32                   // Byte length of its range
    values: Array!{KeptValue}     // What its placeholders stand for
}

// Holds what a placeholder of a message stands for.
struct KeptValue
{
    name: string = ""     // Placeholder
    text: String          // Its text
}

// Tells how far a candidate goes in taking a call.
private enum Obstacle: u32
{
    Shape   = 0        // Something else than its arguments
    TooMany = 500      // The call has more arguments than it takes
    TooFew  = 1000     // The call has fewer
    Value   = 2000     // An argument does not fit its parameter
}

// Holds a candidate that does not take a call.
private struct FailedCandidate
{
    place:    u32          // Place in the order of the declarations
    function: u32          // The function
    rank:     u32          // How close it is: the higher, the closer
    obstacle: Obstacle     // What stops it
    argument: u32          // The argument at fault, for `Value`
    param:    NameId       // The parameter that it is for, or zero
    number:   u32          // Its number, from one after the receiver
    given:    String       // Its type
    messages: Array!{KeptMessage}     // The error that calling it alone gives, then its notes
}

impl KeptMessage
{
    // Returns the text of a placeholder, or nothing.
    mtd const valueOf(name: string)->string
    {
        for ref value in .values where value.name == name
        {
            return value.text
        }

        return ""
    }
}

impl Program
{
    // Returns whether the message about to be reported belongs to the attempt whose messages are kept.
    mtd const keepsMessages()->bool => .quiet != 0 and .keptLevel == .quiet

    // Keeps a message of the current attempt.
    mtd keepMessage(unit: u32, id: DiagnosticId, start, length: u32, args: Argument...)
        where ends .kept
    {
        var item = KeptMessage{unit: unit, id: id, start: start, length: length}
        for ref arg in args
        {
            item.values.add(KeptValue{arg.placeholder, arg.insertion})
        }

        .kept.add(#move item)
    }

    // Shows a message that was kept, again.
    private mtd showMessage(item: *const KeptMessage)
    {
        if not .wasReported
        {
            return
        }

        var values: Array!{DiagnosticArgument}
        values.add(DiagnosticArgument{"", ""})
        for ref value in item.values
        {
            values.add(DiagnosticArgument{value.name, value.text})
        }

        .addNote(item.unit, item.id, item.start, item.length, values.toSlice())
        .units[.notedUnit].diagnostics().items.backPtr().isBare = item.id == .SemaNoteGenericInstantiatedWith
    }
}

// Reports that none of the functions of a name takes a call.
func rejectOverloads(body: *Body, site: *CallSite, name: string, node: NodeId, candidates: [..] const u32)->Operand
{
    const MaxNotes = 5_u64
    let program = body.program
    if program.quiet != 0 and not program.keepsMessages()
    {
        return body.reject(.SemaErrNoOverloadMatch, node, {"sym", name})
    }

    var failed: Array!{FailedCandidate}
    for index, i in candidates where program.function(index).symbol != 0
    {
        var item = FailedCandidate{place: cast(u32, i)}
        if tryCandidate(body, site, index, ref item)
        {
            failed.add(#move item)
        }
    }

    // The closest one comes first, then the first one that is declared.
    failed.sort(func(a, b) => a.rank != b.rank ? (a.rank > b.rank ? -1 : 1) : a.place < b.place ? -1 : 1)
    for ref item in failed where item.rank == failed[0].rank and isGenericFailure(item)
    {
        return rejectGeneric(body, item)
    }

    body.report(.SemaErrNoOverloadMatch, node, {"sym", name})
    for ref item, i in failed
    {
        if i == MaxNotes
        {
            body.report(.SemaNoteTooManyOverloads, node, {"value", Format.toString("%", failed.count - i)})
            break
        }

        noteFailed(body, site, node, item)
    }

    return Operand.error()
}

// Returns whether a function takes the arguments of a call, which has the right number of them. Errors in the arguments
// themselves are no reason to look at the other functions.
func takesArguments(body: *Body, site: *CallSite, index: u32)->bool
{
    let info    = body.program.function(index)
    let isPlain = info.generic == 0 and not info.hasConstraints and not hasForward(body.program, index)
    if not evaluateArguments(body, site) or isPlain and acceptsArguments(body, site, index)
    {
        return true
    }

    var item: FailedCandidate
    return not tryCandidate(body, site, index, ref item)
}

// Returns whether a function has a parameter declared with `#fwd`.
func hasForward(program: *const Program, index: u32)->bool
{
    for ref param in program.paramsOf(index) where param.isForward
    {
        return true
    }

    return false
}

// Returns whether a call lends a variable that cannot be copied to a parameter declared with `#fwd`.
func copiesUnique(body: *Body, site: *CallSite, index: u32)->bool
{
    var order: Array!{u32}
    if not hasForward(body.program, index) or not matchArguments(body, site, index, ref order)
    {
        return false
    }

    for ref param, i in body.program.paramsOf(index) where param.isForward and order[i] != NoValue
    {
        let value = site.arguments[order[i]].value
        if value.kind == .Place and
           value.flags & (OperandFlags.Moved | .Owned | .Temporary) == .Zero and
           lifetimeOf(body.program, value.type) & .Unique
        {
            return true
        }
    }

    return false
}

// Finds what stops a candidate. Returns false when nothing does.
private func tryCandidate(body: *Body, site: *CallSite, index: u32, result: *FailedCandidate)->bool
{
    let program = body.program
    let mark    = body.builder.mark()
    let level   = program.keptLevel
    let hushed  = beginAttempt(program)
    var outer   = #move program.kept
    program.keptLevel = program.quiet
    program.kept      = {}
    result.function   = index
    findObstacle(body, site, result)
    result.messages   = #move program.kept
    result.rank       = cast(u32, result.obstacle) + result.argument
    program.kept      = #move outer
    program.keptLevel = level
    endAttempt(program, hushed)
    body.builder.rewind(mark)
    return not result.messages.isEmpty()
}

// Calls a candidate alone, whose first error tells what stops it.
private func findObstacle(body: *Body, site: *CallSite, result: *FailedCandidate)
{
    let program = body.program
    var order: Array!{u32}
    result.obstacle = .Value
    if not matchArguments(body, site, result.function, ref order)
    {
        discard reportMismatch(body, result.function, site, ref order)
        switch program.kept.isEmpty() ? DiagnosticId.SemaErrNoOverloadMatch : program.kept[0].id
        {
        case .SemaErrTooManyArguments:
            result.obstacle = .TooMany
            result.argument = program.function(result.function).paramCount

        case .SemaErrTooFewArguments:
            result.obstacle = .TooFew
            result.argument = cast(u32, site.arguments.count)

        default:
            break
        }

        return
    }

    let index = specializeFor(body, result.function, site)
    if index == NoValue
    {
        result.argument = argumentAt(body, site, program.kept.toSlice())
        return
    }

    result.function = index
    let info   = deref program.function(index)
    let callee = program.symbols[info.symbol].name
    let owner  = signalOwner(body, site, index)
    for i in info.paramCount
    {
        var param = deref ref program.params[info.firstParam + i]
        if order[i] == NoValue or
           isForwarded(site, order[i], param) or
           body.kindOf(param.type) == .Code
        {
            continue
        }

        let isOpen = param.isVariadic and body.typeOf(param.type).flags & .Open != .Zero
        param.type = param.isVariadic ? body.typeOf(param.type).element : param.type
        let last = param.isVariadic ? cast(u32, site.arguments.count - 1) : order[i]
        for j in order[i] to last
        {
            let argument = ref site.arguments[j]
            if argument.isCode or argument.value.kind == .Code
            {
                continue
            }

            result.argument = j
            result.param    = param.name
            result.number   = site.hasReceiver ? j : j + 1
            result.given    = givenText(body, argument)
            let type    = signalType(body, param.type, owner, argument.value)
            let value   = argument.isEvaluated ? argument.value : evaluateArgument(body, argument.node, type)
            let context = CastContext{role: .Argument, isTrial: not site.fillsLanes, isOpen: isOpen, name: param.name, callee: callee, index: result.number}
            let isGiven = j == 0 and site.hasReceiver
            let given   = isGiven
                          ? convertReceiver(body, value, type, site.calleeNode, index)
                          : convert(body, value, type, argument.node, context)
            if given.isError() or passValue(body, given, ref param, argument.node).isError()
            {
                return
            }
        }
    }
}

// Returns the type of an argument, which a literal takes from its parameter.
private func givenText(body: *Body, argument: *const CallArgument)->String
{
    let node = argument.isEvaluated ? 0_u32 : insideParens(body.tree(), argument.node)
    switch node == 0 ? AstKind.Invalid : body.tree().kindOf(node)
    {
    case .ArrayLiteral:
        return "array literal"

    case .StructLiteral:
        return "struct literal"

    default:
        let isType = isInfoPointer(body.program, argument.value.type) and
                     argument.node != 0 and
                     evaluateQuietly(body, argument.node).kind == .Type
        return isType ? Format.toString("typeinfo(%)", body.program.typeName(evaluateQuietly(body, argument.node).type)) : body.program.typeName(argument.value.type)
    }
}

// Returns the argument that a message is about, or the first one.
private func argumentAt(body: *Body, site: *const CallSite, messages: [..] const KeptMessage)->u32
{
    for ref argument, i in site.arguments where argument.node != 0 and messages.count != 0
    {
        var first, last = 0_u32
        body.program.extentOf(body.unit, argument.node, ref first, ref last)
        if body.program.units[body.unit].syntax.tokens.items[first].start == messages[0].start
        {
            return cast(u32, i)
        }
    }

    return 0
}

// ------------------------------------------------------------------------------------------------
// Texts

// Returns whether what stops a candidate is that it has no instance for the call.
private func isGenericFailure(item: *const FailedCandidate)->bool
{
    switch item.messages[0].id
    {
    case .SemaErrGenericTypeDeductionConflict, .SemaErrGenericValueDeductionConflict,
         .SemaErrGenericParameterNotDeduced, .SemaErrFunctionWhereFailed,
         .SemaErrFunctionWhereNotBool, .SemaErrFunctionWhereNotConst:
        return true

    default: return false
    }
}

// Tells why a generic function has no instance, after the name of the function.
private func genericReason(item: *const FailedCandidate)->String
{
    let error  = ref item.messages[0]
    let param  = error.valueOf("value")
    let before = error.valueOf("prev-index")
    let number = error.valueOf("index")
    switch error.id
    {
    case .SemaErrGenericTypeDeductionConflict:  return Format.toString("generic parameter '%' is deduced as '%' by argument %, but as '%' by argument %", param, error.valueOf("type"), before, error.valueOf("requested-type"), number)
    case .SemaErrGenericValueDeductionConflict: return Format.toString("generic parameter '%' is deduced as % by argument %, but as % by argument %", param, error.valueOf("left"), before, error.valueOf("right"), number)
    case .SemaErrGenericParameterNotDeduced:    return Format.toString("generic parameter '%' cannot be deduced from this call and needs to be specified explicitly", param)
    default: break
    }

    var arguments: String
    var constraint = "its 'when' constraint"
    for ref note in item.messages
    {
        if note.id == .SemaNoteGenericInstantiatedWith
        {
            arguments = Format.toString(" for generic arguments '%'", note.valueOf("values"))
        }

        if note.id == .SemaNoteGenericWhereDeclaredHere
        {
            constraint = note.valueOf("value")
        }
    }

    switch error.id
    {
    case .SemaErrFunctionWhereNotBool:  return Format.toString("its 'when' constraint has type '%' instead of 'bool'%", error.valueOf("type"), arguments)
    case .SemaErrFunctionWhereNotConst: return Format.toString("its 'when' constraint is not a compile-time constant%", arguments)
    default: return Format.toString("its constraint '%' evaluated to false%", constraint, arguments)
    }
}

// Reports the generic function that comes closest to take the call.
private func rejectGeneric(body: *Body, item: *const FailedCandidate)->Operand
{
    let program = body.program
    let error   = ref item.messages[0]
    let name    = program.names.get(program.symbols[program.function(item.function).symbol].name)
    program.reportAt(error.unit, .SemaErrGenericFunctionInstantiationFailed, error.start, error.length, {"sym", name}, {"what", genericReason(item)})
    for i in 1 until item.messages.count
    {
        program.showMessage(ref item.messages[i])
    }

    return Operand.error()
}

// Tells in a note what stops a candidate.
private func noteFailed(body: *Body, site: *const CallSite, node: NodeId, item: *const FailedCandidate)
{
    let program = body.program
    let error   = ref item.messages[0]
    let info    = deref program.function(item.function)
    let name    = program.names.get(program.symbols[info.symbol].name)
    let shape   = signatureOf(program, item.function)
    switch item.obstacle
    {
    case .TooMany:
        program.reportAt(error.unit, .SemaNoteOverloadCandidateTooManyArguments, error.start, error.length, {"sym", shape}, {"what", error.valueOf("what")}, {"value", error.valueOf("value")})
        return

    case .TooFew:
        let param = error.valueOf("param")
        if param.count != 0
        {
            body.report(.SemaNoteOverloadCandidateTooFewArguments, node, {"sym", shape}, {"what", error.valueOf("what")}, {"value", error.valueOf("value")}, {"param", param})
        }
        else
        {
            body.report(.SemaNoteOverloadCandidateTooFewArguments, node, {"sym", shape}, {"what", error.valueOf("what")}, {"value", error.valueOf("value")})
        }

        return

    default:
        break
    }

    if isGenericFailure(item)
    {
        program.reportAt(error.unit, .SemaNoteOverloadCandidateFailed, error.start, error.length, {"sym", name}, {"what", genericReason(item)})
        return
    }

    let isReceiver = item.argument == 0 and site.hasReceiver
    let param      = program.names.get(item.param)
    let number     = Format.toString("%", item.number)
    let goal       = error.valueOf("requested-type")
    let isLiteral  = item.given == "array literal"
    let isType     = item.given.startsWith("typeinfo(")
    let isPlain    = error.id == .SemaErrCannotCast or isLiteral and (goal.count < 4 or goal[0 until 4] != "[..]")
    if isPlain and not isReceiver and goal.count != 0 and param.count != 0
    {
        program.reportAt(error.unit,
                         .SemaNoteOverloadCandidateArgumentType,
                         error.start,
                         error.length,
                         {"sym", name},
                         {"param", param},
                         {"requested-type", goal},
                         {"index", number},
                         {"type", isLiteral or isType ? item.given : error.valueOf("type")})
        return
    }

    var reason: String
    switch error.id
    {
    case .SemaErrFwdNotCopyable, .SemaErrMoveArgNotCopyable:
        if error.id == .SemaErrFwdNotCopyable
        {
            // Such a parameter stands for two functions.
            let copied = Format.toString("its '#fwd' parameter '%' cannot take a copy of non-copyable type '%' unless the value is passed with '#move'", param, item.given)
            program.reportAt(error.unit, .SemaNoteOverloadCandidateFailed, error.start, error.length, {"sym", shape}, {"what", copied})
        }

        reason = Format.toString("its '#move' parameter '%' cannot take a copy of non-copyable type '%' unless the value is passed with '#move'", param, item.given)

    case .SemaErrMoveArgParamNotMove:
        reason = Format.toString("its pointer parameter '%' cannot take a '#move' argument", param)

    default:
        reason = reasonOf(error, isLiteral ? item.given.toString() : "")
        if param.count != 0
        {
            reason = isReceiver
                     ? Format.toString("parameter '%' cannot accept the receiver: %", param, reason)
                     : Format.toString("parameter '%' cannot accept argument %: %", param, number, reason)
        }
    }

    program.reportAt(error.unit, .SemaNoteOverloadCandidateFailed, error.start, error.length, {"sym", isReceiver ? shape : name}, {"what", reason})
}

// Returns the text of an error without the call and the argument, which the note around it tells.
//
// `given` replaces the type of the argument, unless it is empty.
func reasonOf(error: *const KeptMessage, given: string)->String
{
    var values: Array!{DiagnosticArgument}
    var list:   DiagnosticList
    const CallNames = ["index", "param", "receiver-fn", "sym"]

    // Such a name can also be what the error is about, and no other text of it does without.
    var hidden = CallNames.count
    for
    {
        values.clear()
        values.add(DiagnosticArgument{"", ""})
        for ref value in error.values where not Slice.contains(CallNames[0 until hidden], value.name)
        {
            values.add(DiagnosticArgument{value.name, given.count != 0 and value.name == "type" ? given : value.text.toString()})
        }

        if hidden == 0 or fillsMessage(error.id, values.toSlice())
        {
            break
        }

        hidden -= 1
    }

    list.report(error.id, 0, 0, values.toSlice())
    let item         = ref list.items[0]
    var text: String = item.part(0).text
    for i in 1 until item.partCount() where item.part(i).severity != .Help
    {
        text.append("; ")
        text.append(item.part(i).text)
    }

    return text
}

// Returns a function as it is declared, such as `func(x: s32)->bool`.
func signatureOf(program: *const Program, index: u32)->String
{
    let info   = deref ref program.functions[index]
    var result = String.from(info.isMethod ? "mtd(" : "func(")
    for ref param, i in program.paramsOf(index)
    {
        result.append(i != 0 ? ", " : "")
        result.append(param.isMe ? "me" : program.names.get(param.name))
        result.append(": ")
        result.append(program.typeName(param.type).toString())
    }

    result.append(")")
    if info.returnType != Native.Void and info.returnType != Native.Invalid
    {
        result.append("->")
        result.append(program.typeName(info.returnType, inReturnType: true).toString())
    }

    result.append(info.isFallible ? " fail" : "")
    return result
}
