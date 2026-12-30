#global internal
#global namespace Semantic

using Core

// Compares two strings. A null one is equal to an empty one.
private func lowerStringCmp(body: *Body, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    return callPair(body, node, list, values, body.program.types.withFlags(Native.String, .Maybe), "equalTexts")
}

// Calls the function `name` of the library with two values, both of type `type`.
private func callPair(body: *Body, node: NodeId, list: [..] const u32, values: *Array!{Operand}, type: TypeId, name: string)->Operand
{
    let left  = convert(body, values[0], type, list[0])
    let right = convert(body, values[1], type, list[1])
    return left.isError() or right.isError() ? Operand.error() : callLibrary(body, name, [left, right], node)
}

// Returns whether an intrinsic computes a number from numbers, and thus also works on each lane of a vector.
private func isOnNumbers(kind: IntrinsicKind)->bool
{
    switch kind
    {
    case .Min, .Max, .Abs, .Sqrt, .Floor, .Ceil, .Round, .Trunc, .Pow, .Sin, .Cos, .Tan, .ASin,
         .ACos, .ATan, .ATan2, .Sinh, .Cosh, .Tanh, .Exp, .Exp2, .Log, .Log2, .Log10, .MulAdd,
         .FusedMulAdd, .Rol, .Ror, .CountOnes, .TrailingZeros, .LeadingZeros, .ByteSwap:
        return true

    default: return false
    }
}

// Lowers a call to an intrinsic on numbers.
func lowerNumber(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    switch kind
    {
    case .Min, .Max: return lowerExtreme(body, node, list, values[0], values[1], kind == .Max)
    case .Abs:       return lowerAbs(body, node, values[0])
    case .Rol, .Ror, .CountOnes, .TrailingZeros, .LeadingZeros, .ByteSwap: return lowerBits(body, kind, node, list, values)
    default:         return lowerMath(body, kind, node, list, values)
    }
}

// Returns whether what lowers an intrinsic says itself which addresses are proven. Any other one that gets an address without a bound, or without a
// type, is for trusted code.
private func judgesAddresses(kind: IntrinsicKind)->bool
{
    switch kind
    {
    case .MakeSlice, .MakeString, .MakeAny, .MakeInterface,
         .MemCpy, .MemMove, .MemSet, .MemCmp, .MulWide, .X64CpuId,
         .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicXchg, .AtomicCmpXchg, .AtomicGet, .AtomicSet:
        return true

    // The processor drops an address that it cannot follow.
    case .Prefetch: return true
    default:        return false
    }
}

