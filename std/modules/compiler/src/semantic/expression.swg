#global internal
#global namespace Semantic

using Core

// Reports an expression that nests more than [[DepthLimit]] allows.
func rejectDepth(body: *Body, node: NodeId)->Operand
{
    // The operands left at this level would only repeat it.
    if not body.program.isTooDeep
    {
        body.program.isTooDeep = body.program.quiet == 0
        discard body.rejectToken(.SemaErrNotSupported, node, {"what", "an expression that nests so deeply"})
    }

    return Operand.error()
}

// Checks an expression, writes the code that computes it, and returns where its value is.
//
// `expected` is the type its context asks for, or zero. It guides the parts of the language that
// have no type of their own, such as `.Red` or `{1, 2}`; the caller still converts the result.
func evaluate(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    let program = body.program
    let tree    = body.tree()
    program.depth += 1
    defer program.depth -= 1
    if program.depth > DepthLimit
    {
        return rejectDepth(body, node)
    }

    if expected != 0 and program.types.storageKind(expected) == .Struct
    {
        let made = literalStruct(body, expected, node)
        if made.kind != .Nothing
        {
            return made
        }
    }

    switch tree.kindOf(node)
    {
    case .Invalid:

        // The parser leaves out only what the callers check first.
        program.reportAt(body.unit, .SemaErrNotValueExpr, body.builder.position - program.units[body.unit].base, 1)
        return Operand.error()

    case .InitializerExpr:
        return settleMove(body, evaluateWith(body, tree.slot(node, 0), expected, tree.node(node).modifiers), node)

    case .ParenExpr, .CompilerExpression:
        if tree.node(node).modifiers != 0
        {
            let word = wordOfModifier(tree.node(node).modifiers)
            return body.reject(.SemaErrModifierUnsupported, node, {"what", word}, {"tok", "("})
        }

        return evaluate(body, tree.slot(node, 0), expected)

    case .Identifier, .MemberAccessExpr, .AutoMemberAccessExpr:
        return evaluateNamed(body, node, expected)

    case .OptionalChainExpr:
        return evaluateChain(body, node, 0, expected)

    case .GenericArgListExpr:
        return evaluateSpecialized(body, node)

    case .BoolLiteral:
        return Operand.boolean(body.operatorOf(node) == .KwdTrue)

    case .NullLiteral:
        return Operand.constant(Native.Null, 0)

    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral, .CharacterLiteral:
        return evaluateNumber(body, node, expected)

    case .StringLiteral:
        return evaluateString(body, node)

    case .SuffixLiteral:
        return evaluateSuffix(body, node, false)

    case .UnaryExpr:
        return evaluateUnary(body, node, expected)

    case .BinaryExpr:
        return evaluateBinary(body, node, expected)

    case .RelationalExpr:
        return evaluateRelational(body, node)

    case .MembershipExpr:
        return evaluateMembership(body, node)

    case .LogicalExpr:
        return evaluateLogical(body, node)

    case .ConditionalExpr:
        return evaluateConditional(body, node, expected)

    case .NullCoalescingExpr:
        return evaluateFallback(body, node, expected)

    case .CastExpr:
        return evaluateCast(body, node)

    case .IndexExpr, .IndexListExpr:
        return evaluateIndex(body, node)

    case .CountOfExpr:
        return evaluateCount(body, node)

    case .CallExpr:
        return evaluateCall(body, node, expected)

    case .IntrinsicCallExpr, .IntrinsicCall:
        return evaluateIntrinsic(body, node, expected)

    case .StructLiteral, .ArrayLiteral, .StructInitializerList:
        return evaluateAggregate(body, node, expected)

    case .ErrorManagementExpr:
        return evaluateUnwrap(body, node, expected)

    case .CompilerInject:
        return evaluateInject(body, node, expected)

    case .CompilerRunExpr, .CompilerRunBlock:
        return evaluateRun(body, node, expected)

    case .CompilerCodeBlock, .CompilerCodeExpr:
        return body.reject(.SemaErrCodeTypeRestricted, node, {"type", "#code"})

    case .CompilerCall:
        return evaluateStringOf(body, node)

    case .CompilerCallOne:
        return evaluateCompilerCall(body, node)

    case .CompilerLiteral:
        return evaluateCompilerLiteral(body, node)

    case .FunctionExpr, .ClosureExpr:
        return evaluateLambda(body, node, expected)

    case .IsTypeExpr:
        return evaluateIs(body, node)

    case .BuiltinType, .NamedType, .QualifiedType, .ValuePointerType,
         .BlockPointerType, .SliceType, .ArrayType, .TupleType, .LambdaType,
         .CompilerTypeExpr, .AnonymousStructDecl, .AnonymousUnionDecl:
        return evaluateTypeName(body, node)

    default:
        return body.unsupported(node, "this expression")
    }
}

