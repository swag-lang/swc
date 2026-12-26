#global internal
#global namespace Semantic

using Core, Swag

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

// Returns whether something is declared under a name that code here can use.
private func isKnownName(body: *Body, name: NameId)->bool
{
    return body.findLocal(name) != 0 or findEverywhere(body, name).symbol != 0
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

// ------------------------------------------------------------------------------------------------
// Names

// Makes a bare name reach the members of the enum that a declaration asks for, directly or as the
// element of an array, and returns what was open before.
//
// Only a name that nothing else has can reach them.
func openEnum(body: *Body, type: TypeId)->TypeId
{
    let previous = body.bareEnum
    var item     = type
    while body.kindOf(item) == .Array
    {
        item = body.typeOf(item).element
    }

    if body.kindOf(item) == .Enum
    {
        body.bareEnum = item
    }

    return previous
}

// Finds a name from a position, then in the runtime, whose names every source sees.
func findEverywhere(body: *Body, name: NameId)->Found
{
    let program = body.program
    let space   = runtimeScope(program)
    var found   = findName(body, name)
    if found.symbol == 0 and found.owner == Native.Invalid and loadReflection(program)
    {
        found = findName(body, name)
    }

    if found.symbol == 0 and found.owner == Native.Invalid
    {
        found.symbol = findVisible(program, body.unit, space, name)
        if found.symbol == 0 and loadMissing(program, space, program.names.get(name))
        {
            found.symbol = findVisible(program, body.unit, space, name)
        }
    }

    // What the compiler provides keeps its full name.
    let isHidden = found.symbol != 0 and
                   program.symbols[found.symbol].parent == space and
                   not program.units[body.unit].isOwn and
                   isProvided(program, name)
    return isHidden ? Found{} : found
}

// Finds a name among the declarations of the blocks around the code, up to the function they are in.
private func findInside(body: *Body, name: NameId)->SymbolId
{
    var parent = body.parent
    while body.program.symbols[parent].kind == .Block
    {
        let found = findVisible(body.program, body.unit, parent, name)
        if found != 0
        {
            return found
        }

        parent = body.program.symbols[parent].parent
    }

    return 0
}

private func evaluateName(body: *Body, node: NodeId)->Operand
{
    let name  = body.nameOf(node)
    let given = genericOfMixin(body, name)
    if given != 0
    {
        return symbolOperand(body, given, node)
    }

    let local = body.findLocal(name)
    if local != 0
    {
        if body.locals[local - 1].isMany
        {
            return body.reject(.SemaErrAmbiguousSymbol, node, {"what", "variable name"}, {"sym", body.program.names.get(name)})
        }

        let value = useLocal(body, local, node)
        return value.isError() or requireAssigned(body, local, 0, node) ? value : Operand.error()
    }

    if body.isLooking
    {
        let type = typeOfOuter(body, name)
        if type != Native.Invalid
        {
            return Operand.place(type, body.builder.constant(.I64, 0))
        }
    }

    if body.owner != Native.Invalid
    {
        let value = enumValue(body.program, body.owner, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    // The fields of the receiver come before what is outside of the function, but not before what is inside.
    if body.receiver != Native.Invalid and hasField(body, body.receiver, name)
    {
        let inside = findInside(body, name)
        if inside != 0
        {
            return symbolOperand(body, inside, node)
        }

        return ownField(body, name, node)
    }

    var found = findName(body, name)
    if found.symbol == 0 and found.owner == Native.Invalid
    {
        let outside = evaluateOutside(body, node)
        if outside.kind != .Nothing
        {
            return outside
        }

        found = findEverywhere(body, name)
    }

    if found.symbol != 0 or found.owner != Native.Invalid
    {
        return foundOperand(body, found, node)
    }

    if body.bareEnum != Native.Invalid
    {
        completeType(body.program, body.bareEnum)
        let value = enumValue(body.program, body.bareEnum, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    for item in body.openEnums.toSlice().reversed()
    {
        let value = enumValue(body.program, item, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    return rejectUnknown(body, node, name)
}

// Returns the type of a variable of the function around a declaration, which only its signature can ask for, or
// `Invalid`.
private func typeOfOuter(body: *Body, name: NameId)->TypeId
{
    let program = body.program
    if let outer = program.around
    {
        let isApart = outer != body and outer.unit == body.unit and body.function == NoValue
        var place   = isApart ? body.parent : 0_u32
        while place != 0
        {
            let symbol = ref program.symbols[place]
            if symbol.kind == .Block and symbol.index == 0 and symbol.value.count == outer.function
            {
                let local = outer.findLocal(name)
                if local == 0 or not outer.locals[local - 1].value.isValue()
                {
                    return Native.Invalid
                }

                outer.locals[local - 1].isUsed = true
                return outer.locals[local - 1].value.type
            }

            place = symbol.parent
        }
    }

    return Native.Invalid
}

// Evaluates a field of the receiver named alone.
private func ownField(body: *Body, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let self    = body.findReceiver()
    if self != 0
    {
        return memberOf(body, useLocal(body, self), node)
    }

    if body.isLooking
    {
        // Only its type matters.
        return memberOf(body, Operand.place(body.receiver, body.builder.constant(.I64, 0)), node)
    }

    let isLambda = body.function != NoValue and program.function(body.function).isLambda
    let text     = program.names.get(name)
    let type     = program.typeName(body.receiver)
    return isLambda
           ? body.reject(.SemaErrInstanceFieldNeedsReceiver, node, {"sym", text}, {"type", type}, {"what", "function literal"})
           : body.reject(.SemaErrInstanceFieldNeedsReceiver, node, {"sym", text}, {"type", type})
}

func useLocal(body: *Body, index: u32, node: NodeId = 0)->Operand
{
    let local = ref body.locals[index - 1]
    local.isUsed  = true
    local.isFresh = false
    if local.isOuter and local.shared != 0
    {
        return symbolOperand(body, local.shared, node)
    }

    if local.isOuter and node != 0 and body.isLooking and local.value.isValue()
    {
        // Only its type matters.
        return Operand.place(local.value.type, body.builder.constant(.I64, 0))
    }

    if local.isOuter and node != 0
    {
        if body.isLooking
        {
            // Only its type matters.
            return Operand.place(local.value.type, body.builder.constant(.I64, 0))
        }

        return rejectOuter(body, index, node)
    }

    if local.reduction != .Invalid and not body.isJoining and node != 0
    {
        // Its value depends on how the runtime shares the range.
        let sign = local.reduction
        return body.reject(.SemaErrReductionRead, node, {"sym", body.program.names.get(local.name)}, {"tok", sign.spelling()})
    }

    var result = local.value
    result.local = index
    if result.kind == .Constant
    {
        // The value adapts to what is beside its name.
        result.flags &= ~OperandFlags.Suffixed
    }

    return body.checked.isEmpty() ? result : withPath(body, result, findPath(body, 0, index))
}

// Returns the first declaration of `name` visible from the scopes around the code, or zero.
// Returns whether an expression whose type accepts null is known when compiling, and is not null.
private func isPresent(body: *Body, node: NodeId)->bool
{
    let facts = saveFacts(body)
    let tried = beginAttempt(body.program)
    let value = evaluateConstant(body, node, Native.Invalid, 0)
    endAttempt(body.program, tried)
    restoreFacts(body, ref facts)
    return value.kind == .Data
}

func findSymbol(body: *Body, name: NameId)->SymbolId => findName(body, name).symbol

// Returns the first declaration of `name` in one scope that the source `unit` can see, or zero.
func findVisible(program: *const Program, unit: u32, parent: SymbolId, name: NameId)->SymbolId
{
    // What the source keeps for itself comes before what the others declare. The functions of one name are all
    // candidates of a call, which starts at the first one.
    var result = 0_u32
    let first  = program.find(parent, name)
    var item   = first
    while item != 0
    {
        let symbol = ref program.symbols[item]
        let isOwn  = symbol.unit == unit and symbol.isPrivate
        if isOwn and (symbol.kind != .Function or result != 0 and program.symbols[result].kind != .Function)
        {
            return item
        }

        if result == 0 and isReachable(program, unit, item)
        {
            result = item
            if symbol.kind == .Function and not program.symbols[first].isMixed
            {
                return result
            }
        }

        item = symbol.next
    }

    return result
}

// Returns whether the code can use a declaration, or reports that the running program does not have it.
private func isInProgram(body: *Body, symbol: Symbol, node: NodeId)->bool
{
    if not body.isFunction or
       body.isLooking or
       not (symbol.attributes.flags & .Compiler) or
       symbol.next != 0
    {
        return true
    }

    let program = body.program
    let user    = deref program.function(body.function)
    if user.kind == .Run or user.kind == .Compute or user.attributes.flags & .Compiler
    {
        return true
    }

    let what   = user.symbol != 0 ? program.names.get(program.symbols[user.symbol].name) : "#main"
    let name   = program.names.get(symbol.name)
    let family = symbol.kind == .Global ? "variable" : "function"
    body.report(.SemaErrRuntimeUsesCompilerOnlySymbol, node, {"what", what}, {"sym-fam", family}, {"sym", name})
    program.reportToken(symbol.unit, .SemaNoteCompilerOnlySymbol, symbol.token, {"sym-fam", family}, {"sym", name})
    return false
}

// Returns the operand of a declaration, which is resolved first.
func symbolOperand(body: *Body, id: SymbolId, node: NodeId)->Operand
{
    resolveSymbol(body.program, id)
    let symbol = deref ref body.program.symbols[id]
    if not isInProgram(body, symbol, node)
    {
        return Operand.error()
    }

    switch symbol.kind
    {
    case .Namespace:
        return {kind: .Scope, first: id}

    case .Function:
        return {kind: .Functions, first: id}

    case .Implementation:
        return {kind: .Scope, first: id}

    case .Generic:
        return {kind: .Generic, first: id}

    case .Alias where symbol.value.first != 0:
        var named = symbolOperand(body, symbol.value.first, node)
        if named.kind == .Functions
        {
            // The alias can hold generic arguments, which the call receives.
            named.bits = symbol.value.bits
        }

        return named

    case .Attribute:
        return Operand.typeName(attributeType(body.program, id))

    case .Group:
        if body.namesGroup
        {
            return {kind: .Functions, first: id}
        }

        return body.reject(.SemaErrGroupUse, node, {"sym", body.program.names.get(symbol.name)})

    case .Struct, .Enum, .Interface, .Alias:
        return symbol.type == Native.Invalid ? Operand.error() : Operand.typeName(symbol.type)

    case .Constant:

        // The value of a constant adapts, whatever gave it its type.
        var value = symbol.value
        value.flags &= ~.Suffixed
        return symbol.state == .Done ? value : Operand.error()

    case .Global:
        if symbol.state != .Done or symbol.value.type == Native.Invalid
        {
            return Operand.error()
        }

        if body.isConstant and not body.readsGlobals
        {
            return body.reject(.SemaErrExprNotConst, node)
        }

        body.locate(node)
        if symbol.value.count != 0
        {
            if body.program.machine.isDevice
            {
                return deviceVariable(body, symbol, node)
            }

            let place = threadLocalPlace(body, symbol.value, node)
            if body.builder.isStrict
            {
                body.builder.marks.strict.add(StrictMark{.Thread, place.first, 0, id, 0})
            }

            return place
        }

        let address = body.builder.compute(.GlobalAddress, .I64, imm: symbol.value.bits)
        return Operand.place(symbol.value.type, address, flags: symbol.value.flags)

    default:
        return Operand.error()
    }
}

// Evaluates what is on the left of the dot. The name of several namespaces stands for the one with the member.
func evaluateOwner(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let subject = tree.child(node, Slot.MemberAccessExpr.Left)
    let name    = tree.child(node, Slot.MemberAccessExpr.Name)
    let isPlain = tree.kindOf(subject) == .Identifier and tree.kindOf(name) == .Identifier
    program.askedMember = isPlain ? body.nameOf(name) : 0_u32
    let owner = evaluatePlace(body, subject)
    program.askedMember = 0
    return owner
}

// Returns how many elements an array has, which its type tells even when its value is not known, or `Nothing`.
private func lengthOfArray(body: *Body, subject, name: NodeId)->Operand
{
    let kind = body.tree().kindOf(subject)
    if kind != .Identifier and kind != .MemberAccessExpr or body.program.names.get(body.nameOf(name)) != "count"
    {
        return Operand.nothing()
    }

    let value = lookQuietly(body, subject)
    return value.isValue() and value.kind != .Data and body.kindOf(value.type) == .Array ? countOf(body, value, subject) : Operand.nothing()
}

private func evaluateMember(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    if tree.node(node).flags & NodeFlag.MemberOptional != 0
    {
        let left = requirePresent(body, node)
        let name = tree.child(node, Slot.MemberAccessExpr.Name)
        if left.isError()
        {
            return left
        }

        return tree.kindOf(name) == .Identifier ? memberOf(body, left, name, node) : body.unsupported(name, "this member access")
    }

    let subject = tree.child(node, Slot.MemberAccessExpr.Left)
    let name    = tree.child(node, Slot.MemberAccessExpr.Name)
    let length  = body.isConstant and tree.kindOf(name) == .Identifier ? lengthOfArray(body, subject, name) : Operand.nothing()
    if length.kind != .Nothing
    {
        return length
    }

    let local = tree.kindOf(subject) == .Identifier ? body.findLocal(body.nameOf(subject)) : 0_u32
    if local != 0 and
       body.locals[local - 1].isUnset and
       body.isAggregate(body.locals[local - 1].value.type)
    {
        let value = memberOf(body, useLocal(body, local), name, node)
        return value.flags & .Late or requireAssigned(body, local, body.nameOf(name), node) ? value : Operand.error()
    }

    let isFresh = local != 0 and body.locals[local - 1].isFresh
    let left    = evaluateOwner(body, node)
    if left.isError()
    {
        return left
    }

    if tree.kindOf(name) == .GenericArgListExpr
    {
        let what = tree.child(name, Slot.GenericArgListExpr.What)
        return specialize(body, memberOf(body, left, what, node), name)
    }

    if tree.kindOf(name) != .Identifier
    {
        return body.unsupported(name, "this member access")
    }

    let value = memberOf(body, left, name, node)
    if not isFresh or not value.isValue()
    {
        return value
    }

    let known = ref body.locals[local - 1]
    known.isFresh = true
    if value.flags & .Late and
       body.slotNode != node and
       not body.isLooking and
       known.jumpCount == body.jumps.count
    {
        let field = body.program.names.get(body.nameOf(name))
        return body.reject(.SemaErrLateReadNeverSet, node, {"value", field}, {"sym", body.program.names.get(known.name)})
    }

    return value
}

// Evaluates the value before `?.`: the code that follows only runs when it is not null.
func requirePresent(body: *Body, node: NodeId)->Operand
{
    let subject = body.tree().child(node, Slot.MemberAccessExpr.Left)
    let left    = body.detach(evaluateValue(body, subject))
    if left.isError()
    {
        return left
    }

    if left.kind == .Constant
    {
        return body.unsupported(node, "'?.' on this value")
    }

    if not body.program.types.allowsNull(left.type)
    {
        return body.reject(.SemaErrOptionalAccessNotNullable, subject, {"type", body.program.typeName(left.type)})
    }

    let present = body.builder.addBlock()
    var held    = left
    held.flags |= .Checked
    body.builder.branch(body.scalar(testNonZero(body, left)), present, addAbsence(body))
    body.builder.begin(present)
    return held
}

// Returns the block where a chain goes when one of its values is null.
private func addAbsence(body: *Body)->u32
{
    let block = body.builder.addBlock()
    body.absences.add({block, body.defers.count})
    return block
}

// Leaves a chain for `after`, and writes the ways that its tests since the first `count` ones take to
// `absent`. A value without name ends with the statement on the paths that built it only.
private func joinAbsences(body: *Body, count: u64, absent, after: u32)
{
    let builder  = ref body.builder
    let absences = ref body.absences
    let first    = absences.count > count ? absences[count].defers : body.defers.count
    var guards: Array!{Operand}
    for i in first until body.defers.count
    {
        let item = ref body.defers[i]
        if item.kind != .Temporary or item.isCancelled
        {
            guards.add(Operand.nothing())
            continue
        }

        let guard = Operand.value(Native.Bool, builder.newValue(.I8))
        body.store(guard, item.guard == NoValue ? Operand.boolean(true) : Operand.value(Native.Bool, item.guard))
        guards.add(guard)
    }

    builder.jump(after)
    for a in count until absences.count
    {
        let absence = absences[a]
        builder.begin(absence.block)
        for guard, i in guards where guard.kind != .Nothing
        {
            let item    = ref body.defers[first + i]
            let isBuilt = first + i < absence.defers
            body.store(guard, isBuilt and item.guard != NoValue ? Operand.value(Native.Bool, item.guard) : Operand.boolean(isBuilt))
        }

        builder.jump(absent)
    }

    for guard, i in guards where guard.kind != .Nothing
    {
        body.defers[first + i].guard = guard.first
    }

    absences.resize(count)
}

// Evaluates a chain that holds `?.`, which is null as soon as one of the values before them is.
//
// With `other`, the chain gives this value instead.
private func evaluateChain(body: *Body, chain, other: NodeId, expected: TypeId)->Operand
{
    let types   = ref body.program.types
    let builder = ref body.builder
    let absent  = builder.addBlock()
    let after   = builder.addBlock()
    let facts   = saveFacts(body)
    let inner   = body.tree().slot(chain, 0)
    let tests   = body.absences.count
    body.destination = {}
    var value   = body.detach(settle(body, evaluate(body, inner, expected), inner))
    var isWrong = value.isError()
    if not isWrong and value.kind != .Nothing and not value.isValue()
    {
        value   = rejectNonValue(body, value, inner)
        isWrong = true
    }

    let type       = value.isValue() ? types.withoutFlags(value.type, .Maybe) : value.type
    let isNullable = not isWrong and TypeTable.acceptsMaybe(types.kindOf(type))
    if not isWrong and other == 0 and value.kind != .Nothing and not isNullable
    {
        value   = body.reject(.SemaErrOptionalAccessResultType, chain, {"type", body.program.typeName(value.type)})
        isWrong = true
    }

    if isWrong or value.kind == .Nothing
    {
        if other != 0 and not isWrong
        {
            value = rejectNonValue(body, value, chain)
        }

        joinAbsences(body, tests, absent, after)
        builder.begin(absent)
        builder.begin(after)
        restoreFacts(body, ref facts)
        forgetChanged(body, inner, other)
        return value
    }

    // The fallback decides whether the result can still be null.
    if other != 0 and types.allowsNull(value.type) and not (value.flags & .Checked)
    {
        let present = builder.addBlock()
        builder.branch(body.scalar(testNonZero(body, value)), present, addAbsence(body))
        builder.begin(present)
    }

    var result: Operand = body.isAggregate(type) ? body.addStorage(type) : newRegister(body, type)
    let slot = cast(u32, builder.target.slots.count)
    var kept = value
    kept.type = type
    body.store(result, kept)
    let isKept = builder.addBlock()
    joinAbsences(body, tests, absent, isKept)
    restoreFacts(body, ref facts)
    forgetChanged(body, inner)
    builder.begin(absent)
    if result.kind == .Place
    {
        // This path does not run the instruction that computed the address in the other one.
        builder.repeatSlot(slot - 1, result.first)
    }

    var built: Array!{Deferred}
    if other == 0
    {
        result.type = types.withFlags(type, .Maybe)
        body.store(result, Operand.constant(result.type, 0))
    }
    else
    {
        let mark   = body.defers.count
        let second = evaluateValue(body, other, type)
        let isOpen = not second.isError() and types.allowsNull(second.type) and not (second.flags & .Checked)
        result.type = isOpen and isNullable ? types.withFlags(type, .Maybe) : type
        let last = convert(body, second, result.type, other)
        body.store(result, last)
        isWrong = last.isError()
        built   = takeTemporaries(body, mark)
    }

    var none: Array!{Deferred}
    joinTemporaries(body, ref none, ref built, isKept, after)
    restoreFacts(body, ref facts)
    forgetChanged(body, inner, other)
    return isWrong ? Operand.error() : result
}

// Returns the member of `left` that the identifier `node` names.
func memberOf(body: *Body, left: Operand, node: NodeId, access: NodeId = 0)->Operand
{
    let program = body.program
    let name    = body.nameOf(node)
    let text    = program.names.get(name)
    switch left.kind
    {
    case .Scope:
        let found = findVisible(program, body.unit, left.first, name)
        if found != 0
        {
            return symbolOperand(body, found, node)
        }

        let lent = findLent(program, body.unit, left.first, name)
        if lent.symbol != 0 or lent.owner != Native.Invalid
        {
            return foundOperand(body, lent, node)
        }

        if loadMissing(program, left.first, text)
        {
            return memberOf(body, left, node, access)
        }

        let shown = findShownType(program, body.unit, left.first, name)
        if shown != 0
        {
            return symbolOperand(body, shown, node)
        }

        if program.quiet == 0 and reportHidden(body, node, name, left.first)
        {
            return Operand.error()
        }

        let owner = isModuleSpace(program, left.first) ? program.fullName(left.first) : withoutModule(program, left.first, program.fullName(left.first).toString())
        let near  = nearestMember(body, left.first, Native.Invalid, name)
        return near.count == 0
               ? body.reject(.SemaErrUnknownSymbol, node, {"what", "namespace"}, {"type", owner}, {"sym", text})
               : body.reject(.SemaErrUnknownSymbol, node, {"what", "namespace"}, {"type", owner}, {"sym", text}, {"value", near})

    case .Type:
        return left.first != 0 ? memberOfInfo(body, left.type, node, access) : typeMember(body, left.type, node)

    case .Generic:
        let shared = findVisible(program, body.unit, left.first, name)
        if shared != 0
        {
            return symbolOperand(body, shared, node)
        }

        let type = bareStruct(body, left.first, access != 0 ? access : node)
        return type == Native.Invalid ? Operand.error() : typeMember(body, type, node)

    case .Functions, .Nothing:
        return rejectNonValue(body, left, node)

    default:
        break
    }

    if text == "count"
    {
        let kind = body.kindOf(left.type)
        if isListed(body, left.type)
        {
            return Operand.constant(Native.U64, program.types.structOf(left.type).fieldCount)
        }

        if kind == .Array or kind == .CString or TypeTable.isPair(kind) and not TypeTable.isDynamic(kind)
        {
            return countOf(body, left, node)
        }

        let isCounted = specialOwner(program, left) != Native.Invalid or
                        kind == .Interface or
                        TypeTable.isAddress(kind)
        if kind == .Enum
        {
            return countOf(body, left, node)
        }

        let hasFields = kind == .Struct or kind == .Record
        if not isCounted and not hasFields and kind != .Any and kind != .Null and kind != .Invalid
        {
            let isAccess = access != 0 and body.tree().kindOf(access) == .MemberAccessExpr
            return countOfNumber(body, left, isAccess ? body.tree().child(access, Slot.MemberAccessExpr.Left) : node)
        }
    }

    if (text == "count" or text == "buffer") and
       specialOwner(program, left) != Native.Invalid and
       not hasMember(body, left, name)
    {
        let told = tellSpecial(body, left, text == "count" ? "opCount" : "opData", node)
        if told.kind != .Nothing
        {
            return told
        }
    }

    if text == "buffer" and
       body.kindOf(left.type) != .Variadic and
       (body.kindOf(left.type) == .Array or
        body.kindOf(left.type) == .CString or
        body.isPair(left.type))
    {
        // An empty collection can have no address: what receives it is not proven.
        var result = bufferOf(body, left, node)
        result.flags |= .Unproven
        return result
    }

    let subject = followPointer(body, left, access != 0 ? access : node)
    if subject.isError()
    {
        return subject
    }

    if isVector(program, subject.type)
    {
        let lanes = namedLanes(body, subject, name, node)
        if lanes.kind != .Nothing
        {
            return lanes
        }
    }

    let kind = body.kindOf(subject.type)
    if kind == .Interface
    {
        return memberOfInterface(body, subject, node, access != 0 ? access : node)
    }

    if kind == .Struct or kind == .Record
    {
        let field = fieldOf(body, subject, name, node)
        if field.kind != .Nothing
        {
            return subject.path == 0 ? field : withPath(body, field, pathOfField(body, subject.path, name))
        }

        if kind == .Struct
        {
            let owner  = program.types.structOf(subject.type).symbol
            let method = findOwned(body, owner, name)
            if method != 0
            {
                return ownedOperand(body, owner, method, name, node)
            }

            let place = implementationOf(body, subject, name)
            if place.kind != .Nothing
            {
                return place
            }
        }

        let what = kind == .Struct ? "struct" : "type"
        return rejectMember(body, what, subject.type, name, node)
    }

    let record = deref body.typeOf(left.type)
    if TypeTable.isAddress(record.kind) and TypeTable.isAddress(body.kindOf(record.element))
    {
        return body.reject(.SemaErrMemberNeedsDeref, node, {"sym", text}, {"type", program.typeName(left.type)})
    }

    return body.reject(.SemaErrUnknownSymbol, node, {"what", "type"}, {"type", program.typeName(left.type)}, {"sym", text})
}

// Returns whether a node is an integer literal that no integer type holds.
func isTooLarge(body: *Body, node: NodeId)->bool
{
    var value: WideInteger
    let tree = body.tree()
    return tree.kindOf(node) == .IntegerLiteral and
           (not parseInteger(body.program.tokenText(body.unit, tree.node(node).token), ref value) or value.high != 0)
}

// Returns what a pointer to a struct or to a vector points at, and any other value as it is.
func followPointer(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = deref body.typeOf(value.type)
    if record.kind != .Pointer and record.kind != .BlockPointer
    {
        return value
    }

    let kind = body.kindOf(record.element)
    if kind != .Struct and kind != .Record and not isVector(body.program, record.element)
    {
        return value
    }

    if record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data
    {
        let isAccess = body.tree().kindOf(node) == .MemberAccessExpr
        return body.reject(.SemaErrNullableMemberAccess, isAccess ? body.tree().slot(node, 0) : node, {"type", body.program.typeName(value.type)})
    }

    completeType(body.program, record.element)
    return pointedBy(body, value, node)
}

// Returns the place a pointer refers to.
func pointedBy(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = body.typeOf(value.type)
    let flags  = record.flags & .Const ? OperandFlags.Zero : OperandFlags.Mutable
    if value.kind == .Data and not isShaderRecord(body.program, value.bits)
    {
        var known = body.loadData(record.element, value.bits)
        known.path = value.path
        return known
    }

    body.locate(node)
    var result = Operand.place(record.element, body.scalar(value), flags: flags)
    if record.kind == .BlockPointer
    {
        markRaw(body, .Index, node, result.first)
    }

    result.path = value.path
    return result
}

// Returns a field of a struct, or `Nothing` when it has none of this name.
func fieldOf(body: *Body, subject: Operand, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(subject.type)
    let text    = program.names.get(name)
    let isTuple = body.typeOf(subject.type).flags & .Tuple
    let own     = directField(program, layout, name)
    var lending = Lending{first: NoValue, other: NoValue}
    if not isTuple and not own
    {
        lending = findLending(body, subject.type, name, ref declaresField)
        if lending.other != NoValue
        {
            return rejectLending(body, subject.type, name, lending, node)
        }
    }

    for i in layout.fieldCount
    {
        // The own field of a struct hides the ones that it borrows.
        let known = ref program.types.fields[layout.firstField + i]
        if not isTuple and known.name != name and (own or not known.isUsing)
        {
            continue
        }

        let field = deref known
        let isIt  = isTuple ? Format.toString("item%", i) == text : field.name == name
        if not isIt
        {
            if not field.isUsing or own or lending.first != NoValue and i != lending.first
            {
                continue
            }

            var part = readLate(body, placeOfField(body, subject, ref field), 0)
            part = subject.path == 0 ? part : withPath(body, part, findPath(body, subject.path, field.name))

            // What is borrowed through a pointer that can be null asks for no proof.
            part.flags |= .Checked
            let inner = followPointer(body, part, node)
            if inner.isError()
            {
                return inner
            }

            let kind = body.kindOf(inner.type)
            if kind == .Struct or kind == .Record
            {
                let found = fieldOf(body, inner, name, node)
                if found.kind != .Nothing
                {
                    return found
                }
            }

            continue
        }

        let isOwner = not field.isPrivate and not field.isReadOnly or reachesHidden(body, subject.type)
        if field.isPrivate and not isOwner
        {
            return body.reject(.SemaErrFieldPrivate, node, {"sym", text}, {"type", program.typeName(subject.type)})
        }

        if isForeign(body, program.types.structOf(subject.type), ref field)
        {
            return body.reject(.SemaErrFieldInternal, node, {"sym", text}, {"type", program.typeName(subject.type)})
        }

        if not program.units[body.unit].isOwn and isForgotten(program, layout, text)
        {
            return body.unsupported(node, "this field of the context")
        }

        if body.caught != NoValue and
           text == "curError" and
           not program.units[body.unit].isOwn and
           layout.symbol != 0 and
           program.symbols[layout.symbol].unit == program.library.processUnit
        {
            // Only the handler of an error can find it there.
            return convert(body, caughtValue(body, body.caught), field.type, node)
        }

        if layout.tag != Native.Invalid and not requireCase(body, subject, ref layout, i, node)
        {
            return Operand.error()
        }

        if body.isConstant and
           subject.kind == .Data and
           not requireWholeAddresses(body, field.type, subject.bits + field.offset, body.sizeOf(field.type), node)
        {
            return Operand.error()
        }

        var result = placeOfField(body, subject, ref field)
        result.flags |= field.isUsing ? .Lending : .Zero
        let held = body.typeOf(field.type)
        if i + 1 == layout.fieldCount and held.kind == .Array and held.count == 1
        {
            result.flags |= .Trailing
        }

        if field.isReadOnly and not isOwner
        {
            result.flags &= ~OperandFlags.Mutable
            result.flags |= .Guarded
        }

        return result
    }

    return Operand.nothing()
}

// Returns whether a struct has a field of this name, without those that it borrows.
private func declaresField(body: *Body, type: TypeId, name: NameId)->bool
{
    let kind = body.kindOf(type)
    return (kind == .Struct or kind == .Record) and directField(body.program, body.program.types.structOf(type), name)
}

// Returns whether a struct has a declaration of this name, without those of what it borrows.
private func declaresMember(body: *Body, type: TypeId, name: NameId)->bool
{
    let program = body.program
    return program.types.kindOf(type) == .Struct and
           findVisible(program, body.unit, program.types.structOf(type).symbol, name) != 0
}

// Returns whether a struct has a field of its own with that name.
private func directField(program: *const Program, layout: StructLayout, name: NameId)->bool
{
    for i in layout.fieldCount
    {
        if program.types.fields[layout.firstField + i].name == name
        {
            return true
        }
    }

    return false
}

// Returns `part`, a constant read from a larger one, which stays named when the whole is.
private func partOf(whole, part: Operand)->Operand
{
    var result = part
    if part.kind == .Data and (whole.local != 0 or whole.flags & .Let)
    {
        result.flags |= .Let
    }

    return result
}

// Returns whether a number would be read where the module data holds an address, or anything where it holds a part of one.
private func readsAddress(body: *Body, type: TypeId, offset: u64)->bool
{
    let kind  = body.program.types.storageKind(type)
    let known = body.program.relocationAt(offset & ~7_u64)
    return known != null and (TypeTable.isNumeric(kind) or known.parts != 0xFF)
}

// Returns the place, or the constant, of a field of `subject`.
func placeOfField(body: *Body, subject: Operand, field: *const Field)->Operand
{
    // The declaration of the field already failed.
    if field.type == Native.Invalid
    {
        return Operand.error()
    }

    let type = field.isLate ? body.program.types.withFlags(field.type, .Maybe) : field.type
    let mark = field.isLate ? OperandFlags.Late : .Zero
    if body.typeOf(subject.type).flags & .Union and
       isNumber(body.program, type) and
       showsAddress(body.program, subject.type)
    {
        body.builder.target.readsDigits = true
    }

    if subject.kind == .Data
    {
        if body.typeOf(subject.type).flags & .Union and readsAddress(body, type, subject.bits + field.offset)
        {
            // Another field put there an address, which only the program knows.
            return Operand.place(type, body.builder.compute(.GlobalAddress, .I64, imm: subject.bits), field.offset)
        }

        var part = partOf(subject, body.loadData(type, subject.bits + field.offset))
        part.flags |= mark
        return part
    }

    nameField(body, subject, field)
    if body.builder.isStrict
    {
        markAllocator(body, subject)
    }

    let flags = subject.flags & ~(OperandFlags.Checked | .Owned | .Moved | .Guarded | .Lending)
    return Operand.place(type, subject.first, subject.bits + field.offset, flags | mark)
}

// Returns the member a type gives by name: an enum value, a constant or a function.
// Finds a name in the types of the fields that a struct declares with `using`, which lend theirs, or `Nothing`.
private func lentMember(body: *Body, type: TypeId, name: NameId, node: NodeId, depth = 0_u32)->Operand
{
    let program = body.program
    completeType(program, type)
    let lending = findLending(body, type, name, ref declaresMember)
    if lending.other != NoValue
    {
        return rejectLending(body, type, name, lending, node)
    }

    if lending.first == NoValue or depth == 8
    {
        return Operand.nothing()
    }

    let layout = program.types.structOf(type)
    let held   = lentType(program, program.types.fields[layout.firstField + lending.first].type)
    return declaresMember(body, held, name)
           ? symbolOperand(body, findVisible(program, body.unit, program.types.structOf(held).symbol, name), node)
           : lentMember(body, held, name, node, depth + 1)
}

private func typeMember(body: *Body, type: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let kind    = program.types.kindOf(type)
    let name    = body.nameOf(node)
    let text    = program.names.get(name)
    var owner   = 0_u32
    if kind == .Enum
    {
        completeType(program, type)
        let value = enumValue(program, program.types.plainOf(type), name)
        if value.kind != .Nothing
        {
            return value
        }

        if text == "count"
        {
            return Operand.constant(Native.IntegerLiteral, program.types.enumOf(type).memberCount)
        }

        owner = program.types.enumOf(type).symbol
    }
    else if kind == .Struct
    {
        owner = program.types.structOf(type).symbol
    }
    else if kind == .Interface
    {
        owner = program.types.interfaceOf(type).symbol
    }

    let found = owner == 0 ? 0 : findVisible(program, body.unit, owner, name)
    if found != 0
    {
        return symbolOperand(body, found, node)
    }

    let place = implementationOf(body, Operand.typeName(type), name)
    if place.kind != .Nothing
    {
        return place
    }

    // What only looks at an expression can name a field without a value that holds it.
    if body.isLooking and kind == .Struct
    {
        completeType(program, type)
        let field = fieldOf(body, Operand.place(type, body.builder.constant(.I64, 0)), name, node)
        if field.kind != .Nothing
        {
            return field
        }
    }

    if kind == .Struct
    {
        let lent = lentMember(body, type, name, node)
        if lent.kind != .Nothing
        {
            return lent
        }
    }

    let what = kind == .Enum ? "enum" : kind == .Struct ? "struct" : kind == .Interface ? "interface" : "type"
    return rejectMember(body, what, type, name, node)
}

// Returns the value of a member of an enum, as one of type `type`.
func memberValue(type: TypeId, member: *const EnumMember)->Operand
{
    return member.isData ? Operand.data(type, member.bits, member.count) : Operand.constant(type, member.bits)
}

// Returns a value of an enum, or `Nothing` when it has none of this name.
func enumValue(program: *const Program, type: TypeId, name: NameId)->Operand
{
    let types = ref program.types
    let index = types.get(type).index
    let place = types.findMember(index, name)
    return place == NoValue ? Operand.nothing() : memberValue(type, ref types.members[types.enums[index].firstMember + place])
}

// Returns whether `.name` is a member of a value around it, which needs no expected type.
func isAroundMember(body: *Body, node: NodeId)->bool
{
    let id = body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name))
    if body.owner != Native.Invalid and enumValue(body.program, body.owner, id).kind != .Nothing
    {
        return true
    }

    for subject in body.subjects
    {
        if hasMember(body, subject, id)
        {
            return true
        }
    }

    let self = body.findReceiver()
    return self != 0 and hasMember(body, body.locals[self - 1].value, id)
}

// Marks what a dot without a name before it gives, when it is only read.
private func dotted(value: Operand)->Operand
{
    var result = value
    if value.kind == .Place and not (value.flags & .Mutable)
    {
        result.flags |= .Dotted
    }

    return result
}

// Returns the struct whose `impl` holds the code, or `Invalid`.
func implementedType(body: *const Body)->TypeId
{
    let program = body.program
    var place   = body.parent
    while place != 0 and program.symbols[place].kind != .Struct
    {
        place = program.symbols[place].kind == .Namespace ? 0 : program.symbols[place].parent
    }

    return place != 0 ? program.symbols[place].type : Native.Invalid
}

private func evaluateAutoMember(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program = body.program
    let name    = body.tree().child(node, Slot.AutoMemberAccessExpr.Name)
    let id      = body.nameOf(name)
    if isTagged(program, expected) and namesCase(program, expected, id)
    {
        return buildCase(body, node, expected, id, 0)
    }

    if body.owner != Native.Invalid and enumValue(program, body.owner, id).kind != .Nothing
    {
        return enumValue(program, body.owner, id)
    }

    if body.kindOf(expected) == .Enum
    {
        completeType(program, expected)
        let value = enumValue(program, expected, id)
        if value.kind != .Nothing
        {
            return value
        }
    }

    // The innermost `with` that has the member, then the receiver.
    var i = body.subjects.count
    while i != 0
    {
        i -= 1
        let subject = body.subjects[i]
        if hasMember(body, subject, id)
        {
            return requireInnermost(body, i + 1, subject.type, node) ? dotted(memberOf(body, subject, name)) : Operand.error()
        }
    }

    let self = body.findReceiver()
    if self != 0 and hasMember(body, body.locals[self - 1].value, id)
    {
        let subject = useLocal(body, self)
        return requireInnermost(body, 0, subject.type, node) ? dotted(memberOf(body, subject, name)) : Operand.error()
    }

    let text = program.names.get(id)
    if body.kindOf(expected) == .Enum
    {
        if self != 0 or body.subjects.count != 0
        {
            return rejectAutoScope(body, node, id, expected)
        }

        body.report(.SemaErrAutoScopeMissingEnumValue, node, {"requested-type", program.typeName(expected)}, {"value", text})
        explainMembers(program, expected)
        return Operand.error()
    }

    // A function without a receiver reaches the other ones of its type.
    let around = self == 0 ? implementedType(body) : Native.Invalid
    if around != Native.Invalid and hasMember(body, Operand.typeName(around), id)
    {
        return typeMember(body, around, name)
    }

    // Then the enum of a `switch` around it.
    for item in body.openEnums.toSlice().reversed()
    {
        let value = enumValue(program, item, id)
        if value.kind != .Nothing
        {
            return value
        }
    }

    return rejectAutoName(body, node, id)
}

// Reports a name after a dot that nothing around has.
func rejectAutoName(body: *Body, node: NodeId, id: NameId)->Operand
{
    // One subject alone tells what the member was looked for in.
    let program = body.program
    let name    = body.tree().child(node, Slot.AutoMemberAccessExpr.Name)
    let self    = body.findReceiver()
    if body.subjects.count + (self != 0 ? 1_u64 : 0_u64) == 1
    {
        let subject = self != 0 ? useLocal(body, self) : body.subjects[0]
        let owner   = scopeOfType(program, targetOfSubject(body, subject.type))
        if owner != 0 and program.find(owner, id) != 0
        {
            // Something keeps it from being used here.
            return dotted(memberOf(body, subject, name))
        }

        let kind = body.kindOf(targetOfSubject(body, subject.type))
        if kind == .Struct or kind == .Record
        {
            return rejectAutoMember(body, targetOfSubject(body, subject.type), name, id)
        }
    }

    return rejectAutoScope(body, node, id, Native.Invalid)
}

// Reports a name after a dot that none of the places it can come from has, and names these.
func rejectAutoScope(body: *Body, node: NodeId, name: NameId, expected: TypeId)->Operand
    where ends any Program.kept
{
    let program = body.program
    var types: Array!{TypeId}
    if expected != Native.Invalid
    {
        types.add(expected)
    }

    for subject in body.subjects.toSlice().reversed()
    {
        types.add(targetOfSubject(body, subject.type))
    }

    let self = body.findReceiver()
    if self != 0
    {
        types.add(targetOfSubject(body, body.locals[self - 1].value.type))
    }

    if types.isEmpty() and node == body.untyped
    {
        return body.reject(.SemaErrCannotInferAggregateFieldType, node)
    }

    body.report(.SemaErrCannotComputeAutoScope, node, {"value", program.names.get(name)})
    for type in types where types.count > 1
    {
        program.explain(.SemaNoteAutoScopeHint, {"type", program.typeName(type)})
    }

    return Operand.error()
}

// Returns the type that the members of a subject belong to.
func targetOfSubject(body: *Body, type: TypeId)->TypeId
{
    return TypeTable.isAddress(body.kindOf(type)) ? body.typeOf(type).element : type
}

// Reports a member that a dot does not find in the only subject around.
private func rejectAutoMember(body: *Body, type: TypeId, node: NodeId, name: NameId)->Operand
{
    let text = body.program.names.get(name)
    body.report(.SemaErrAutoScopeMissingStructMember, node, {"requested-type", body.program.typeName(type)}, {"value", text})
    explainMembers(body.program, type)
    return Operand.error()
}

// Checks that the subject which has a member is the innermost one, since a dot that goes on to the one around
// would hide a mistake. `depth` is the place of the subject from the outermost one, and zero for `me`.
//
// The code of a macro also sees the subjects of its caller, which nothing there tells apart.
func requireInnermost(body: *Body, depth: u64, type: TypeId, node: NodeId)->bool
    where ends any Program.kept
{
    if depth == body.subjects.count or body.expansion != 0 or body.subjects.back().kind == .Scope
    {
        return true
    }

    let program = body.program
    let inner   = program.typeName(targetOfSubject(body, body.subjects.back().type))
    body.report(.SemaErrAutoScopeNotInnermost, node, {"type", inner}, {"value", program.names.get(body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name)))})
    program.explain(.SemaNoteAutoScopeHint, {"type", program.typeName(targetOfSubject(body, type))})
    return false
}

// Returns whether a struct has a field, its own or one that it lends with `using`.
func hasField(body: *Body, type: TypeId, name: NameId)->bool
{
    let program = body.program
    let kind    = body.kindOf(type)
    if kind != .Struct and kind != .Record
    {
        return false
    }

    // Its own layout has no use for the fields of a value.
    if program.types.structOf(type).state == .Running
    {
        return false
    }

    completeType(program, type)
    let layout = program.types.structOf(type)
    let first  = layout.firstField
    let count  = layout.fieldCount
    for i in first until first + count
    {
        // Looking inside a field can move the others.
        let field = ref program.types.fields[i]
        if field.name == name
        {
            return true
        }

        if not field.isUsing
        {
            continue
        }

        let whole = field.type
        let inner = TypeTable.isAddress(body.kindOf(whole)) ? body.typeOf(whole).element : whole
        if hasField(body, inner, name)
        {
            return true
        }
    }

    return false
}

// Returns whether something has a member: a field, or a declaration of its type.
func hasMember(body: *Body, subject: Operand, name: NameId)->bool
{
    let program = body.program
    var type    = subject.type
    if subject.kind == .Scope
    {
        return findVisible(program, body.unit, subject.first, name) != 0
    }

    if TypeTable.isAddress(body.kindOf(type))
    {
        type = body.typeOf(type).element
    }

    if body.kindOf(type) != .Struct and body.kindOf(type) != .Record
    {
        return false
    }

    if hasField(body, type, name)
    {
        return true
    }

    if program.types.structOf(type).symbol == 0
    {
        return false
    }

    return hasCallee(body, type, name) or hasImplementation(program, type, name)
}

// ------------------------------------------------------------------------------------------------
// Sequences

// Returns the number of elements of a value or of an enum.
func countOf(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = deref body.typeOf(value.type)
    let kind   = record.kind
    if kind == .CString and value.isValue()
    {
        return countOf(body, viewCString(body, value, node), node)
    }

    if value.kind == .Type or kind == .Enum
    {
        if kind == .Enum
        {
            completeType(body.program, value.type)
            return Operand.constant(Native.IntegerLiteral, body.program.types.enumOf(value.type).memberCount)
        }

        return kind == .Array
               ? Operand.constant(Native.IntegerLiteral, elementCount(body, value.type))
               : rejectNonValue(body, value, node)
    }

    if kind == .Array
    {
        return Operand.constant(Native.IntegerLiteral, elementCount(body, value.type))
    }

    if TypeTable.isPair(kind) and not TypeTable.isDynamic(kind)
    {
        if value.kind == .Data
        {
            return Operand.constant(Native.IntegerLiteral, value.count)
        }

        if value.kind == .Place
        {
            return Operand.place(Native.U64, value.first, value.bits + 8)
        }

        return Operand.value(Native.U64, body.pair(value).second)
    }

    if TypeTable.isInteger(kind) and not TypeTable.isSigned(kind)
    {
        return convert(body, value, Native.U64, node)
    }

    let told = tellSpecial(body, value, "opCount", node)
    if told.kind != .Nothing
    {
        return told
    }

    return body.reject(.SemaErrInvalidCountofType, node, {"type", body.program.typeName(value.type)})
}

// Returns the `count` of a number, which is the number itself.
private func countOfNumber(body: *Body, value: Operand, node: NodeId)->Operand
{
    let kind = body.kindOf(value.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return body.reject(.SemaErrInvalidCountofType, node, {"type", body.program.typeName(value.type)})
    }

    if value.kind == .Constant and body.program.isNegative(value)
    {
        return body.reject(.SemaErrCountNegative, node, {"value", body.program.constantText(value)})
    }

    return settle(body, body.detach(value), node, true)
}

// Returns the number of elements of an array over all the dimensions written together.
private func elementCount(body: *Body, type: TypeId)->u64
{
    let record = body.typeOf(type)
    return record.flags & .Joined ? record.count * elementCount(body, record.element) : record.count
}

private func bufferOf(body: *Body, value: Operand, node: NodeId)->Operand
{
    discard node
    let types  = ref body.program.types
    let record = deref types.get(value.type)
    if record.kind == .Array
    {
        let isConst = record.flags & .Const or not value.hasWritableElements()
        let type    = types.blockPointerTo(types.leafOf(value.type), isConst ? .Const : .Zero)
        let place   = isConst ? value : body.lent(value)
        return place.kind == .Data ? Operand.data(type, place.bits) : Operand.value(type, body.addressOf(place))
    }

    let isText   = record.kind == .CString
    let isString = record.kind == .String
    let element  = isString or isText ? Native.U8 : TypeTable.isDynamic(record.kind) ? Native.Void : record.element
    let isConst  = isString or isText or record.flags & .Const
    let type     = types.blockPointerTo(element, (isConst ? TypeFlags.Const : TypeFlags.Zero) | (types.get(provenType(body, value)).flags & .Maybe))
    if value.kind == .Data
    {
        return Operand.data(type, value.bits)
    }

    return Operand.value(type, isText ? body.scalar(value) : body.pair(value).first)
}

private func evaluateIndex(body: *Body, node: NodeId)->Operand
{
    let isPlace = body.asksPlace
    let value   = evaluateIndexed(body, node)
    return value.isError() ? value : indexOf(body, value, node, isPlace)
}

// Evaluates the value whose element an expression gives.
func evaluateIndexed(body: *Body, node: NodeId)->Operand
{
    let subject = body.tree().slot(node, 0)
    body.asksPlace = false
    let value = evaluatePlace(body, subject)
    body.asksPlace = false
    return value.isValue() or value.isError() ? value : rejectNonValue(body, value, subject)
}

// Returns the element, or the part, of a value that an expression names.
func indexOf(body: *Body, value: Operand, node: NodeId, isPlace: bool)->Operand
{
    let tree = body.tree()
    if tree.kindOf(node) == .IndexListExpr
    {
        return indexList(body, value, node, isPlace)
    }

    let index      = tree.child(node, Slot.IndexExpr.Index)
    let isStructed = specialOwner(body.program, value) != Native.Invalid
    let isRange    = tree.kindOf(index) == .RangeExpr
    if isStructed
    {
        let found = isRange ? sliceSpecial(body, value, index, node) : indexSpecial(body, value, [index], node, isPlace)
        if found.kind != .Nothing
        {
            return found
        }
    }

    return isRange ? slice(body, value, index, node) : elementOf(body, value, index, node)
}

private func indexList(body: *Body, value: Operand, node: NodeId, isPlace: bool)->Operand
{
    let tree = body.tree()
    let list = tree.childList(node, Slot.IndexListExpr.Indices)
    var item = value
    if specialOwner(body.program, value) != Native.Invalid
    {
        let found = indexSpecial(body, value, list, node, isPlace)
        if found.kind != .Nothing
        {
            return found
        }
    }

    for index, i in list
    {
        if item.isError()
        {
            return item
        }

        let isJoined = body.typeOf(item.type).flags & .Joined
        let isLast   = i + 1 == list.count
        if not isJoined and not isLast and not isListed(body, item.type)
        {
            let kind = body.kindOf(body.typeOf(item.type).element)
            let id   = kind == .Array or kind == .Slice
                       ? DiagnosticId.SemaErrIndexNestedOneBracket
                       : DiagnosticId.SemaErrArrayNumDims
            let given = Format.toString("%", list.count)
            let count = Format.toString("%", i + 1)
            return body.reject(id, list[i + 1], {"value", given}, {"count", count})
        }

        item = elementOf(body, item, index, node)
    }

    return item
}

// Returns the distance between two values of type `type` side by side, or reports that it depends on itself.
func strideOf(body: *Body, type: TypeId, node: NodeId)->u64
{
    let program = body.program
    if program.types.kindOf(type) == .Struct
    {
        let layout = deref program.types.structOf(type)
        if layout.state == .Running or layout.isUnset
        {
            if not reportNeeds(program, layout.symbol)
            {
                body.report(.SemaErrCyclicDependency, node, {"sym", program.names.get(layout.name)})
            }

            return 1
        }

        completeType(program, type)
    }

    return body.sizeOf(type)
}

// Returns the bytes of a `cstring`, whose number is counted. One that is null has none.
func viewCString(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    let flags   = program.types.get(value.type).flags & .Const
    let type    = program.types.sliceOf(Native.U8, flags)
    if value.kind == .Data and flags != .Zero
    {
        let data  = ref program.module.data
        var count = 0_u64
        while value.bits + count < data.count and data[value.bits + count] != 0
        {
            count += 1
        }

        return Operand.data(type, value.bits, count)
    }

    let address = body.scalar(value)
    let view    = Operand.value(program.types.blockPointerTo(Native.U8, .Const | .Maybe), address)
    return Operand.value(type, address, body.scalar(callLibrary(body, "lengthOf", [view], node)))
}

// Returns whether a type is the one of an array literal whose elements have different types.
private func isListed(body: *Body, type: TypeId)->bool
{
    return body.kindOf(type) == .Record and body.typeOf(type).flags & .Listed != .Zero
}

// Returns an element of an array literal whose elements have different types, which a constant tells.
private func listedElement(body: *Body, value, index: Operand, node: NodeId)->Operand
{
    let place = indexValue(body, index, node)
    if place.isError()
    {
        return place
    }

    if place.kind != .Constant
    {
        return body.reject(.SemaErrExprNotConst, node)
    }

    let count = body.program.types.structOf(value.type).fieldCount
    if place.bits >= count
    {
        let limit = Format.toString("%", count)
        return body.reject(.SemaErrIndexOutOfRange, node, {"value", body.program.constantText(place)}, {"count", limit})
    }

    return fieldOf(body, value, body.program.names.intern(Format.toString("item%", place.bits)), node)
}

// Returns one element of an array, a slice, a string or a block pointer.
private func elementOf(body: *Body, whole: Operand, indexNode, node: NodeId)->Operand
{
    let program = body.program
    let value   = openCString(body, whole, node)
    let record  = deref body.typeOf(value.type)
    if isTooLarge(body, indexNode)
    {
        return body.reject(.SemaErrIndexTooLarge, indexNode)
    }

    let isDotted = body.tree().kindOf(indexNode) == .AutoMemberAccessExpr
    if isDotted and record.index == 0 and body.subjects.count == 0 and body.findReceiver() == 0
    {
        return body.reject(.SemaErrNotValueExpr, indexNode)
    }

    let index = evaluateValue(body, indexNode, record.kind == .Array ? record.index : 0)
    if index.isError()
    {
        return index
    }

    switch record.kind
    {
    case .Record where record.flags & .Listed:
        return listedElement(body, value, index, indexNode)

    case .BlockPointer where program.types.plainOf(record.element) == Native.Void:
        return rejectVoid(body, value, node)

    case .Array, .Slice, .String, .BlockPointer, .CString, .Variadic:
        break

    case .Pointer where record.flags & .Maybe and body.kindOf(record.element) == .Struct and not (value.flags & .Checked):
        break

    case .Pointer:
        return body.reject(.SemaErrPointerArithmeticValuePtr, node, {"type", program.typeName(value.type)})

    default:
        let place = record.kind == .Struct ? body.tree().slot(node, 0) : node
        return body.reject(.SemaErrTypeNotIndexable, place, {"type", program.typeName(value.type)})
    }

    let isLost = record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data
    if isLost and not isPresent(body, body.tree().slot(node, 0))
    {
        return body.reject(.SemaErrNullableIndex, body.tree().slot(node, 0), {"type", program.typeName(value.type)})
    }

    // An array declared with an enum refuses the values of another one.
    var position = index
    if record.kind == .Array and record.index != 0
    {
        let given = body.kindOf(index.type)
        if given == .Enum and program.types.plainOf(index.type) != record.index
        {
            let wanted = program.typeName(record.index)
            return body.reject(.SemaErrIndexEnumMismatch, indexNode, {"requested-type", wanted}, {"type", program.typeName(index.type)})
        }

        position.type = given == .Enum ? body.typeOf(record.index).element : index.type
    }

    let offset = indexValue(body, position, indexNode)
    if offset.isError()
    {
        return offset
    }

    let element    = record.kind == .String ? Native.U8 : record.element
    let size       = strideOf(body, element, node)
    let isPointer  = record.kind == .BlockPointer
    let isKnown    = offset.kind == .Constant
    let knownCount = record.kind == .Array ? record.count : value.count
    let hasCount   = record.kind == .Array or value.kind == .Data and not isPointer
    if isKnown and value.kind == .Data and hasCount and offset.bits >= knownCount
    {
        let count = Format.toString("%", knownCount)
        return body.reject(.SemaErrIndexOutOfRange, indexNode, {"value", program.constantText(index)}, {"count", count})
    }

    if isKnown and value.kind == .Data
    {
        return partOf(value, body.loadData(element, value.bits + offset.bits * size))
    }

    body.locate(node)
    var base:  Operand
    var count: IrValue = NoValue
    var flags: OperandFlags
    if record.kind == .Array
    {
        base  = body.placeOf(value)
        flags = value.flags & (OperandFlags.Mutable | .Let | .Constant | .Parameter | .Temporary | .Dotted)
        if value.hasWritableElements() and not isVector(body.program, value.type)
        {
            flags = value.flags & .Temporary | .Mutable
        }

        if record.flags & .Const
        {
            flags &= ~OperandFlags.Mutable
        }

        if record.flags & .Simd
        {
            // A lane of a computed vector can be named.
            flags &= ~OperandFlags.Temporary
        }
    }
    else
    {
        if isPointer
        {
            base = Operand.place(element, body.scalar(value))
        }
        else
        {
            let parts = body.pair(value)
            base  = Operand.place(element, parts.first)
            count = parts.second
        }

        if isPointer or record.kind == .CString
        {
            markRaw(body, .Index, node, base.first)
        }

        flags = record.kind == .String or record.kind == .Variadic or record.flags & .Const ? .Zero : .Mutable
    }

    let builder = ref body.builder
    if isKnown
    {
        // An index that an array does not have is only an error once the code runs.
        let isOutside = record.kind == .Array and offset.bits >= record.count
        if (count != NoValue or isOutside) and body.has(.BoundCheck)
        {
            let wanted = builder.constant(.I64, offset.bits)
            let limit  = count != NoValue ? count : builder.constant(.I64, record.count)
            checkIndex(body, wanted, limit, false, indexNode)
        }

        // The address of an element is a value of its own, as with an index that is not known: the analysis of
        // the values only takes a pointer for null where the access itself starts from it.
        var result = Operand.place(element, base.first, base.bits + offset.bits * size, flags)
        if record.kind != .Array and offset.bits != 0
        {
            result.first = builder.compute(.Add, .I64, base.first, builder.constant(.I64, result.bits))
            result.bits  = 0
        }

        body.lastElement = {result.first, NoValue, offset.bits, roomOf(record, value), size}
        return result
    }

    let number = body.scalar(offset)
    if not isPointer and
       record.kind != .CString and
       not body.has(.BoundCheck) and
       body.kindOf(position.type) == .S32
    {
        builder.markIndex(number)
    }

    if not isPointer and body.has(.BoundCheck)
    {
        let limit = count != NoValue ? count : builder.constant(.I64, record.count)
        checkIndex(body, number, limit, TypeTable.isSigned(body.kindOf(position.type)), indexNode)
    }

    let distance = size == 1 ? number : builder.compute(.Mul, .I64, number, builder.constant(.I64, size))
    let room     = roomOf(record, value)

    // A device finds the member that holds an array from what comes before the index: no offset can wait for the access.
    let isApart = body.program.machine.isDevice and base.bits != 0
    let start   = isApart ? builder.compute(.Add, .I64, base.first, builder.constant(.I64, base.bits)) : base.first
    let result  = Operand.place(element, builder.markElement(builder.compute(.Add, .I64, start, distance), room, size), isApart ? 0 : base.bits, flags)
    body.lastElement = {result.first, number, 0, room, size}
    return result
}

// Returns the number of elements that bounds the addresses of the elements of `value`, or zero when none does.
private func roomOf(record: TypeRecord, value: Operand)->u64
    => record.kind == .Array and not (value.flags & .Trailing) ? record.count : 0

// Returns an index as a 64-bit number, reporting a constant below zero.
func indexValue(body: *Body, value: Operand, node: NodeId)->Operand
{
    let kind = body.kindOf(value.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return body.reject(.SemaErrIndexNotInt, node, {"type", body.program.typeName(value.type)})
    }

    if value.kind == .Constant
    {
        if body.program.isNegative(value)
        {
            return body.reject(.SemaErrIndexNegative, node, {"value", body.program.constantText(value)})
        }

        return Operand.constant(Native.U64, value.bits)
    }

    // A negative index becomes larger than any count.
    return Operand.value(Native.U64, resize(body, body.scalar(value), kind, .I64))
}

// Returns the bytes of a `cstring` that is not null, and any other value as it is.
private func openCString(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = body.typeOf(value.type)
    let isOpen = not (record.flags & .Maybe) or value.flags & .Checked
    return record.kind == .CString and isOpen ? viewCString(body, value, node) : value
}

// Reports an index in a pointer whose elements have no size.
private func rejectVoid(body: *Body, value: Operand, node: NodeId)->Operand
{
    let type = body.program.typeName(value.type)
    discard body.rejectToken(.SemaErrPointerArithmeticVoidPtr, node, {"type", type})
    body.report(.SemaNotePointerOperandHasType, body.tree().slot(node, 0), {"type", type})
    return Operand.error()
}

private func slice(body: *Body, whole: Operand, range, node: NodeId)->Operand
{
    var value     = openCString(body, whole, node)
    let program   = body.program
    let types     = ref program.types
    let tree      = body.tree()
    let record    = deref types.get(value.type)
    let isPointer = record.kind == .BlockPointer or record.kind == .Pointer
    if isPointer and types.plainOf(record.element) == Native.Void
    {
        return rejectVoid(body, value, node)
    }

    let isValid = record.kind == .Array or TypeTable.isPair(record.kind) and not TypeTable.isDynamic(record.kind) and record.kind != .Variadic or isPointer or record.kind == .CString
    if not isValid
    {
        return body.reject(.SemaErrTypeNotIndexable, node, {"type", program.typeName(value.type)})
    }

    if record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data
    {
        return body.reject(.SemaErrNullableIndex, body.tree().slot(node, 0), {"type", program.typeName(value.type)})
    }

    let lowNode     = tree.child(range, Slot.RangeExpr.Low)
    let highNode    = tree.child(range, Slot.RangeExpr.High)
    let isInclusive = tree.node(range).flags & NodeFlag.RangeInclusive != 0
    var shape       = isInclusive and highNode != 0 ? SliceShape.InclusiveEnd : .Zero
    var low         = Operand.constant(Native.U64, 0)
    var high        = Operand.nothing()
    if lowNode != 0
    {
        low = indexBound(body, lowNode, ref shape, .SignedStart)
    }

    if highNode != 0
    {
        high = indexBound(body, highNode, ref shape, .SignedEnd)
    }

    if low.isError() or high.isError()
    {
        return Operand.error()
    }

    let isString = record.kind == .String
    let element  = isString ? Native.U8 : record.element
    let isConst  = record.flags & .Const or record.kind == .Array and not value.hasWritableElements()
    let type     = isString ? Native.String : types.sliceOf(element, isConst ? .Const : .Zero)
    value = record.kind == .Array and not isConst ? body.lent(value) : value
    let size   = body.sizeOf(element)
    let isLong = record.kind == .Array or value.kind == .Data and not isPointer
    let known  = record.kind == .Array ? record.count : value.count
    if high.kind == .Nothing
    {
        if isPointer
        {
            return body.reject(.SemaErrTypeNotIndexable, node, {"type", program.typeName(value.type)})
        }

        high = isLong ? Operand.constant(Native.U64, known) : Operand.value(Native.U64, body.pair(value).second)
    }
    else if isInclusive
    {
        if low.kind == .Constant and high.kind == .Constant and low.bits > high.bits
        {
            return rejectRange(body, low, high, range)
        }

        if high.kind == .Constant
        {
            high.bits += high.bits == Swag.U64.Max ? 0 : 1
        }
        else
        {
            high = Operand.value(Native.U64, body.builder.compute(.Add, .I64, high.first, body.builder.constant(.I64, 1)))
        }
    }

    if isPointer
    {
        // The callers of a function only know that a `*T` shows one value, so no reason of a trusted block is enough here.
        if record.kind == .Pointer and
           body.builder.isStrict and
           (high.kind != .Constant or high.bits > 1)
        {
            return body.reject(.StrictErrOneValue, node, {"type", program.typeName(value.type)})
        }

        markRaw(body, .Slice, node)
    }

    if low.kind == .Constant and high.kind == .Constant
    {
        if low.bits > high.bits
        {
            return rejectRange(body, low, high, range)
        }

        if isLong and value.kind == .Data and high.bits > known
        {
            let last = Format.toString("%", high.bits - (isInclusive ? 1_u64 : 0_u64))
            return body.reject(.SemaErrIndexOutOfRange, highNode, {"value", last}, {"count", Format.toString("%", known)})
        }

        if value.kind == .Data
        {
            return Operand.data(type, value.bits + low.bits * size, high.bits - low.bits)
        }
    }

    body.locate(node)
    let builder        = ref body.builder
    let first          = body.scalar(low)
    let last           = body.scalar(high)
    var base:  IrValue
    var limit: IrValue = NoValue
    if record.kind == .Array
    {
        base  = body.addressOf(value)
        limit = builder.constant(.I64, record.count)
    }
    else if isPointer
    {
        base = body.scalar(value)
    }
    else
    {
        let parts = body.pair(value)
        base  = parts.first
        limit = parts.second
    }

    if body.has(.BoundCheck)
    {
        if shape & .InclusiveEnd and high.kind != .Constant
        {
            // The number after the largest one is zero, which would select nothing.
            checkSlice(body, builder.compare(.Eq, .I64, last, builder.constant(.I64, 0)), first, last, limit, shape, range)
        }

        if low.kind != .Constant or low.bits != 0
        {
            checkSlice(body, builder.compare(.LtU, .I64, last, first), first, last, limit, shape, range)
        }

        if limit != NoValue and highNode != 0
        {
            checkSlice(body, builder.compare(.LtU, .I64, limit, last), first, last, limit, shape, range)
        }
    }

    var count = builder.compute(.Sub, .I64, last, first)
    if not body.has(.BoundCheck)
    {
        // Nothing stops an inverted range, which is then empty.
        let isInverted = builder.compare(.LtU, .I64, last, first)
        count = builder.compute(.Select, .I64, builder.constant(.I64, 0), count, isInverted)
    }

    let distance = size == 1 ? first : builder.compute(.Mul, .I64, first, builder.constant(.I64, size))
    return Operand.value(type, builder.compute(.Add, .I64, base, distance), count)
}

private func indexBound(body: *Body, node: NodeId, shape: *SliceShape, signed: SliceShape)->Operand
{
    let value = evaluateValue(body, node)
    if TypeTable.isSigned(body.kindOf(value.type))
    {
        deref shape |= signed
    }

    return value.isError() ? value : indexValue(body, value, node)
}

private func rejectRange(body: *Body, low, high: Operand, node: NodeId)->Operand
{
    let left  = body.program.constantText(low)
    let right = body.program.constantText(high)
    return body.reject(.SemaErrRangeInvalidBounds, node, {"left", left}, {"right", right})
}

// ------------------------------------------------------------------------------------------------
// Conversions and null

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

private func evaluateUnwrap(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree     = body.tree()
    let operator = body.operatorOf(node)
    if operator != .SymBang and operator != .KwdUnwrap
    {
        // What the operand proves is not known after it when nothing uses its value.
        let facts       = saveFacts(body)
        let isDiscarded = body.isDiscarding
        let result      = evaluateGuarded(body, node, expected)
        if isDiscarded
        {
            forgetProofs(body, ref facts)
        }

        return result
    }

    let operand = tree.child(node, Slot.ErrorManagementExpr.Value)
    let outer   = body.asserted
    body.asserted = {node: memberName(tree, operand)}
    var value = evaluate(body, operand, expected)
    let given = body.asserted
    body.asserted = outer
    if value.kind == .Functions
    {
        let word = body.program.tokenText(body.unit, tree.node(node).token)
        return body.reject(.SemaErrNotnullOperandFunction, operand, {"tok", word}, {"value", body.program.names.get(body.nameOf(operand))})
    }

    value = value.isValue() or value.isError() ? value : rejectNonValue(body, value, operand)
    if value.isError() or given.state == .Tested
    {
        return value
    }

    if given.state == .Proven
    {
        let word = body.program.tokenText(body.unit, tree.node(node).token)
        return body.reject(.SemaErrTaggedCaseAlreadyProven, node, {"tok", word}, {"sym", body.program.names.get(body.nameOf(given.node))})
    }

    let record = body.typeOf(value.type)
    if not (record.flags & .Maybe) or value.flags & .Checked and record.kind != .Any
    {
        // The same code can need the word for other types, or at another call.
        if body.expansion != 0 or
           body.program.instance != 0 or
           body.reproven.contains(value.path) or
           body.doubted.contains(value.path)
        {
            var result = value
            result.type = provenType(body, value)
            return result
        }

        let word  = body.program.tokenText(body.unit, tree.node(node).token)
        let inner = tree.child(node, Slot.ErrorManagementExpr.Value)
        return body.reject(.SemaErrNotnullAlreadyProven, inner, {"tok", word}, {"type", body.program.typeName(provenType(body, value))})
    }

    let result = body.program.types.withoutFlags(value.type, .Maybe)
    body.locate(node)
    if value.kind == .Constant and (body.isConstant or value.type != Native.Null and value.bits != 0)
    {
        var present = value
        present.type = result
        return present
    }

    var held = body.detach(value)
    if body.has(.Expect)
    {
        let test = testNonZero(body, held)
        body.builder.trapWhen(body.scalar(invert(body, test)), .NullAddress)
    }

    held.type = result

    // What follows is only reached when the value was there.
    addFact(body, tree.child(node, Slot.ErrorManagementExpr.Value))
    return held
}

private func evaluateFallback(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree  = body.tree()
    let left  = tree.child(node, Slot.NullCoalescingExpr.Left)
    let right = tree.child(node, Slot.NullCoalescingExpr.Right)
    if tree.kindOf(left) == .OptionalChainExpr
    {
        return evaluateChain(body, left, right, expected)
    }

    let value = evaluateValue(body, left, expected)
    if value.isError()
    {
        return value
    }

    let types = ref body.program.types
    if value.type == Native.Null or not TypeTable.acceptsMaybe(types.kindOf(value.type))
    {
        return body.reject(.SemaErrOrelseNotNullableType, tree.child(node, Slot.NullCoalescingExpr.Left), {"type", body.program.typeName(value.type)})
    }

    if not types.allowsNull(value.type) and
       value.kind != .Constant and
       value.kind != .Data and
       value.kind != .Function
    {
        // Nothing reaches the other side, which only has to be of this type.
        let held  = body.detach(value)
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let other = evaluateValue(body, right, value.type)
        let last  = convert(body, other, types.withFlags(value.type, .Maybe), right)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        return last.isError() ? last : held
    }

    let isPresent = value.kind == .Constant and value.type != Native.Null and value.bits != 0
    if value.kind == .Data or value.kind == .Function or isPresent
    {
        // The other side is only checked.
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let other = evaluateValue(body, right, value.type)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        let isWrong = convert(body, other, types.withFlags(value.type, .Maybe), right).isError()
        var result  = value
        result.type = namedByFallback(types, types.withoutFlags(value.type, .Maybe), other.type)
        return isWrong ? Operand.error() : result
    }

    if value.kind == .Constant
    {
        let type      = types.withoutFlags(value.type, .Maybe)
        let other     = evaluateValue(body, right, type)
        let isMissing = other.type == Native.Null or
                        types.allowsNull(other.type) and
                        not (other.flags & .Checked)
        if not isMissing and namedByFallback(types, type, other.type) == other.type
        {
            return other
        }

        return convert(body, other, isMissing ? value.type : type, right)
    }

    // The fallback decides whether the result can still be null.
    let builder = ref body.builder
    let strict  = types.get(value.type).strict
    let isOpen  = strict != 0 and types.allowsNull(body.program.symbols[strict].type)
    let plain   = types.withoutFlags(isOpen ? types.plainOf(value.type) : value.type, .Maybe)
    let present = builder.addBlock()
    let absent  = builder.addBlock()
    let isKept  = builder.addBlock()
    let after   = builder.addBlock()
    let held    = body.detach(value)
    let result  = newRegister(body, plain)
    builder.branch(body.scalar(testNonZero(body, held)), present, absent)
    builder.begin(present)
    var kept = held
    kept.type = plain
    body.store(result, kept)
    builder.jump(isKept)
    builder.begin(absent)
    let facts = saveFacts(body)
    let mark  = body.defers.count
    let other = evaluateValue(body, right, plain)
    mergeFacts(body, ref facts)
    let isNullable = types.allowsNull(value.type) and
                     not other.isError() and
                     types.allowsNull(other.type) and
                     not (other.flags & .Checked)
    var type = isNullable ? value.type : plain
    if types.get(other.type).flags & .Const and types.withoutFlags(other.type, .Const | .Maybe) == types.withoutFlags(type, .Const | .Maybe)
    {
        // What one side forbids to write, the result does too.
        type = types.withFlags(type, .Const)
    }

    let named = namedByFallback(types, type, other.type)
    var given = other
    given.type = named == other.type ? type : other.type
    body.store(result, convert(body, given, type, right))
    var none: Array!{Deferred}
    var built = takeTemporaries(body, mark)
    joinTemporaries(body, ref none, ref built, isKept, after)
    var output = result
    output.type = named
    return output
}

// Returns the type of `value orelse other`, where `type` is the one of the value that is there.
//
// `maybe P` no longer names the strict alias `P`, which the other side still gives to the result.
private func namedByFallback(types: *const TypeTable, type, other: TypeId)->TypeId
{
    let isNamed = types.get(other).strict != 0 and
                  types.get(type).strict == 0 and
                  not types.allowsNull(other) and
                  types.plainOf(other) == type
    return isNamed ? other : type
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

// Writes the value of an arm in the place of the choice.
//
// Either arm is copied there when its type can be, so that the result does not depend on which one
// builds its value. The arm then ends its own. A choice inside another one already holds a copy, and
// `#move` in one arm, or an arm that is converted, asks for the values themselves. `#copy` made the copy.
private func giveArm(body: *Body, target, value: Operand, node: NodeId, isTaken: bool)->bool
{
    let flags = lifetimeOf(body.program, target.type)
    var item  = value
    let tree  = body.tree()
    var inner = node
    while tree.kindOf(inner) == .ParenExpr
    {
        inner = tree.slot(inner, 0)
    }

    let isCopy   = tree.kindOf(inner) == .UnaryExpr and body.operatorOf(inner) == .ModifierCopy
    let isCopied = not isTaken and not isCopy and tree.kindOf(inner) != .ConditionalExpr
    if isCopied and flags & .PostCopy and not (flags & .Unique)
    {
        item.flags &= ~OperandFlags.Owned
    }

    let isGiven = give(body, target, item, node)
    if value.flags & .Owned
    {
        // The value can be where the result of the statement goes next, so it does not wait for its end.
        endNow(body, value)
    }

    return isGiven
}

private func evaluateConditional(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    return evaluateArms(body, node, expected != 0 ? expected : typeOfLists(body, node))
}

// Returns the type for the arms of a `?:` when both are array literals and the elements of one are only numbers
// without type, which then take the type of the others, or `Invalid`.
private func typeOfLists(body: *Body, node: NodeId)->TypeId
{
    let tree   = body.tree()
    let first  = insideParens(tree, tree.child(node, Slot.ConditionalExpr.Then))
    let second = insideParens(tree, tree.child(node, Slot.ConditionalExpr.Else))
    if tree.kindOf(first) != .ArrayLiteral or tree.kindOf(second) != .ArrayLiteral
    {
        return Native.Invalid
    }

    let types  = ref body.program.types
    var lowLeft, lowRight: Operand
    let left   = elementOfLiteral(body, first, ref lowLeft)
    let right  = elementOfLiteral(body, second, ref lowRight)
    let isOpen = TypeTable.isLiteral(types.kindOf(left.type))
    if not left.isValue() or
       not right.isValue() or
       isOpen == TypeTable.isLiteral(types.kindOf(right.type))
    {
        return Native.Invalid
    }

    let type  = isOpen ? right.type : left.type
    let far   = isOpen ? left : right
    let low   = isOpen ? lowLeft : lowRight
    let count = tree.childList(first, Slot.ArrayLiteral.Children).count
    let isFit = accepts(body.program, far, type, {}) and (not low.isValue() or accepts(body.program, low, type, {}))
    return isFit and count == tree.childList(second, Slot.ArrayLiteral.Children).count
           ? body.program.types.arrayOf(type, count)
           : Native.Invalid
}

// Returns whether a literal between braces gives a field its value twice, once by its place and once by a lone name.
private func namesTwice(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    let arm  = insideParens(tree, node)
    var isMixed: bool
    if tree.kindOf(arm) != .StructLiteral
    {
        return false
    }

    for child in tree.childList(arm, Slot.StructLiteral.Children)
    {
        isMixed = isMixed or
                  tree.kindOf(child) == .Identifier or
                  tree.node(child).flags & NodeFlag.ArgumentShorthand != 0
    }

    if not isMixed
    {
        return false
    }

    let tried  = beginAttempt(body.program)
    let result = evaluateItemQuietly(body, node, type)
    endAttempt(body.program, tried)
    return result.isError() and body.program.lastHushed == .SemaErrStructCastDuplicateField
}

// Returns the names and the types that a literal between braces gives, such as `{x: s32, integer}`, or the type `expected`.
private func shapeOfArm(body: *Body, node: NodeId, expected: TypeId)->String
{
    let tree = body.tree()
    let arm  = insideParens(tree, node)
    if tree.kindOf(arm) != .StructLiteral
    {
        return body.program.typeName(expected)
    }

    var text: String = "{"
    for child, i in tree.childList(arm, Slot.StructLiteral.Children)
    {
        let isNamed = tree.kindOf(child) == .NamedArgument
        let value   = isNamed ? tree.child(child, Slot.NamedArgument.Value) : child
        text.append(i != 0 ? ", " : "")
        if isNamed or tree.kindOf(child) == .Identifier
        {
            text.append(body.program.names.get(body.nameOf(child)))
            text.append(": ")
        }

        text.append(body.program.typeName(evaluateItemQuietly(body, value).type).toString())
    }

    text.append("}")
    return text
}

// Reports the arms of `?:` that make different structs of the names and the values they have, unless one of them has
// another error. Returns whether nothing is wrong.
private func checkLiterals(body: *Body, thenNode, elseNode: NodeId, expected: TypeId)->bool
{
    if body.kindOf(expected) != .Struct
    {
        return true
    }

    let isLeft  = namesTwice(body, thenNode, expected)
    let isRight = namesTwice(body, elseNode, expected)
    if not isLeft and not isRight
    {
        return true
    }

    let hadErrors = body.program.errors
    if not isLeft
    {
        discard evaluateItemQuietly(body, thenNode, expected)
    }

    if not isRight
    {
        discard evaluateItemQuietly(body, elseNode, expected)
    }

    if body.program.errors == hadErrors
    {
        discard rejectArms(body, shapeOfArm(body, thenNode, expected), shapeOfArm(body, elseNode, expected), thenNode, elseNode)
    }

    return false
}

private func evaluateArms(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree     = body.tree()
    let types    = ref body.program.types
    let builder  = ref body.builder
    let thenNode = tree.child(node, Slot.ConditionalExpr.Then)
    let elseNode = tree.child(node, Slot.ConditionalExpr.Else)
    if not checkLiterals(body, thenNode, elseNode, expected)
    {
        return Operand.error()
    }

    let onThen = builder.addBlock()
    let onElse = builder.addBlock()
    let after  = builder.addBlock()
    let known  = lowerCondition(body, tree.child(node, Slot.ConditionalExpr.Condition), onThen, onElse)
    let facts  = saveFacts(body)

    // Each arm is evaluated first, then converted at its end once both types are known.
    // The one that is never run can use what only exists at run time.
    let wasConstant = body.isConstant
    body.isConstant = wasConstant and not (known.isKnown() and known.bits == 0)
    builder.begin(onThen)
    applyFacts(body, tree.child(node, Slot.ConditionalExpr.Condition), true)
    let mark   = body.defers.count
    let isLeft = kindOfArm(body, thenNode) == .StructLiteral and
                 expected != 0 and
                 not isMadeOfFields(body, expected)
    let given  = expected != 0 and not isLeft ? 0_u32 : typeForArm(body, thenNode, elseNode)
    let asked  = given != 0 ? given : expected
    var left   = proven(body, body.detach(evaluateGivenItem(body, thenNode, asked)))
    let isOpen = isBareArray(body, elseNode) or left.isError() or TypeTable.isLiteral(types.kindOf(left.type))
    left = settleArm(body, left, expected, thenNode, elseNode)
    let leftEnds = setAside(body, mark)
    let thenEnd  = builder.addBlock()
    builder.jump(thenEnd)
    let passed = saveFacts(body)
    restoreFacts(body, facts)
    body.isConstant = wasConstant and not (known.isKnown() and known.bits != 0)
    builder.begin(onElse)
    applyFacts(body, tree.child(node, Slot.ConditionalExpr.Condition), false)

    // A literal between braces makes the struct of the other arm when the expected type is none.
    let isMade = kindOfArm(body, elseNode) == .StructLiteral and
                 expected != 0 and
                 not isMadeOfFields(body, expected)
    let isOwn = expected == 0 and isOwnerBesideView(body, left.type, elseNode)
    let hint  = isOwn ? 0_u32 :
                isMade and not isOpen ? left.type :
                expected != 0 or isOpen ? expected : left.type
    var right = proven(body, body.detach(evaluateGivenItem(body, elseNode, hint)))
    body.isConstant = wasConstant
    mergeFacts(body, passed)
    mergeFacts(body, facts)
    if left.isError() or right.isError()
    {
        builder.jump(after)
        beginSkipped(builder, thenEnd, after)
        return Operand.error()
    }

    if body.looseFloat != Native.Invalid and
       expected == 0 and
       TypeTable.isLiteral(types.kindOf(left.type)) and
       TypeTable.isLiteral(types.kindOf(right.type)) and
       (left.type == Native.FloatLiteral or right.type == Native.FloatLiteral)
    {
        left  = convert(body, left, body.looseFloat, thenNode)
        right = convert(body, right, body.looseFloat, elseNode)
    }

    let isInteger = left.type == Native.IntegerLiteral and right.type == Native.IntegerLiteral
    if isInteger and TypeTable.isInteger(types.kindOf(expected))
    {
        // Each literal takes the expected type by itself, or does not fit. One that is never chosen does
        // not have to. One computed at run time is converted at the end of its own arm.
        let takesLeft  = not known.isKnown() or known.bits != 0
        let takesRight = not known.isKnown() or known.bits == 0
        left  = takesLeft and left.kind == .Constant ? convert(body, left, expected, thenNode) : left
        right = takesRight and right.kind == .Constant ? convert(body, right, expected, elseNode) : right
        left  = takesLeft ? left : right
        right = takesRight ? right : left
        if left.isError() or right.isError()
        {
            builder.jump(after)
            beginSkipped(builder, thenEnd, after)
            return Operand.error()
        }
    }

    if known.isKnown()
    {
        // The other arm was only checked.
        builder.jump(after)
        beginSkipped(builder, thenEnd, after)
        if known.bits != 0
        {
            body.defers.resize(mark)
            body.defers.add(leftEnds.toSlice())
        }

        let isAsked = expected != 0 and
                      accepts(body.program, left, expected, {}) and
                      accepts(body.program, right, expected, {})
        let type = isAsked ? expected : commonType(body, ref left, ref right, thenNode, elseNode)
        return type == Native.Invalid
               ? rejectArms(body, left, right, thenNode, elseNode)
               : convert(body, known.bits != 0 ? left : right, type, node, joinRole(body, type))
    }

    // A choice between two values that are there is never null.
    let present = types.allowsNull(expected) ? types.withoutFlags(expected, .Maybe) : expected
    let isWhole = present != expected and
                  accepts(body.program, left, present, {}) and
                  accepts(body.program, right, present, {})
    var type = isWhole ? present : expected
    if expected == 0 or
       not accepts(body.program, left, expected, {}) or
       not accepts(body.program, right, expected, {})
    {
        type = commonType(body, ref left, ref right, thenNode, elseNode)
    }

    if type == Native.Invalid
    {
        builder.jump(after)
        beginSkipped(builder, thenEnd, after)
        return rejectArms(body, left, right, thenNode, elseNode)
    }

    let isMoved  = (left.flags | right.flags) & .Moved != .Zero
    let isTaken  = isMoved or left.type != type or right.type != type
    let result   = types.kindOf(type) == .Invalid ? Operand.error() : body.isAggregate(type) ? body.addStorage(type) : newRegister(body, type)
    let slot     = cast(u32, builder.target.slots.count)
    let isGiven  = giveArm(body, result, convert(body, right, type, elseNode, joinRole(body, type)), elseNode, isTaken)
    var onRight  = takeTemporaries(body, mark)
    let rightEnd = builder.addBlock()
    builder.jump(rightEnd)
    builder.begin(thenEnd)
    body.defers.add(leftEnds.toSlice())
    if result.kind == .Place
    {
        // This arm does not run the instruction that computed the address in the other one.
        builder.repeatSlot(slot - 1, result.first)
    }

    left = convert(body, left, type, thenNode, joinRole(body, type))
    if isGiven
    {
        discard giveArm(body, result, left, thenNode, isTaken)
    }

    var onLeft = takeTemporaries(body, mark)
    joinTemporaries(body, ref onRight, ref onLeft, rightEnd, after)
    return own(body, result)
}

private func isBareArray(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    return tree.kindOf(node) == .ArrayLiteral and tree.listOf(node, 0).count != 0
}

// Gives its type to the first arm of `?:` when it computes a number that still adapts, as `1 << count` does.
//
// The instructions that convert it belong to its arm, which ends before the other one starts.
private func settleArm(body: *Body, value: Operand, expected: TypeId, node, other: NodeId)->Operand
{
    if value.type != Native.IntegerLiteral or value.kind == .Constant
    {
        return value
    }

    let type = expected != 0 ? expected : evaluateItemQuietly(body, other).type
    let kind = body.kindOf(type)
    return TypeTable.isInteger(kind) or TypeTable.isFloat(kind) ? convert(body, value, type, node) : settle(body, value, node)
}

private func kindOfArm(body: *Body, node: NodeId)->AstKind => body.tree().kindOf(insideParens(body.tree(), node))

// Returns whether a literal between braces can make a value of a type.
private func isMadeOfFields(body: *Body, type: TypeId)->bool
{
    let kind = body.program.types.storageKind(type)
    return kind == .Struct or kind == .Record or kind == .Any or kind == .Interface
}

// Returns whether the second arm of `?:` is another choice that makes the owner of a text or of items, beside a view.
//
// The whole is then the owner. Taken as a view, it would name a value that ends with its arm.
private func isOwnerBesideView(body: *Body, view: TypeId, node: NodeId)->bool
{
    let kind = body.kindOf(view)
    return (kind == .String or kind == .Slice) and
           kindOfArm(body, node) == .ConditionalExpr and
           body.kindOf(evaluateItemQuietly(body, node).type) == .Struct
}

// Returns the type that the other arm of `?:` gives to one that has none of its own, or zero.
private func typeForArm(body: *Body, node, other: NodeId)->TypeId
{
    let tree   = body.tree()
    let arm    = insideParens(tree, node)
    let kind   = tree.kindOf(arm)
    let isOpen = kind == .StructLiteral or
                 kind == .AutoMemberAccessExpr and
                 not isAroundMember(body, arm) or
                 kind == .ConditionalExpr and
                 isLooseChoice(body, arm)
    let isSame = tree.kindOf(insideParens(tree, other)) == kind and kind != .ConditionalExpr
    if not isOpen or isSame
    {
        return 0
    }

    // A literal has no type to give.
    let type  = evaluateItemQuietly(body, other).type
    let given = body.kindOf(type)
    return TypeTable.isLiteral(given) or kind == .ConditionalExpr and not TypeTable.isNumeric(given) ? 0_u32 : type
}

// Returns a value that was proven not to be null with the type that says so.
func proven(body: *Body, value: Operand)->Operand
    where ends any Program.types
{
    var result = value
    if value.flags & .Checked
    {
        result.type  = body.program.types.withoutFlags(value.type, .Maybe)
        result.flags &= ~OperandFlags.Checked
    }

    return result
}

// Leaves an unused block out of the way and goes on in `after`.
private func beginSkipped(builder: *FunctionBuilder, block, after: u32)
{
    builder.begin(block)
    builder.begin(after)
}

// Returns how the arms of `?:` become a common array type, whose elements only get wider, or a strict alias
// that one of them has.
private func joinRole(body: *Body, type: TypeId)->CastContext
{
    return {role: body.kindOf(type) == .Array or body.typeOf(type).strict != 0 ? .Explicit : .Other}
}

private func rejectArms(body: *Body, left, right: Operand, node, other: NodeId)->Operand
{
    if left.isError() or right.isError()
    {
        return Operand.error()
    }

    return rejectArms(body, body.program.typeName(left.type), body.program.typeName(right.type), node, other)
}

private func rejectArms(body: *Body, first, second: String, node, other: NodeId)->Operand
{
    body.report(.SemaErrConditionalBranchTypes, node, {"left", first}, {"right", second})
    var from, last = 0_u32
    body.program.extentOf(body.unit, other, ref from, ref last)
    body.program.labelRange(body.unit, from, last, Format.toString("operand has type '%'", second))
    return Operand.error()
}

// Returns the strict alias of `maybe T` that one arm of `?:` has when the other one is a `T`, or `Invalid`.
private func strictOfArms(types: *TypeTable, left, right: TypeId)->TypeId
{
    for type, i in [left, right] where types.get(type).strict != 0 and types.allowsNull(type)
    {
        let other = i == 0 ? right : left
        if types.get(other).strict == 0 and types.withFlags(other, .Maybe) == types.plainOf(type)
        {
            return type
        }
    }

    return Native.Invalid
}

// Returns whether an arm of a type becomes one of the type of the other arm.
private func canJoin(program: *Program, arm: Operand, type: TypeId)->bool
{
    let isTruth = program.types.kindOf(type) == .Bool and program.types.kindOf(arm.type) != .Bool
    return not isTruth and accepts(program, arm.kind == .Constant ? Operand.value(arm.type, NoValue) : arm, type, {})
}

// Returns the type both arms of `?:` convert to, or `Invalid`.
//
// Constants that still adapt are settled when nothing else decides.
private func commonType(body: *Body, left, right: *Operand, leftNode, rightNode: NodeId)->TypeId
{
    let program = body.program
    if TypeTable.isNumeric(body.kindOf(left.type)) and TypeTable.isNumeric(body.kindOf(right.type))
    {
        // An integer literal takes the type of the other arm, even when that one is a constant.
        if left.type == Native.IntegerLiteral and
           TypeTable.isInteger(body.kindOf(right.type)) and
           right.type != Native.IntegerLiteral
        {
            deref left = convert(body, deref left, right.type, leftNode)
        }
        else if right.type == Native.IntegerLiteral and
                TypeTable.isInteger(body.kindOf(left.type)) and
                left.type != Native.IntegerLiteral
        {
            deref right = convert(body, deref right, left.type, rightNode)
        }

        let isLiteral = TypeTable.isLiteral(body.kindOf(left.type)) or TypeTable.isLiteral(body.kindOf(right.type))
        if not isLiteral
        {
            // The first arm becomes what the second one is when it can, whatever their values.
            let isRight = accepts(program, Operand.value(left.type, NoValue), right.type, {})
            let isLeft  = isRight or accepts(program, Operand.value(right.type, NoValue), left.type, {})
            return isRight ? right.type : isLeft ? left.type : Native.Invalid
        }

        deref left  = settleBeside(body, deref left, deref right, leftNode)
        deref right = settleBeside(body, deref right, deref left, rightNode)
        if left.isError() or right.isError()
        {
            return Native.Invalid
        }

        // Two constants that still adapt take the type of the widest.
        deref left  = settle(body, deref left, leftNode)
        deref right = settle(body, deref right, rightNode)
        let type = promote(program, left.type, right.type)
        if type != Native.Invalid
        {
            return type
        }

        let isLeft = left.type == Native.U64 and accepts(program, deref right, Native.U64, {})
        return isLeft or right.type == Native.U64 and accepts(program, deref left, Native.U64, {}) ? Native.U64 : Native.Invalid
    }

    let joined = joinArrays(body, left.type, right.type)
    if joined != Native.Invalid
    {
        return joined
    }

    if left.type == right.type
    {
        return left.type
    }

    let named = strictOfArms(ref program.types, left.type, right.type)
    if named != Native.Invalid
    {
        return named
    }

    // The first one becomes what the second one is when it can, whatever their values.
    let bare = program.types.withoutFlags(program.types.plainOf(left.type), .Maybe)
    if bare == program.types.withoutFlags(program.types.plainOf(right.type), .Maybe) and body.kindOf(bare) != .Null
    {
        return program.types.allowsNull(left.type) ? left.type : right.type
    }

    if canJoin(program, deref left, right.type)
    {
        return right.type
    }

    if canJoin(program, deref right, left.type)
    {
        return left.type
    }

    // `null` beside a value makes a `maybe` of it, which is no longer the strict alias that it has.
    if body.kindOf(left.type) == .Null and TypeTable.acceptsMaybe(body.kindOf(right.type))
    {
        return program.types.withFlags(program.types.plainOf(right.type), .Maybe)
    }

    if body.kindOf(right.type) == .Null and TypeTable.acceptsMaybe(body.kindOf(left.type))
    {
        return program.types.withFlags(program.types.plainOf(left.type), .Maybe)
    }

    return Native.Invalid
}

// ------------------------------------------------------------------------------------------------
// Compiler words

// Returns whether an expression is an array literal, or an array that a literal holds.
private func isPartOfLiteral(body: *const Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    if tree.kindOf(node) == .ArrayLiteral
    {
        return true
    }

    var item = node
    while tree.kindOf(item) == .MemberAccessExpr
    {
        item = tree.slot(item, 0)
    }

    return item != node and tree.kindOf(item) == .StructLiteral and body.kindOf(type) == .Array
}

private func evaluateCompilerCall(body: *Body, node: NodeId)->Operand
{
    let program  = body.program
    let argument = body.tree().child(node, Slot.CompilerCallOne.Argument)
    var word     = body.operatorOf(node)
    switch word
    {
    case .CompilerSizeOf, .CompilerAlignOf, .CompilerTypeOf, .CompilerDeclType,
         .CompilerNameOf, .CompilerFullNameOf, .CompilerIsConstExpr:
        break

    case .CompilerInject:
        return evaluateInject(body, node, 0)

    case .CompilerSafety, .CompilerSanity:
        var checks: SafetyChecks
        if not readChecks(program, body.unit, argument, ref checks)
        {
            // Another constant, such as the argument of a macro.
            let value = evaluateConstant(body, argument, Native.Invalid, 0)
            if value.isError()
            {
                return value
            }

            if not value.isKnown() or body.kindOf(value.type) != .Enum
            {
                return body.unsupported(argument, "this set of checks")
            }

            checks = cast(SafetyChecks, cast(u16, value.bits & 0xFFFF))
        }

        let active = word == .CompilerSanity ? sanityOf(body.checks) : body.checks
        return Operand.boolean(active & checks == checks)

    case .CompilerHasTag:
        return hasTag(body, argument)

    case .CompilerDefined:
        return isDefined(body, argument)

    case .CompilerInclude:
        return includeFile(body, argument)

    case .CompilerOffsetOf:
        return offsetOf(body, argument)

    case .CompilerLocation:
        return declarationLocation(body, argument)

    case .CompilerRunes:
        return runesOf(body, argument)

    case .CompilerKindOf:
        let value = lookQuietly(body, argument)
        if body.kindOf(value.type) == .Enum
        {
            completeType(program, value.type)
            return infoOf(program, program.types.enumOf(value.type).underlying)
        }

        word = .CompilerTypeOf

    default:
        return body.unsupported(node, "this compiler instruction")
    }

    if word == .CompilerNameOf
    {
        return nameOfExpression(body, argument)
    }

    if word == .CompilerFullNameOf
    {
        return fullNameOf(body, argument)
    }

    if word == .CompilerTypeOf and namesCode(body, argument)
    {
        return Operand.typeName(useLocal(body, body.findLocal(body.nameOf(argument))).type)
    }

    // A field has a type and a size without a value that holds it.
    let field = word != .CompilerIsConstExpr ? fieldOfType(body, argument) : Operand.nothing()

    // The operand is only looked at: the code it needs is dropped.
    let mark        = body.builder.mark()
    let ends        = body.defers.count
    let facts       = saveFacts(body)
    let wasConstant = body.isConstant
    let wasLooking  = body.isLooking
    body.isConstant = false
    body.isLooking  = true
    var value = word == .CompilerTypeOf and body.tree().kindOf(argument) == .GenericArgListExpr
                ? typeOfSpecialized(body, argument)
                : field.kind == .Type ? field : evaluate(body, argument)
    if isLoose(value)
    {
        value = settle(body, value, argument)
    }

    if word == .CompilerDeclType and
       value.kind != .Data and
       value.isValue() and
       isInfoPointer(program, value.type)
    {
        // The type is the one that this description is for, when it is known.
        let tried = beginAttempt(program)
        let known = evaluateConstant(body, argument, value.type, 0)
        endAttempt(program, tried)
        value = known.kind == .Data ? known : value
    }

    body.isConstant = wasConstant
    body.isLooking  = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    if value.isError()
    {
        return value
    }

    if value.kind == .Type and value.second != 0
    {
        return {kind: .Type, type: value.type, first: 1}
    }

    if word == .CompilerIsConstExpr
    {
        return Operand.boolean(value.isKnown() or value.kind == .Type or isPureCall(body, argument))
    }

    if word == .CompilerDeclType
    {
        let type = value.kind == .Type ? value.type : typeOfInfo(program, value)
        if type != Native.Invalid
        {
            completeType(program, type)
            return Operand.typeName(program.types.unnamed(type))
        }
    }

    if value.kind == .Functions and word == .CompilerTypeOf
    {
        let choices = functionsNamed(body, value.first)
        let symbol  = deref ref program.symbols[choices.isEmpty() ? value.first : choices[0]]
        if choices.count > 1
        {
            return rejectAmbiguous(body, argument, symbol.name, choices.toSlice())
        }

        let type = typeOfFunction(body, symbol, argument)
        return type == Native.Invalid ? Operand.error() : {kind: .Type, type: type, first: 1}
    }

    if value.kind == .Generic and word == .CompilerTypeOf
    {
        value = genericType(body, value)
        return value.kind == .Type ? {kind: .Type, type: value.type, first: 1} : rejectNonValue(body, value, argument)
    }

    if value.kind == .Type and value.first != 0 and word == .CompilerTypeOf
    {
        value = infoOf(program, value.type)
    }

    if value.isValue()
    {
        value = settle(body, value, argument)
        if isPartOfLiteral(body, argument, value.type)
        {
            // The literal itself cannot be written.
            value.type = program.types.withFlags(value.type, .Const)
        }
    }
    else if value.kind != .Type
    {
        let id = word == .CompilerSizeOf
                 ? DiagnosticId.SemaErrInvalidSizeof
                 : DiagnosticId.SemaErrInvalidAlignof
        return word == .CompilerTypeOf or word == .CompilerDeclType ? rejectNonValue(body, value, argument) : rejectFamily(body, id, value, argument)
    }

    completeType(program, value.type)
    if word != .CompilerTypeOf and isIncomplete(program, value.type)
    {
        // One of its fields was refused where it is declared.
        return Operand.error()
    }

    let record = body.typeOf(value.type)
    switch word
    {
    case .CompilerSizeOf:
        return Operand.constant(Native.U64, record.size)

    case .CompilerAlignOf:
        return Operand.constant(Native.U64, record.align)

    default:

        // Its members are those of its description.
        return {kind: .Type, type: value.type, first: 1}
    }
}

// Returns whether a type holds a field whose type was refused, so that its size is not known.
private func isIncomplete(program: *Program, type: TypeId)->bool
{
    var held = type
    while program.types.get(held).kind == .Array
    {
        held = program.types.get(held).element
    }

    let kind = program.types.get(held).kind
    if kind != .Struct and kind != .Record
    {
        return false
    }

    let layout = deref program.types.structOf(held)
    for i in layout.fieldCount
    {
        let field = program.types.fields[layout.firstField + i].type
        if field == Native.Invalid or isIncomplete(program, field)
        {
            return true
        }
    }

    return false
}

// Returns a tag of the program, or null.
private func findTag(program: *const Program, name: string)->maybe *const CompilerTag
{
    for ref tag in program.tags where tag.name == name
    {
        return tag
    }

    return null
}

// Evaluates `#gettag(name, type, value)`, where the value is for a tag that does not exist.
private func readTag(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let list    = body.tree().childList(node, Slot.CompilerCall.Children)
    let name    = convert(body, evaluateConstant(body, list[0], Native.Invalid, 0), Native.String, list[0])
    let type    = resolveType(body, list[1])
    if name.isError() or type == Native.Invalid
    {
        return Operand.error()
    }

    let other = convert(body, evaluateConstant(body, list[2], type, 0), type, list[2])
    let tag   = findTag(program, program.dataText(name))
    if other.isError() or tag == null
    {
        return other
    }

    var value: Operand
    switch tag.kind
    {
    case .Bool:     value = Operand.boolean(tag.bits != 0)
    case .Integer:  value = literalOf(WideInteger.fromBits(tag.bits, true))
    case .Unsigned: value = Operand.constant(Native.U64, tag.bits)
    case .Float:    value = Operand.constant(Native.FloatLiteral, tag.bits)
    case .Text:     value = program.stringOperand(tag.text)
    }

    return convert(body, value, type, list[1])
}

// Evaluates `#include`, the bytes of a file whose path starts at the directory of the source.
private func includeFile(body: *Body, argument: NodeId)->Operand
{
    let program = body.program
    let value   = evaluateConstant(body, argument, Native.Invalid, 0)
    let given   = convert(body, value, Native.String, argument)
    if given.isError()
    {
        return given
    }

    let text = program.dataText(given)
    let path = Path.isRooted(text)
               ? String.from(text)
               : Path.combine(Path.directoryName(program.units[body.unit].source.path.toString()), text)
    let bytes = catch File.readAllBytes(path)
    {
        return body.reject(.SemaErrCompilerError, argument, {"because", Format.toString("cannot read file '%'", path)})
    }

    program.included.add(path)
    let start = program.addData(bytes.count, 16)
    if bytes.count != 0
    {
        Memory.copy(ref program.module.data[start], ref bytes[0], bytes.count)
    }

    return Operand.data(program.types.arrayOf(Native.U8, bytes.count), start)
}

private func hasTag(body: *Body, argument: NodeId)->Operand
{
    let value = evaluateConstant(body, argument, Native.Invalid, 0)
    let text  = convert(body, value, Native.String, argument)
    if text.isError()
    {
        return text
    }

    return Operand.boolean(findTag(body.program, body.program.dataText(text)) != null)
}

private func isDefined(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()

    // Conditions are applied in the order of the sources, so their outcome cannot depend on one another.
    if body.program.choosing != 0 and not checkDefinedSubject(body, node)
    {
        return Operand.error()
    }

    if tree.kindOf(node) == .Identifier
    {
        let name  = body.nameOf(node)
        let found = findName(body, name)
        let local = body.findLocal(name)
        if local != 0
        {
            body.locals[local - 1].isUsed = true
        }

        return Operand.boolean(local != 0 or found.symbol != 0 or found.owner != Native.Invalid)
    }

    if tree.kindOf(node) != .MemberAccessExpr
    {
        return body.unsupported(node, "'#defined' for this expression")
    }

    // What is before the dot is only looked at.
    let left  = tree.child(node, Slot.MemberAccessExpr.Left)
    let owner = lookQuietly(body, left)
    if owner.isError()
    {
        return Operand.boolean(false)
    }

    let name = body.nameOf(tree.child(node, Slot.MemberAccessExpr.Name))
    completeType(body.program, owner.type)
    return Operand.boolean(hasMember(body, owner, name) or not lookQuietly(body, node).isError())
}

// Evaluates an expression without its code and without its errors.
//
// `keepsFacts` keeps what it proves, for something else that is only looked at.
func lookQuietly(body: *Body, node: NodeId, keepsFacts = false)->Operand
{
    let mark        = body.builder.mark()
    let ends        = body.defers.count
    let facts       = saveFacts(body)
    let wasConstant = body.isConstant
    let wasLooking  = body.isLooking
    let tried       = beginAttempt(body.program)
    body.isConstant = false
    body.isLooking  = true
    let value = evaluate(body, node)
    body.isConstant = wasConstant
    body.isLooking  = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    endAttempt(body.program, tried)
    if not keepsFacts
    {
        restoreFacts(body, ref facts)
    }

    return value
}

// Returns the offset of a field that others lend in place plus one, or zero.
private func lentOffset(body: *Body, type: TypeId, name: NameId)->u64
{
    let types = ref body.program.types
    completeType(body.program, type)
    let layout = deref types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref types.fields[layout.firstField + i]
        if field.name == name
        {
            return field.offset + 1
        }

        let kind  = types.kindOf(field.type)
        let isIn  = field.isUsing and (kind == .Struct or kind == .Record)
        let inner = isIn ? lentOffset(body, field.type, name) : 0_u64
        if inner != 0
        {
            return field.offset + inner
        }
    }

    return 0
}

private func offsetOf(body: *Body, node: NodeId)->Operand
{
    let tree  = body.tree()
    let local = tree.kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0_u32
    if local != 0
    {
        body.locals[local - 1].isUsed = true
        return body.locals[local - 1].isParam
               ? body.unsupported(node, "'#offsetof' for a parameter")
               : Operand.constant(Native.U64, body.locals[local - 1].offset)
    }

    if tree.kindOf(node) != .MemberAccessExpr
    {
        return body.reject(.SemaErrInvalidOffsetof, node)
    }

    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let owner = evaluate(body, tree.child(node, Slot.MemberAccessExpr.Left))
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    let kind = owner.isError() ? TypeKind.Invalid : body.kindOf(owner.type)
    if owner.isError()
    {
        return owner
    }

    if kind != .Struct and kind != .Record
    {
        return body.reject(.SemaErrInvalidOffsetof, node)
    }

    completeType(body.program, owner.type)
    let name  = tree.child(node, Slot.MemberAccessExpr.Name)
    let types = ref body.program.types
    let index = findField(types, deref types.structOf(owner.type), body.nameOf(name))
    let lent  = index == NoValue ? lentOffset(body, owner.type, body.nameOf(name)) : 0_u64
    if lent != 0
    {
        return Operand.constant(Native.U64, lent - 1)
    }

    return index == NoValue
           ? body.reject(.SemaErrInvalidOffsetof, node)
           : Operand.constant(Native.U64, types.fields[index].offset)
}

// Evaluates `#runes`, the characters of a known string.
private func runesOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let given   = evaluateConstant(body, node, Native.Invalid, 0)
    if given.isError()
    {
        return given
    }

    if body.kindOf(given.type) != .String
    {
        return body.reject(.SemaErrInvalidType, node, {"type", program.typeName(given.type)}, {"requested-type", "string"})
    }

    let value = convert(body, given, Native.String, node)
    let text  = program.dataText(value)
    let bytes = cast([..] const u8, text)
    var runes: Array!{rune}
    var at    = 0_u64
    while at < bytes.count
    {
        let next = Utf8.decodeRune(bytes[at until bytes.count])
        runes.add(next.c)
        at += Math.max(next.eat, 1)
    }

    let offset = program.addData(runes.count * #sizeof(rune), #sizeof(rune))
    for item, i in runes
    {
        program.writeData(offset + i * #sizeof(rune), #sizeof(rune), cast(u64, cast(u32, item)))
    }

    return {kind: .Data, type: program.types.sliceOf(Native.Rune, .Const), bits: offset, count: runes.count}
}

// Evaluates `#stringof`, which joins the text of types and constants.
private func evaluateStringOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    if body.operatorOf(node) == .CompilerGetTag
    {
        return readTag(body, node)
    }

    if body.operatorOf(node) != .CompilerStringOf
    {
        return body.unsupported(node, "this compiler instruction")
    }

    var text: String
    let children = body.tree().childList(node, Slot.CompilerCall.Children)
    return joinText(body, children, ref text) ? program.stringOperand(text.toString()) : Operand.error()
}

// Adds the text of types and constants to `text`. Returns false after an error.
func joinText(body: *Body, children: [..] const u32, text: *String)->bool
{
    let program = body.program
    for child in children
    {
        // Code given to a macro is its own text.
        if namesCode(body, child)
        {
            let code        = ref body.codes[useLocal(body, body.findLocal(body.nameOf(child))).first]
            let unit        = body.expansions[code.site.expansion].unit
            var first, last = 0_u32
            program.extentOf(unit, code.node, ref first, ref last)
            let tokens = ref program.units[unit].syntax.tokens
            let start  = tokens.items[first].start
            text.append(program.units[unit].source.slice(start, tokens.items[last].start + tokens.lengthOf(last) - start))
            continue
        }

        // A name that is not constant gives its text, so its value is only looked at.
        let mark        = body.builder.mark()
        let ends        = body.defers.count
        let wasConstant = body.isConstant
        body.isConstant = false
        let value = evaluate(body, child)
        if value.isError()
        {
            body.isConstant = wasConstant
            return false
        }

        body.builder.rewind(mark)
        body.defers.resize(ends)
        defer body.isConstant = wasConstant
        if value.kind == .Type
        {
            text.append(program.typeName(value.type).toString())
        }
        else if body.kindOf(value.type) == .String and value.kind == .Data
        {
            text.append(program.dataText(value))
        }
        else if value.kind == .Constant
        {
            text.append(program.constantText(value).toString())
        }
        else
        {
            // Anything else gives its name.
            let name = nameOfExpression(body, child)
            if name.isError()
            {
                return false
            }

            text.append(program.dataText(name))
        }
    }

    return true
}

private func nameOfExpression(body: *Body, node: NodeId)->Operand
{
    // Returns whether a value names one function at most.
    func isSingle(body: *Body, value: Operand, name, node: NodeId)->bool
    {
        if value.kind != .Functions
        {
            return true
        }

        let choices = functionsNamed(body, value.first)
        if choices.count > 1
        {
            discard rejectAmbiguous(body, node, body.nameOf(name), choices.toSlice())
        }

        return choices.count <= 1
    }

    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .Identifier:
        let value = evaluate(body, node)
        if value.isError() or not isSingle(body, value, node, node)
        {
            return Operand.error()
        }

        return body.program.stringOperand(value.kind == .Type ? body.program.typeName(value.type).toString() : body.program.names.get(body.nameOf(node)))

    case .MemberAccessExpr:
        let field = fieldOfType(body, node)
        let value = field.kind == .Nothing ? evaluateItemQuietly(body, node) : field
        let name  = tree.slot(node, 1)
        return value.isError() or not isSingle(body, value, name, node)
               ? Operand.error()
               : body.program.stringOperand(body.program.names.get(body.nameOf(name)))

    default:
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let facts = saveFacts(body)
        let value = evaluate(body, node)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
        if value.kind == .Type
        {
            return body.program.stringOperand(body.program.typeName(value.type).toString())
        }

        return value.isError() ? value : body.reject(.SemaErrFailedNameof, node)
    }
}

// Returns the type of the field that `Struct.field` names, with nothing to hold it, or `Nothing` for anything else.
private func fieldOfType(body: *Body, node: NodeId)->Operand
{
    let tree    = body.tree()
    let program = body.program
    var base    = node
    while tree.kindOf(base) == .MemberAccessExpr
    {
        base = tree.child(base, Slot.MemberAccessExpr.Left)
    }

    if base == node or tree.kindOf(base) != .Identifier and tree.kindOf(base) != .GenericArgListExpr
    {
        return Operand.nothing()
    }

    let left  = tree.child(node, Slot.MemberAccessExpr.Left)
    let field = fieldOfType(body, left)
    let owner = field.kind == .Nothing ? evaluateItemQuietly(body, left) : field
    if owner.kind != .Type
    {
        return owner.isError() ? owner : Operand.nothing()
    }

    completeType(program, owner.type)
    let kind = body.kindOf(owner.type)
    return kind == .Struct or kind == .Record ? typeOfField(body, owner.type, body.nameOf(tree.slot(node, 1)), node) : Operand.nothing()
}

// Returns the type of a field of a struct, or of one that it borrows, or `Nothing`.
private func typeOfField(body: *Body, type: TypeId, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(type)
    let own     = findField(ref program.types, layout, name)
    if own != NoValue
    {
        return Operand.typeName(program.types.fields[own].type)
    }

    let lending = findLending(body, type, name, ref declaresField)
    if lending.other != NoValue
    {
        return rejectLending(body, type, name, lending, node)
    }

    return lending.first == NoValue
           ? Operand.nothing()
           : typeOfField(body, lentType(program, program.types.fields[layout.firstField + lending.first].type), name, node)
}

// Evaluates `#fullnameof`: the name of what an expression refers to, after those of the scopes that hold it.
private func fullNameOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let field   = fieldOfType(body, node)
    let isField = field.kind == .Type
    let value   = field.kind == .Nothing ? evaluateItemQuietly(body, node) : field
    if value.isError()
    {
        return value
    }

    let kind     = tree.kindOf(node)
    let isMember = kind == .MemberAccessExpr
    let name     = isMember or kind == .Identifier ? body.nameOf(isMember ? tree.slot(node, 1) : node) : 0_u32
    if value.kind == .Type and not isField
    {
        return program.stringOperand(fullTypeName(program, value.type).toString())
    }

    if value.kind == .Scope or value.kind == .Functions or value.kind == .Generic
    {
        return program.stringOperand(scopedName(program, value.first).toString())
    }

    if name == 0
    {
        return body.reject(.SemaErrFailedNameof, node)
    }

    if not isMember
    {
        let found = body.findLocal(name) == 0 ? findSymbol(body, name) : 0_u32
        return program.stringOperand(found == 0 ? String.from(program.names.get(name)).toString() : scopedName(program, found).toString())
    }

    // The scope, the enum or the struct that holds a member comes before its name.
    let owner = evaluateItemQuietly(body, tree.child(node, Slot.MemberAccessExpr.Left))
    if owner.isError()
    {
        return owner
    }

    var type = owner.type
    if TypeTable.isAddress(body.kindOf(type))
    {
        type = body.typeOf(type).element
    }

    let first = owner.kind == .Scope ? scopedName(program, owner.first) : fullTypeName(program, type)
    return program.stringOperand(Format.toString("%.%", first.toString(), program.names.get(name)).toString())
}

// Evaluates an expression without its code, but with its errors.
func evaluateItemQuietly(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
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
    restoreFacts(body, ref facts)
    return value
}

// Returns a value of an enum that every program finds in the `Swag` namespace.
private func namedConstant(body: *Body, node: NodeId, type, value: string)->Operand
{
    let program = body.program
    let space   = program.find(RootSymbol, program.names.intern("Swag"))
    let found   = symbolOperand(body, program.find(space, program.names.intern(type)), node)
    completeType(program, found.type)
    return enumValue(program, found.type, program.names.intern(value))
}

// Returns what holds the current code for `#scopename`: the type of its `impl`, its function or its
// namespace, or zero. The code of a mixin belongs to what calls it.
private func enclosingScope(body: *Body)->SymbolId
{
    let program   = body.program
    var expansion = body.expansion
    while expansion != 0 and body.expansions[expansion].isMixin
    {
        expansion = body.expansions[expansion].caller
    }

    let isHere   = body.expansions.isEmpty()
    let index    = isHere ? body.function : body.expansions[expansion].function
    let receiver = isHere ? body.receiver : body.expansions[expansion].receiver

    if receiver != Native.Invalid and program.types.kindOf(receiver) == .Struct
    {
        return program.types.structOf(receiver).symbol
    }

    if receiver != Native.Invalid and program.types.kindOf(receiver) == .Enum
    {
        return program.types.enumOf(receiver).symbol
    }

    let isNamed = index != NoValue and
                  program.function(index).symbol != 0 and
                  not program.function(index).isLambda
    var result = isNamed ? program.function(index).symbol : body.parent
    while result != 0 and program.symbols[result].name == 0
    {
        result = program.symbols[result].parent
    }

    return result
}

// Returns the name of a scope after those of the scopes that hold it, without generic arguments.
private func plainScopeName(program: *const Program, scopeSymbol: SymbolId)->String
{
    let symbol = ref program.symbols[scopeSymbol]
    let isMade = symbol.kind == .Struct and symbol.index != 0
    let name   = isMade ? program.generics[program.instances[symbol.index - 1].generic].name : symbol.name

    // A function inside of another one only has its own name.
    var parent = symbol.parent
    while parent != 0 and program.symbols[parent].name == 0 and symbol.kind != .Function
    {
        parent = program.symbols[parent].parent
    }

    if parent == 0 or program.symbols[parent].name == 0 or isModuleSpace(program, parent)
    {
        return String.from(program.names.get(name))
    }

    return Format.toString("%.%", plainScopeName(program, parent).toString(), program.names.get(name))
}

private func evaluateCompilerLiteral(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let token   = body.tree().node(node).token
    switch body.operatorOf(node)
    {
    case .CompilerLine:
        let start = program.units[body.unit].syntax.tokens.items[token].start
        var line  = 1_u64
        for c in program.units[body.unit].source.slice(0, start)
        {
            line += c == '\n' ? 1 : 0
        }

        return Operand.constant(Native.IntegerLiteral, line)

    case .CompilerOs:
        let isAsked = program.isSetup and not program.units[body.unit].isOwn
        return namedConstant(body, node, "TargetOs", (isAsked ? program.target : program.system) == .Windows ? "Windows" : "Linux")

    case .CompilerCommand:
        return namedConstant(body, node, "CompilerCommand", program.hasTests ? "Test" : "Build")

    case .CompilerArch:
        return namedConstant(body, node, "TargetArch", program.machine.name)

    case .CompilerSwcVersion:
        return Operand.constant(Native.IntegerLiteral, CompilerVersion)

    case .CompilerSwagOs:
        return namedConstant(body, node, "TargetOs", #os == Swag.TargetOs.Windows ? "Windows" : "Linux")

    case .CompilerCpu:
        return program.stringOperand(program.cpu.toString())

    case .CompilerBuildCfg:
        return program.stringOperand(program.configuration.toString())

    case .CompilerScopeName:
        let scopeSymbol = enclosingScope(body)
        return scopeSymbol != 0 ? program.stringOperand(plainScopeName(program, scopeSymbol).toString()) : program.stringOperand("")

    case .CompilerSwcRevision:
        return Operand.constant(Native.IntegerLiteral, CompilerRevision)

    case .CompilerSwcBuildNum:
        return Operand.constant(Native.IntegerLiteral, CompilerBuildNum)

    case .CompilerFile:
        return program.stringOperand(program.units[body.unit].source.path.toString())

    case .CompilerCurLocation:
        return expressionLocation(body, node)

    case .CompilerCallerLocation:
        return body.reject(.SemaErrCallerLocationDefaultOnly, node)

    case .CompilerModule:
        return program.stringOperand(moduleName(program, body.unit).toString())

    default:
        return body.unsupported(node, "this compiler word")
    }
}