// Checks a call written `Swag.name(...)` and writes the code it stands for.
func evaluateIntrinsic(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    // Consume this before evaluating any arguments, which can include other comparisons.
    let needsOrder = body.zeroTested != node
    body.zeroTested = 0
    let tree   = body.tree()
    let isWide = tree.kindOf(node) == .IntrinsicCallExpr
    let list   = isWide
                 ? tree.childList(node, Slot.IntrinsicCallExpr.Arguments)
                 : tree.childList(node, Slot.IntrinsicCall.Arguments)
    let kind  = IntrinsicKind.fromName(body.program.tokenText(body.unit, tree.node(node).token))
    let known = runtimeFunction(body.program, kind, body.program.tokenText(body.unit, tree.node(node).token))
    if known != 0
    {
        var site = CallSite{node: node, calleeNode: node, destination: body.destination}
        body.destination = {}
        addValues(body, ref site, list)
        return callFunctions(body, known, 0, ref site)
    }

    body.destination = {}
    if kind == .Prove
    {
        return lowerProof(body, node, list)
    }

    if kind == .Check or kind == .Assert or kind == .Require
    {
        var given: GivenAssertion
        if not readAssertion(body, node, list, ref given)
        {
            return Operand.error()
        }

        return kind == .Check ? lowerCheck(body, node, ref given) : lowerAssert(body, node, ref given, kind == .Require)
    }

    if kind == .Print
    {
        // Every value is computed before the first one is printed.
        var printed: Array!{Operand}
        for child in list
        {
            printed.add(body.detach(settle(body, evaluateItem(body, child), child)))
        }

        for child, i in list
        {
            lowerPrint(body, child, printed[i])
        }

        return Operand.nothing()
    }

    if kind == .ShaderLink
    {
        return lowerShaderLink(body, node, list[0], list[1], list.count == 3 ? list[2] : 0)
    }

    if kind == .ShaderOf
    {
        return lowerShaderOf(body, list[0], list.count >= 2 ? list[1] : 0, list.count == 3 ? list[2] : 0)
    }

    if isVectorIntrinsic(kind)
    {
        return lowerVector(body, kind, node, list)
    }

    var values: Array!{Operand}
    var isWrong = false
    for child in list
    {
        if kind == .TypeCmp and values.count == 2
        {
            // Its type gives a meaning to the third one.
            break
        }

        if tree.kindOf(child) == .NamedArgument
        {
            return body.unsupported(child, "a named argument here")
        }

        let takesType = kind == .MakeAny and values.count == 1 or kind == .MakeInterface and values.count != 0 or kind == .TypeCmp or kind == .TableOf
        values.add(body.detach(takesType ? evaluateItem(body, child) : evaluateValue(body, child, expected)))
        isWrong = isWrong or values.back().isError()
    }

    if isWrong
    {
        return Operand.error()
    }

    body.locate(node)
    if not judgesAddresses(kind)
    {
        for value, i in values where kind == .SetContext or isOpenAddress(ref body.program.types, value.type)
        {
            // Every later call reads a context.
            markRaw(body, .Address, list[i])
        }
    }

    if isOnNumbers(kind)
    {
        return isVector(body.program, values[0].type)
               ? lowerNumberVector(body, kind, node, list, ref values)
               : lowerNumber(body, kind, node, list, ref values)
    }

    switch kind
    {
    case .MakeSlice, .MakeString:
        return lowerView(body, kind, node, list, ref values)

    case .MemCpy, .MemMove, .MemSet, .MemCmp:
        return lowerMemory(body, kind, node, list, ref values, needsOrder)

    case .Prefetch:
        return lowerPrefetch(body, node, values[0])

    case .Breakpoint:
        body.builder.emit({op: .Breakpoint, dst: NoValue, a: NoValue, b: NoValue})
        return Operand.nothing()

    case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor,
         .AtomicXchg, .AtomicCmpXchg, .AtomicGet, .AtomicSet:
        return lowerAtomic(body, kind, node, list, ref values)

    case .KindOf:
        return lowerKindOf(body, values[0], list[0], node)

    case .MakeAny:
        return lowerMakeAny(body, values[0], values[1], list[0], list[1])

    case .MakeInterface:
        return lowerMakeInterface(body, values[0], values[1], values[2], list)

    case .TableOf:
        return lowerTableOf(body, node, list, ref values)

    case .TypeCmp:
        return lowerTypeCmp(body, node, list, ref values)

    case .X64CpuId, .X64ReadXcr0:
        return lowerCpu(body, kind, node, list, ref values)

    case .Compiler where not body.program.hasRuntime:
        return lowerCompiler(body, node)

    case .MulWide:
        return lowerMulWide(body, node, list, ref values)

    case .GetContext, .SetContext, .ProcessInfo, .Args, .Jit, .RtFlags, .Panic, .SafetyPanic:
        return lowerContext(body, kind, node, list, ref values)

    case .Compiler, .Modules where body.program.units[body.unit].isOwn:
        return lowerContext(body, kind, node, list, ref values)

    case .CompilerError, .CompilerWarning:
        return lowerContext(body, kind, node, list, ref values)

    case .StringCmp:
        return lowerStringCmp(body, node, list, ref values)

    default:
        return body.unsupported(node, "this intrinsic")
    }
}

// Evaluates `Swag.tableOf(type, Interface)`.
private func lowerTableOf(body: *Body, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    return callPair(body, node, list, values, infoPointer(body.program), "tableOf")
}

// Evaluates `Swag.typeCmp(left, right, how)`.
private func lowerTypeCmp(body: *Body, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let program = body.program
    let type    = program.types.withFlags(infoPointer(program), .Maybe)
    let left    = convert(body, values[0], type, list[0])
    let right   = convert(body, values[1], type, list[1])
    let how     = evaluateValue(body, list[2], runtimeType(program, "TypeCmpFlags"))
    let flags   = convert(body, how, runtimeType(program, "TypeCmpFlags"), list[2])
    if left.isError() or right.isError() or flags.isError()
    {
        return Operand.error()
    }

    return callLibrary(body, "compareTypes", [left, right, flags], node)
}

// Multiplies two 64-bit integers and adds up to two others, and gives the 128 bits of the result.
private func lowerMulWide(body: *Body, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    var arguments: Array!{Operand}
    var isWrong = false
    let last    = values.count - 1
    for i in last
    {
        arguments.add(convert(body, values[i], Native.U64, list[i]))
        isWrong = isWrong or arguments.back().isError()
    }

    let target = body.program.types.pointerTo(Native.U64)
    let high   = convert(body, values[last], target, list[last])
    if isWrong or high.isError()
    {
        return Operand.error()
    }

    // Without anything to add, the two halves are operations of their own.
    if arguments.count == 2
    {
        body.locate(node)
        let builder = ref body.builder
        let left    = body.scalar(arguments[0])
        let right   = body.scalar(arguments[1])
        let address = body.scalar(high)
        let top     = builder.compute(.MulHigh, .I64, left, right)
        let low     = builder.compute(.Mul, .I64, left, right)
        builder.store(.I64, address, 0, top)
        return Operand.value(Native.U64, low)
    }

    while arguments.count < 4
    {
        arguments.add(Operand.constant(Native.U64, 0))
    }

    arguments.add(high)
    return callLibrary(body, "multiplyWide", arguments.toSlice(), node)
}