// What follows is apart from [[Compiler.Semantic.evaluate]], whose frame has to stay small because it
// calls itself at each level of an expression.

private func evaluateNamed(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let kind  = body.tree().kindOf(node)
    var value = Operand.nothing()
    switch kind
    {
    case .Identifier:
        value = evaluateName(body, node)

    case .MemberAccessExpr:
        value = evaluateMember(body, node)

    default:
        value = evaluateAutoMember(body, node, expected)
        noteValue(body, node, value)
    }

    return readLate(body, value, node)
}

private func evaluateCount(body: *Body, node: NodeId)->Operand
{
    let value = evaluate(body, body.tree().child(node, Slot.CountOfExpr.Value))
    return value.isError() ? value : countOf(body, value, node)
}

private func evaluateTypeName(body: *Body, node: NodeId)->Operand
{
    let type = resolveType(body, node)
    return type == Native.Invalid ? Operand.error() : Operand.typeName(type)
}

// Checks an expression whose place matters more than its value, as before a dot.
func evaluatePlace(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    let tree = body.tree()
    var item = node
    while tree.kindOf(item) == .ParenExpr
    {
        item = tree.slot(item, 0)
    }

    body.asksPlace = tree.kindOf(item) == .IndexExpr or tree.kindOf(item) == .IndexListExpr
    return evaluate(body, node, expected)
}

// Checks an expression whose value is needed.
func evaluateValue(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    return settleValue(body, evaluate(body, node, expected), node, expected)
}

// Returns what [[evaluateValue]] gives for the operand that [[evaluate]] gave.
func settleValue(body: *Body, operand: Operand, node: NodeId, expected: TypeId)->Operand
{
    var value = operand
    if (value.kind == .Type or value.kind == .Generic) and
       expected != Native.Invalid and
       acceptsInfo(body.program, expected)
    {
        value = valueOfType(body, value)
    }

    return value.isValue() or value.isError() ? value : rejectNonValue(body, value, node)
}

private func evaluateNumber(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let text = body.program.tokenText(body.unit, body.tree().node(node).token)
    switch body.tree().kindOf(node)
    {
    case .FloatLiteral:
        var value = 0.0_f64
        if not parseFloat(text, ref value)
        {
            return body.reject(.SemaErrNumberTooBig, node, {"value", text})
        }

        return Operand.float(Native.FloatLiteral, value)

    case .CharacterLiteral:
        let inner = text[1 until text.count - 1]
        var index = 0_u64
        let value = inner[0] == '\\' ? decodeEscape(inner, ref index) : Utf8.decodeRune(inner).c
        return Operand.constant(Native.CharacterLiteral, cast(u64, value))

    default:
        var value: WideInteger
        let isRead = parseInteger(text, ref value)
        if not isRead or value.high != 0
        {
            // Any whole number written in base ten can be the value of a float.
            var float = 0.0_f64
            if TypeTable.isFloat(body.kindOf(expected)) and
               not isBased(text) and
               parseFloat(text, ref float)
            {
                return Operand.float(Native.FloatLiteral, float)
            }
        }

        if isRead
        {
            return literalOf(value)
        }

        return isBeyondReach(text)
               ? body.reject(.SemaErrNumberTooBig, node, {"value", text})
               : body.reject(.SemaErrLiteralTooBig, node, {"value", decimalOf(text)})
    }
}

private func evaluateString(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let token   = body.tree().node(node).token
    let unit    = ref program.units[body.unit]
    let item    = unit.syntax.tokens.items[token]
    let value   = decodeString(program.tokenText(body.unit, token), item.flags, item.kind == .StringMultiLine)
    return program.stringOperand(value.toString())
}

// Evaluates a literal with a suffix, preceded by a minus sign when `isNegative` is set.
func evaluateSuffix(body: *Body, node: NodeId, isNegative: bool)->Operand
{
    let suffix = body.tree().child(node, Slot.SuffixLiteral.Suffix)
    let named  = body.tree().kindOf(suffix) == .NamedType ? body.tree().slot(suffix, 0) : suffix
    if body.tree().kindOf(named) == .Identifier and not isKnownName(body, body.nameOf(named))
    {
        return body.reject(.SemaErrLiteralSuffixNeedsType, suffix, {"value", body.program.names.get(body.nameOf(named))})
    }

    let literal = body.tree().child(node, Slot.SuffixLiteral.Literal)
    let type    = resolveType(body, suffix)
    var value   = evaluate(body, literal, type)
    if value.isError() or type == Native.Invalid
    {
        return Operand.error()
    }

    if not TypeTable.isNumeric(body.kindOf(type))
    {
        return body.reject(.SemaErrCannotCast, node, {"type", body.program.typeName(value.type)}, {"requested-type", body.program.typeName(type)})
    }

    if isNegative and value.type == Native.IntegerLiteral
    {
        if TypeTable.isInteger(body.kindOf(type)) and not TypeTable.isSigned(body.kindOf(type))
        {
            let text = Format.toString("-%", body.program.constantText(value))
            body.report(.SemaErrSignedUnsigned, node, {"value", text}, {"requested-type", body.program.typeName(type)})
            body.program.explain(.SemaNoteSignedUnsigned)
            return Operand.error()
        }

        value = literalOf(body.program.wideOf(value).negated())
    }
    else if isNegative
    {
        value = Operand.float(value.type, -value.toFloat())
    }

    var result = convert(body, value, type, node)
    result.flags |= .Suffixed
    return result
}

// Returns whether a node is an integer literal that no integer type holds.
func isTooLarge(body: *Body, node: NodeId)->bool
{
    var value: WideInteger
    let tree = body.tree()
    return tree.kindOf(node) == .IntegerLiteral and
           (not parseInteger(body.program.tokenText(body.unit, tree.node(node).token), ref value) or value.high != 0)
}

// Returns whether a type is a pointer to a struct that knows the whole it is in.
private func holdsInfo(program: *Program, type: TypeId)->bool
{
    if program.types.kindOf(type) != .Pointer
    {
        return false
    }

    completeType(program, program.types.get(type).element)
    return isDynamicPointer(program, type)
}

// Returns whether two types are pointers to descriptions of different shapes, of which only the program can tell that the
// value has none of the second one.
private func isOtherInfo(program: *Program, source, target: TypeId)->bool
{
    if not isInfoPointer(program, source) or
       not isInfoPointer(program, target) or
       program.types.allowsNull(source)
    {
        return false
    }

    let from   = program.types.get(source).element
    let goal   = program.types.get(target).element
    var offset = 0_u64
    return from != goal and
           not findBase(program, from, goal, ref offset) and
           not findBase(program, goal, from, ref offset)
}