// Returns whether a source of the program names `errorAllocator`, where the messages of the errors are made.
func makesMessages(program: *Program)->bool
{
    scanSources(program)
    return program.makesMessages
}

// Returns whether a source of the program names `Swag.catchPanic`, which gives the message of a panic.
func catchesPanics(program: *Program)->bool
{
    scanSources(program)
    return program.readsPanics
}

// Returns whether the writes to the values that a call uses are looked for, everywhere or where a source states it.
func asksBorrows(program: *Program)->bool
{
    if program.checks & .ValueBorrow
    {
        return true
    }

    scanSources(program)
    return program.asksBorrows or program.checks & .ValueBorrow
}

// Looks for these names in the sources added since the last time.
private func scanSources(program: *Program)
{
    while program.scanned < program.units.count
    {
        let unit = ref program.units[program.scanned]
        program.scanned += 1
        if unit.isOwn
        {
            continue
        }

        scanText(program, unit.source.text(), unit.isLazy)
    }
}

// Looks for these names in a source, which the program can receive later.
func scanText(program: *Program, text: string, isLazy: bool)
{
    let bytes = cast([..] const u8, text)
    program.asksBorrows   = program.asksBorrows or not isLazy and Utf8.contains(bytes, "ValueBorrow")
    program.readsPanics   = program.readsPanics or not isLazy and Utf8.contains(bytes, "catchPanic")
    program.makesMessages = program.makesMessages or Utf8.contains(bytes, "errorAllocator")
}

// Returns whether an assertion that fails can only be a trap: what reports the other ones is not there.
func stopsAlone(body: *const Body)->bool
{
    let program = body.program
    return program.hasRuntime or program.units[body.unit].isOwn and program.library.processUnit == 0
}

// Holds what an assertion receives, or zero.
struct GivenAssertion
{
    value: NodeId     // Condition
    text:  NodeId     // Message
    place: NodeId     // Location to report
}

// Finds what an assertion receives, by position or by name, or reports what is wrong.
private func readAssertion(body: *Body, node: NodeId, list: [..] const u32, given: *GivenAssertion)->bool
{
    let tree    = body.tree()
    let program = body.program
    let called  = program.tokenText(body.unit, tree.node(node).token)
    for child, i in list
    {
        let isNamed = tree.kindOf(child) == .NamedArgument
        let name    = isNamed ? program.names.get(body.nameOf(child)) : i == 0 ? "value" : i == 1 ? "message" : "loc"
        var place   = ref given.value
        switch name
        {
        case "value":
            break

        case "message":
            place = ref given.text

        case "loc":
            place = ref given.place

        default:
            discard body.reject(.SemaErrNamedArgumentUnknown, child, {"value", name}, {"sym", called})
            return false
        }

        if deref place != 0
        {
            discard body.reject(.SemaErrNamedArgumentDuplicate, child, {"value", name}, {"sym", called})
            return false
        }

        deref place = isNamed ? tree.child(child, Slot.NamedArgument.Value) : child
    }

    if given.value == 0
    {
        discard body.reject(.SemaErrTooFewArguments,
                            node,
                            {"sym", called},
                            {"param", "value"},
                            {"what", "1 argument"},
                            {"value", Format.toString("%", list.count)})
        return false
    }

    return true
}

// Lowers what follows the condition of an assertion or of a check, which only runs when it fails.
//
// An assertion without a text only needs the trap that follows: its place gives the condition.
func lowerMessage(body: *Body, node: NodeId, given: *const GivenAssertion, kind: MessageKind, checkEffects = false)
{
    let program = body.program
    let facts   = saveFacts(body)
    let mark    = body.defers.count
    let type    = program.types.withFlags(Native.String, .Maybe)
    let isCheck = kind == .Check
    var message = convert(body, Operand.constant(Native.Null, 0), type, node)
    if given.text != 0
    {
        let before = body.builder.mark()
        message   = convert(body, evaluateValue(body, given.text, Native.String), type, given.text)
        if checkEffects
        {
            keepAssertionOperand(body, given.text, before)
        }
    }
    else if isCheck
    {
        let unit = ref program.units[body.unit]
        message = convert(body, program.stringOperand(conditionOf(unit.source, ref unit.syntax.tokens, body.tree().node(node).token)), type, node)
    }

    let isGiven = not stopsAlone(body) and (given.text != 0 or given.place != 0 or isCheck)
    let before  = body.builder.mark()
    var place   = given.place != 0 ? evaluateValue(body, given.place) : Operand.nothing()
    if checkEffects and given.place != 0
    {
        keepAssertionOperand(body, given.place, before)
    }
    if isGiven and not message.isError() and not place.isError()
    {
        discard isCheck ? loadVerdict(program) : loadProcess(program)
        let at = given.place != 0 ? given.place : node
        place = convert(body, given.place != 0 ? place : expressionLocation(body, node), locationType(program), at)
        body.locate(node)
        let host = Operand.value(Native.U64, hostContext(body))
        let rank = Operand.constant(Native.U32, cast(u64, kind))
        if not place.isError()
        {
            discard isCheck
                    ? callLibrary(body, "__failCheck", [host, message, place], node)
                    : callLibrary(body, "__failWith", [host, rank, message, place], node)
        }
    }

    if isGiven and isCheck
    {
        finishTemporaries(body, mark)
    }

    // Otherwise the program stops here: nothing is dropped.
    discard setAside(body, mark)
    restoreFacts(body, ref facts)
}