private func evaluateCast(body: *Body, node: NodeId)->Operand
{
    let tree      = body.tree()
    let modifiers = tree.node(node).modifiers
    let goal      = targetInfo(body, tree.child(node, Slot.CastExpr.Type))
    if goal.isValue()
    {
        return castToInfo(body, goal, tree.child(node, Slot.CastExpr.Value), node)
    }

    let type    = resolveType(body, tree.child(node, Slot.CastExpr.Type))
    let operand = tree.child(node, Slot.CastExpr.Value)
    completeType(body.program, type)

    // The bits of a number say nothing about the type that they are read as.
    var value = evaluateItem(body, operand, modifiers & NodeModifier.Bit != 0 or keepsItsType(body, operand, type) ? 0 : type)
    if value.isError() or type == Native.Invalid
    {
        return Operand.error()
    }

    if value.isValue() and
       modifiers == 0 and
       (body.acceptsFailure or body.propagates) and
       isOtherInfo(body.program, value.type, type)
    {
        value.type = infoPointer(body.program)
    }

    if modifiers == 0 and body.isAssuming and body.kindOf(type) == .Pointer
    {
        value = pointAt(body, value)
    }

    let types = ref body.program.types
    if modifiers == 0 and
       value.kind == .Place and
       body.kindOf(value.type) == .Struct and
       body.kindOf(type) == .Pointer and
       body.kindOf(body.typeOf(type).element) == .Struct and
       planCast(body.program, value, type, {role: .Explicit}).step == .Fail
    {
        // The whole that a place belongs to is looked for from its address.
        value = convert(body, value, types.pointerTo(value.type, value.flags & .Mutable ? .Zero : .Const), operand, {role: .Explicit})
        if value.isError()
        {
            return value
        }
    }

    let isDynamic  = body.kindOf(value.type) == .Any and body.kindOf(type) != .Any or isDynamicCast(body.program, value.type, type, value.isKnown())
    let isPresence = types.allowsNull(value.type) and
                     value.isValue() and
                     value.kind != .Constant and
                     not (value.flags & .Checked) and
                     (body.kindOf(type) == body.kindOf(value.type) or isAddressKind(body.kindOf(type)) and isAddressKind(body.kindOf(value.type))) and
                     not types.allowsNull(type)
    if modifiers == 0 and
       not isDynamic and
       value.isValue() and
       holdsInfo(body.program, value.type) and
       holdsInfo(body.program, type)
    {
        // It is known to succeed, and what handles a failure is allowed.
        body.failures += 1
    }

    if modifiers & (NodeModifier.Bit | NodeModifier.Wrap | NodeModifier.UnConst) != 0 and
       body.kindOf(value.type) == .Any and
       body.kindOf(type) != .Any
    {
        return body.reject(.SemaErrDynamicCastModifier, node)
    }

    if modifiers == 0 and (isDynamic or isPresence)
    {
        return castDynamic(body, value, type, node)
    }

    body.locate(node)
    var result = convert(body, value, type, node, {
        role: .Explicit,
        wraps: modifiers & NodeModifier.Wrap != 0,
        bits: modifiers & NodeModifier.Bit != 0,
        unconst: modifiers & NodeModifier.UnConst != 0})

    if not result.isError()
    {
        markRawCast(body, value.type, type, modifiers & NodeModifier.UnConst != 0, node)
    }

    // The result of a cast is a value: it cannot be assigned.
    result.flags &= ~(OperandFlags.Mutable | .Checked)
    result.local = 0
    result.path  = 0
    return result
}

// Returns the address of a struct that stays where it is, whose real type a program can look for as through a
// pointer. Another value stays the same.
func pointAt(body: *Body, value: Operand)->Operand
{
    if value.kind != .Place or body.kindOf(value.type) != .Struct or isFresh(value)
    {
        return value
    }

    let flags = value.flags & .Mutable ? TypeFlags.Zero : .Const
    return Operand.value(body.program.types.pointerTo(value.type, flags), body.addressOf(value))
}

// Makes a value of its own registers, to be written on several paths.
func newRegister(body: *Body, type: TypeId)->Operand
    where ends body.builder.target.values
{
    if body.isPair(type)
    {
        return Operand.value(type, body.builder.newValue(.I64), body.builder.newValue(.I64))
    }

    return Operand.value(type, body.builder.newValue(body.irType(type)))
}

// Returns the opposite of a `bool`.
func invert(body: *Body, value: Operand)->Operand
    where ends body.builder.guards
    where ends body.builder.marks.counts
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    if value.kind == .Constant
    {
        return Operand.boolean(value.bits == 0)
    }

    let zero = body.builder.constant(.I8, 0)
    return Operand.value(Native.Bool, body.builder.compare(.Eq, .I8, body.scalar(value), zero))
}

// Evaluates an expression without its code and without its errors.
//
// `keepsFacts` keeps what it proves, for something else that is only looked at.
func lookQuietly(body: *Body, node: NodeId, keepsFacts = false)->Operand
{
    let tried = beginAttempt(body.program)
    let value = evaluateItemQuietly(body, node, keepsFacts: keepsFacts)
    endAttempt(body.program, tried)
    return value
}

// Evaluates an expression as it is where it stands, but without its code and what it proves.
func evaluateAside(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let value = evaluate(body, node, expected)
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    return value
}

// Evaluates an expression without its code, but with its errors.
//
// `keepsFacts` is as for [[lookQuietly]].
func evaluateItemQuietly(body: *Body, node: NodeId, expected: TypeId = 0, keepsFacts = false)->Operand
{
    let mark        = body.builder.mark()
    let ends        = body.defers.count
    let facts       = saveFacts(body)
    let wasConstant = body.isConstant
    let wasLooking  = body.isLooking
    body.isConstant = false
    body.isLooking  = true
    let value = expected != 0 ? evaluateGivenItem(body, node, expected) : evaluate(body, node)
    body.isConstant = wasConstant
    body.isLooking  = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    if not keepsFacts
    {
        restoreFacts(body, ref facts)
    }

    return value
}