// Writes a step that the checkers of a strict source prove. It stops the program elsewhere, where nothing does.
private func lowerProof(body: *Body, node: NodeId, list: [..] const u32)->Operand
{
    var given: GivenAssertion
    if not readAssertion(body, node, list, ref given)
    {
        return Operand.error()
    }

    let builder = ref body.builder
    let first   = builder.target.code.count
    let passed  = builder.addBlock()
    let failed  = builder.addBlock()
    discard lowerCondition(body, given.value, passed, failed)
    lowerRefusal(body, node, passed, failed, first, ConditionMark{function: NoValue, node: given.value, unit: body.unit})
    applyFacts(body, given.value, true)
    return Operand.nothing()
}

// Ends a condition written as jumps to `passed` or to `failed`: stops in the second block, and goes on in the first one.
func lowerRefusal(body: *Body, node: NodeId, passed, failed: u32, first: u64, mark: ConditionMark)
{
    let program = body.program
    let builder = ref body.builder
    beginAfter(builder, failed)
    if not builder.isDead
    {
        body.locate(node)
        if not mark.isGiven and not stopsAlone(body)
        {
            let text   = textOnLine(program, mark.unit, mark.node)
            let facts  = saveFacts(body)
            let start  = body.defers.count
            let type   = program.types.withFlags(Native.String, .Maybe)
            let reason = mark.function == NoValue
                         ? String.from(text)
                         : Format.toString("'%' needs '%'", program.simpleName(program.function(mark.function).symbol), text)
            discard loadProcess(program)
            let message = convert(body, program.stringOperand(reason.toString()), type, node)
            let place   = convert(body, expressionLocation(body, node), locationType(program), node)
            let host    = Operand.value(Native.U64, hostContext(body))
            let rank    = Operand.constant(Native.U32, cast(u64, MessageKind.Assertion))
            if not message.isError() and not place.isError()
            {
                discard callLibrary(body, "__failWith", [host, rank, message, place], node)
            }

            discard setAside(body, start)
            restoreFacts(body, ref facts)
        }

        if not builder.isDead
        {
            builder.trap(.Assert)
            builder.markCondition(mark, first)
        }
    }

    // The code that follows is never said to be out of reach.
    if builder.isReached(passed)
    {
        beginAfter(builder, passed)
    }
    else
    {
        builder.beginFree(passed)
    }
}

private func lowerAssert(body: *Body, node: NodeId, given: *const GivenAssertion, isRequired: bool)->Operand
{
    if not isRequired
    {
        warnAssertInTest(body, node)
    }

    let builder = ref body.builder
    let isKept  = isRequired or body.has(.Assert)
    let mark    = builder.mark()
    let passed  = builder.addBlock()
    let failed  = builder.addBlock()
    discard lowerCondition(body, given.value, passed, failed)
    if not isRequired
    {
        keepAssertionOperand(body, given.value, mark)
    }

    beginAfter(builder, failed)
    lowerMessage(body, node, given, .Assertion, not isRequired)
    if not isKept
    {
        // The arguments are checked and do not run, but the code that follows may rely on the condition.
        builder.rewind(mark)
        applyFacts(body, given.value, true)
        return Operand.nothing()
    }

    body.locate(node)
    if not builder.isDead
    {
        builder.trap(.Assert)
    }

    // The code that follows is never said to be out of reach.
    let isStopped = not builder.isReached(passed)
    if isStopped
    {
        builder.beginFree(passed)
    }
    else
    {
        beginAfter(builder, passed)
    }

    applyFacts(body, given.value, true)
    return Operand.nothing()
}

// ------------------------------------------------------------------------------------------------
// Printing

// Calls one of the native functions of the engine.
private func callRuntime(body: *Body, call: RuntimeCall, returnType: IrType, params: [..] const IrType, arguments: [..] const IrValue)->IrValue
{
    return body.builder.call(.CallHost, returnType, runtimeHost(body.program, call, returnType, params), arguments)
}

// Returns the place in the hosts of what the engine provides.
private func runtimeHost(program: *Program, call: RuntimeCall, returnType: IrType, params: [..] const IrType)->u32
{
    if program.runtimeHosts[call] == 0
    {
        var host: IrHostFunction
        host.name       = Format.toString("Swag.%", unwrap #typeof(RuntimeCall).values[cast(u8, call)].name)
        host.returnType = returnType
        host.params.add(params)
        program.module.hosts.add(#move host)
        program.runtimeHosts[call] = cast(u32, program.module.hosts.count)
    }

    return program.runtimeHosts[call] - 1
}

// Returns the first argument of the host functions, which is zero in a file.
//
// The code asks the engine for it, so that it holds no address of this process.
func hostContext(body: *Body)->IrValue
{
    let program = body.program
    if program.context == 0
    {
        return body.builder.constant(.I64, 0)
    }

    let host = runtimeHost(program, .Context, .Void, [])
    program.module.hosts[host].address = cast(*const void, program.context)
    return body.builder.compute(.HostAddress, .I64, host)
}

private func lowerPrint(body: *Body, node: NodeId, value: Operand)
{
    let builder = ref body.builder
    if value.isError()
    {
        return
    }

    body.locate(node)
    if not isInfoPointer(body.program, value.type) and isLentAddress(body, value)
    {
        lowerPrint(body, node, pointedBy(body, value, node))
        return
    }

    let family = body.kindOf(value.type)
    if family == .Any or isInfoPointer(body.program, value.type)
    {
        discard loadReflection(body.program)
        let type = body.program.types.withFlags(Native.Any, .Const)
        discard callLibrary(body, "printAny", [convert(body, value, type, node, {role: .Explicit, isOpen: true})], node)
        return
    }

    if family == .Variadic and body.typeOf(value.type).flags & .Open
    {
        discard loadReflection(body.program)
        discard callLibrary(body, "printAll", [value], node)
        return
    }

    if family == .Enum or TypeTable.isAggregate(family) or family == .Slice or family == .Void
    {
        lowerPrint(body, node, body.program.stringOperand("?"))
        return
    }

    let kind    = body.program.types.storageKind(value.type)
    let context = hostContext(body)
    if kind == .String
    {
        let parts = body.pair(value)
        let print = builder.addBlock()
        let after = builder.addBlock()
        let zero  = builder.constant(.I64, 0)
        builder.branch(builder.compare(.Eq, .I64, parts.second, zero), after, print)
        builder.begin(print)

        // Reading both ends stops on an address the program cannot use, before the host uses it.
        let last  = builder.compute(.Add, .I64, parts.first, parts.second)
        let start = builder.load(.I8, parts.first)
        let end   = builder.load(.I8, last, Swag.U64.Max)
        let proof = builder.compute(.Or, .I8, start, end)
        discard callRuntime(body, .PrintText, .Void, [.I64, .I64, .I64, .I8], [context, parts.first, parts.second, proof])
        builder.begin(after)
        return
    }

    if kind == .Bool
    {
        discard callRuntime(body, .PrintBool, .Void, [.I64, .I8], [context, body.scalar(value)])
        return
    }

    if TypeTable.isFloat(kind)
    {
        let number = body.scalar(value)
        let wide   = kind == .F64 ? number : builder.compute(.FloatToFloat, .F64, number)
        discard callRuntime(body, .PrintFloat, .Void, [.I64, .F64], [context, wide])
        return
    }

    if TypeTable.isInteger(kind) or kind == .Rune
    {
        let isSigned = TypeTable.isSigned(kind)
        let wide     = resize(body, body.scalar(value), kind == .Rune ? .U32 : kind, .I64)
        discard callRuntime(body, isSigned ? .PrintSigned : .PrintUnsigned, .Void, [.I64, .I64], [context, wide])
        return
    }

    if TypeTable.isAddress(kind)
    {
        discard callRuntime(body, .PrintAddress, .Void, [.I64, .I64], [context, body.scalar(value)])
        return
    }

    discard body.unsupported(node, "printing this type")
}

// ------------------------------------------------------------------------------------------------
// Numbers

private func lowerExtreme(body: *Body, node: NodeId, list: [..] const u32, left, right: Operand, isMax: bool)->Operand
{
    let program = body.program
    var a       = settle(body, settleBeside(body, left, right, list[0]), list[0])
    var b       = settle(body, settleBeside(body, right, a, list[1]), list[1])
    if a.isError() or b.isError()
    {
        return Operand.error()
    }

    let isNumeric = TypeTable.isNumeric(body.kindOf(a.type)) and TypeTable.isNumeric(body.kindOf(b.type))
    let type      = isNumeric ? promote(program, a.type, b.type) : Native.Invalid
    if type == Native.Invalid
    {
        return rejectOperands(body, left, right, node, list[0], list[1])
    }

    a = convert(body, a, type, list[0], {role: .Explicit})
    b = convert(body, b, type, list[1], {role: .Explicit})
    let order = compareValues(body, .SymLess, a, b, node, list[0], list[1])
    if order.isError()
    {
        return order
    }

    if order.isKnown()
    {
        return (order.bits != 0) == isMax ? b : a
    }

    if program.machine.hasLanes
    {
        let isSigned = TypeTable.isSigned(body.kindOf(type))
        return Operand.value(type, deviceNumber(body, isMax ? .Max : .Min, body.irType(type), isSigned, [body.scalar(a), body.scalar(b)]))
    }

    let builder = ref body.builder
    let first   = body.scalar(isMax ? b : a)
    let second  = body.scalar(isMax ? a : b)
    return Operand.value(type, builder.compute(.Select, body.irType(type), first, second, order.first))
}

private func lowerAbs(body: *Body, node: NodeId, value: Operand)->Operand
{
    let builder = ref body.builder
    let number  = settle(body, value, node)
    let kind    = body.kindOf(number.type)
    let isFloat = TypeTable.isFloat(kind)
    if not isFloat and not TypeTable.isInteger(kind)
    {
        return rejectArgument(body, number, node)
    }

    if number.kind == .Constant
    {
        if isFloat
        {
            return Operand.float(number.type, Math.abs(number.toFloat()))
        }

        var wide = body.program.wideOf(number)
        wide.isNegative = false
        return Operand.constant(number.type, canonicalBits(kind, wide.toBits()))
    }

    let type = body.irType(number.type)
    let bits = body.scalar(number)
    if body.program.machine.hasLanes and (isFloat or TypeTable.isSigned(kind))
    {
        return Operand.value(number.type, deviceNumber(body, .Abs, type, not isFloat, [bits]))
    }

    if isFloat
    {
        let integer = type == .F32 ? IrType.I32 : IrType.I64
        let mask    = builder.constant(integer, type == .F32 ? 0x7FFF_FFFF : Swag.U64.Max >> 1)
        let raw     = builder.compute(.And, integer, builder.compute(.BitCast, integer, bits), mask)
        return Operand.value(number.type, builder.compute(.BitCast, type, raw))
    }

    if not TypeTable.isSigned(kind)
    {
        return number
    }

    // The least number has no opposite, and stays as it is.
    let isBelow = builder.compare(.LtS, type, bits, builder.constant(type, 0))
    return Operand.value(number.type, builder.compute(.Select, type, builder.compute(.Neg, type, bits), bits, isBelow))
}

// Returns the argument of number `index` of an intrinsic as a value of a type.
func argumentAs(body: *Body, node: NodeId, type: TypeId, index: u32)->Operand
{
    return convert(body, evaluateValue(body, node, type), type, node, {role: .Argument, index: index})
}

// Returns the name of the function of the runtime that `node` calls, for a message.
private func calledName(body: *const Body, node: NodeId)->String
{
    return Format.toString("Swag.%", body.program.tokenText(body.unit, body.tree().node(node).token))
}

func rejectArgument(body: *Body, value: Operand, node: NodeId)->Operand
{
    body.report(.SemaErrNoOverloadMatch, node, {"sym", calledName(body, node)})
    body.report(.SemaNoteOperandHasType, node, {"type", body.program.typeName(value.type)})
    return Operand.error()
}

// Returns a value when it is a vector, or reports it.
func requireVector(body: *Body, value: Operand, node: NodeId)->Operand
{
    return value.isError() or isVector(body.program, value.type) ? value : rejectArgument(body, value, node)
}

// Computes a mathematical function of constants, as the code does at run time.
// Returns whether a mathematical function has no value for a known argument.
private func isOutside(kind: IntrinsicKind, values: [..] const Operand)->bool
{
    let x = values[0].toFloat()
    switch kind
    {
    case .Sqrt:
        return x < 0

    case .Log, .Log2, .Log10:
        return x <= 0

    case .ASin, .ACos:
        return x < -1 or x > 1

    case .Pow:

        // Only a whole power gives a value to a negative number, and nothing does to what is not a number.
        let y       = values[1].toFloat()
        let isWhole = Swag.floor(y) == y
        return x != x and y != 0 or y != y and x != 1 or x < 0 and x >= -Swag.F64.Max and not isWhole

    default:
        return false
    }
}

// Computes a mathematical function whose arguments are known. One without value gives a `NaN` or an
// infinity, which the function of this compiler would refuse to compute.
//
// `Swag.mulAdd` rounds its product first, whatever the build of this compiler allows.
#[Swag.StrictFloat]
func foldMath(kind: IntrinsicKind, values: [..] const Operand, isShort: bool)->f64
{
    let x         = values[0].toFloat()
    let y         = values.count > 1 ? values[1].toFloat() : 0.0_f64
    let z         = values.count > 2 ? values[2].toFloat() : 0.0_f64
    let isUnknown = x != x and
                    (kind == .Sqrt or
                     kind == .ASin or
                     kind == .ACos or
                     kind == .Log or
                     kind == .Log2 or
                     kind == .Log10)
    if isUnknown
    {
        return x
    }

    var result: f64
    switch kind
    {
    case .Sqrt:
        result = isShort ? cast(f64, Swag.sqrt(cast(f32, x))) : Swag.sqrt(x)

    case .MulAdd:
        result = isShort
                 ? cast(f64, addFloats(multiplyFloats(cast(f32, x), cast(f32, y)), cast(f32, z)))
                 : addFloats(multiplyFloats(x, y), z)

    case .FusedMulAdd:
        result = isShort ? cast(f64, fuseFloats(cast(f32, x), cast(f32, y), cast(f32, z))) : fuseFloats(x, y, z)

    case .Floor:
        result = Swag.floor(x)

    case .Ceil:
        result = Swag.ceil(x)

    case .Round:
        result = roundAway(x)

    case .Trunc:
        result = Swag.trunc(x)

    case .Pow:
        result = Swag.pow(x, y)

    case .Sin:
        result = Swag.sin(x)

    case .Cos:
        result = Swag.cos(x)

    case .Tan:
        result = Swag.tan(x)

    case .ASin:
        result = Swag.asin(x)

    case .ACos:
        result = Swag.acos(x)

    case .ATan:
        result = Swag.atan(x)

    case .ATan2:

        // The function returns the sum of two NaN, with its second argument first.
        result = x != x or y != y ? addFloats(y, x) : Swag.atan2(x, y)

    case .Sinh:
        result = Swag.sinh(x)

    case .Cosh:
        result = Swag.cosh(x)

    case .Tanh:
        result = Swag.tanh(x)

    case .Exp:
        result = Swag.exp(x)

    case .Exp2:
        result = Swag.exp2(x)

    case .Log:
        result = Swag.log(x)

    case .Log2:
        result = Swag.log2(x)

    default:
        result = Swag.log10(x)
    }

    return isShort ? cast(f64, cast(f32, result)) : result
}

// Stops the program when the argument of a mathematical function gives no value, which a `NaN` does too.
private func checkDomain(body: *Body, kind: IntrinsicKind, value: Operand, node: NodeId)
{
    let isArc = kind == .ASin or kind == .ACos
    let isLog = kind == .Log or kind == .Log2 or kind == .Log10
    if isArc or isLog or kind == .Sqrt
    {
        let name = body.program.tokenText(body.unit, body.tree().node(node).token)
        body.locate(node)
        body.builder.markValue(isArc ? .Unit : .NotNegative, body.irType(value.type), body.scalar(value), NoValue, name)
    }

    if not (body.checks & .Math) or not isArc and not isLog and kind != .Sqrt
    {
        return
    }

    let builder = ref body.builder
    let machine = body.irType(value.type)
    let number  = body.scalar(value)
    let first   = body.scalar(Operand.float(value.type, isArc ? -1 : 0))
    var isIn    = builder.compare(.LeF, machine, first, number)
    if isArc
    {
        let last = body.scalar(Operand.float(value.type, 1))
        isIn = builder.compute(.And, .I8, isIn, builder.compare(.LeF, machine, number, last))
    }

    body.locate(node)
    builder.trapWhen(builder.compare(.Eq, .I8, isIn, builder.constant(.I8, 0)), .Domain)
}

private func lowerMath(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let program = body.program
    let builder = ref body.builder
    var type    = Native.Invalid
    for i in values.count
    {
        let item = values[i]
        if TypeTable.isFloat(body.kindOf(item.type)) and (type == Native.Invalid or item.type == Native.F64)
        {
            type = item.type
        }
    }

    if type == Native.Invalid
    {
        // Both the 32-bit and the 64-bit forms accept a constant or an integer.
        let name = calledName(body, node)
        return body.reject(.SemaErrAmbiguousSymbol, node, {"what", "function name"}, {"sym", name})
    }

    var registers: Array!{IrValue}
    let machine = body.irType(type)
    var isKnown = true
    for i in values.count
    {
        values[i] = convert(body, values[i], type, list[i], {role: .Argument, index: cast(u32, i + 1)})
        if values[i].isError()
        {
            return values[i]
        }

        isKnown = isKnown and values[i].kind == .Constant
    }

    if isKnown
    {
        if isOutside(kind, values.toSlice())
        {
            let name = calledName(body, node)
            return body.reject(.SafetyErrInvalidArgument, list[0], {"sym", name})
        }

        return Operand.float(type, foldMath(kind, values.toSlice(), machine == .F32))
    }

    if program.machine.hasLanes
    {
        if machine != .F32
        {
            return body.unsupported(node, "a function on 'f64' in a shader")
        }

        for ref value in values
        {
            registers.add(body.scalar(deref value))
        }

        return Operand.value(type, deviceNumber(body, kind, machine, true, registers.toSlice()))
    }

    if kind != .Floor and
       kind != .Ceil and
       kind != .Round and
       kind != .Trunc and
       kind != .Sqrt and
       kind != .MulAdd and
       kind != .FusedMulAdd
    {
        checkDomain(body, kind, values[0], node)
        let result = callMath(body, program.tokenText(body.unit, body.tree().node(node).token), type, values.toSlice(), node)
        if kind == .Pow and not result.isError() and body.checks & .Math
        {
            let number = body.scalar(result)
            let isKept = builder.compare(.EqF, machine, number, number)
            body.locate(node)
            builder.trapWhen(builder.compare(.Eq, .I8, isKept, builder.constant(.I8, 0)), .Domain)
            return Operand.value(type, number)
        }

        return result
    }

    for ref value in values
    {
        registers.add(body.scalar(deref value))
    }

    if kind == .Sqrt
    {
        checkDomain(body, kind, Operand.value(type, registers[0]), node)
        return Operand.value(type, builder.compute(.SqrtF, machine, registers[0]))
    }

    if kind == .FusedMulAdd
    {
        return Operand.value(type, builder.compute(.MulAddF, machine, registers[0], registers[1], registers[2]))
    }

    if kind == .MulAdd
    {
        // Two roundings, whatever the build allows.
        let product = builder.compute(.MulF, machine, registers[0], registers[1], imm: RoundedFloat)
        return Operand.value(type, builder.compute(.AddF, machine, product, registers[2], imm: RoundedFloat))
    }

    let op: IrOp = kind == .Floor ? .FloorF : kind == .Ceil ? .CeilF : kind == .Round ? .RoundF : .TruncF
    return Operand.value(type, builder.compute(op, machine, registers[0]))
}

// Computes an operation on the bits of a constant of `width` bits.
private func foldBits(kind: IntrinsicKind, bits, count: u64, width: u32)->u64
{
    let mask = width == 64 ? Swag.U64.Max : (1_u64 << width) - 1
    switch kind
    {
    case .CountOnes:     return Swag.countOnes(bits)
    case .TrailingZeros: return bits == 0 ? width : Swag.trailingZeros(bits)
    case .LeadingZeros:  return bits == 0 ? width : Swag.leadingZeros(bits) - (64 - width)
    case .ByteSwap:      return Swag.byteSwap(bits) >> (64 - width)
    case .Rol:           return count == 0 ? bits : ((bits << count) | (bits >> (width - count))) & mask
    default:             return count == 0 ? bits : ((bits >> count) | (bits << (width - count))) & mask
    }
}

private func lowerBits(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let builder = ref body.builder
    let value   = settle(body, values[0], list[0], true)
    let family  = body.kindOf(value.type)
    if not TypeTable.isInteger(family) or TypeTable.isSigned(family)
    {
        return rejectArgument(body, value, node)
    }

    if value.kind == .Constant and (values.count == 1 or values[1].kind == .Constant)
    {
        let count = values.count == 1 ? 0_u64 : values[1].bits & (bitWidth(family) - 1)
        return Operand.constant(value.type, foldBits(kind, value.bits, count, bitWidth(family)))
    }

    let type  = body.irType(value.type)
    let width = bitWidth(family)
    let bits  = body.scalar(value)
    if kind == .Rol or kind == .Ror
    {
        let count = convert(body, values[1], Native.U8, list[1], {role: .Explicit})
        if count.isError()
        {
            return count
        }

        let mask   = builder.constant(type, width - 1)
        let amount = builder.compute(.And, type, resize(body, body.scalar(count), .U8, type), mask)
        let back   = builder.compute(.And, type, builder.compute(.Neg, type, amount), mask)
        let left   = builder.compute(.Shl, type, bits, kind == .Rol ? amount : back)
        let right  = builder.compute(.ShrU, type, bits, kind == .Rol ? back : amount)
        return Operand.value(value.type, builder.compute(.Or, type, left, right))
    }

    // The machine counts in 32 bits at least.
    let machine = type == .I64 ? IrType.I64 : .I32
    let extra   = width < 32 ? 32 - width : 0
    var wide    = resize(body, bits, family, machine)
    var op      = IrOp.CountOnes
    switch kind
    {
    case .CountOnes:
        break

    case .TrailingZeros:

        // The bit after the last one stops the count.
        op   = .TrailingZeros
        wide = extra ? builder.compute(.Or, .I32, wide, builder.constant(.I32, 1_u64 << width)) : wide

    case .LeadingZeros:
        op = .LeadingZeros

    default:
        op = .SwapBytes
    }

    var result = builder.compute(op, machine, wide)
    if extra and op == .LeadingZeros
    {
        result = builder.compute(.Sub, .I32, result, builder.constant(.I32, extra))
    }
    else if extra and op == .SwapBytes
    {
        result = builder.compute(.ShrU, .I32, result, builder.constant(.I32, extra))
    }

    return Operand.value(value.type, type == machine ? result : builder.compute(.Truncate, type, result))
}

// ------------------------------------------------------------------------------------------------
// Memory

private func lowerView(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let types  = ref body.program.types
    let record = deref types.get(values[0].type)
    if not TypeTable.isAddress(record.kind) or record.kind == .Function
    {
        return body.reject(.SemaErrExpectedTypeFam, list[0], {"type", body.program.typeName(values[0].type)}, {"a-requested-type-fam", "a pointer"})
    }

    if kind == .MakeString and record.element != Native.U8
    {
        return rejectArgument(body, values[0], node)
    }

    let count = convert(body, values[1], Native.U64, list[1])
    if count.isError()
    {
        return count
    }

    let type = kind == .MakeString ? Native.String : types.sliceOf(record.element, record.kind == .CString ? .Const : record.flags & .Const)
    markRaw(body, .Slice, node)
    let first = body.scalar(values[0])
    checkElementRange(body, first, count, record.element == Native.Invalid ? 1_u64 : types.sizeOf(record.element))
    return Operand.value(type, first, body.scalar(count))
}
