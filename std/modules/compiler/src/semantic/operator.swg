#global internal
#global namespace Semantic

using Core, Core.Math, Swag

// Returns where an element or a field of a constant is in the module data, or `Nothing`.
private func constantPlace(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind == .ParenExpr
    {
        return constantPlace(body, tree.slot(node, 0))
    }

    if kind != .IndexExpr and kind != .MemberAccessExpr
    {
        return Operand.nothing()
    }

    let left = tree.slot(node, 0)
    var base = evaluate(body, left)
    if not body.isAggregate(base.type)
    {
        // An element of a slice is reached through its address.
        let isView = base.kind == .Data and body.kindOf(base.type) == .Slice and kind == .IndexExpr
        if not isView
        {
            return Operand.nothing()
        }
    }
    else if base.kind != .Data
    {
        base = constantPlace(body, left)
    }

    if base.kind != .Data
    {
        return Operand.nothing()
    }

    if kind == .MemberAccessExpr
    {
        let layout = deref body.program.types.structOf(base.type)
        let index  = findField(ref body.program.types, layout, body.nameOf(tree.slot(node, 1)))
        if index == NoValue
        {
            return Operand.nothing()
        }

        let field = deref ref body.program.types.fields[index]
        return Operand.data(field.type, base.bits + field.offset)
    }

    let element = body.typeOf(base.type).element
    let index   = evaluate(body, tree.slot(node, 1))
    return index.kind == .Constant
           ? Operand.data(element, base.bits + index.bits * body.sizeOf(element))
           : Operand.nothing()
}

// Returns whether the address of a struct parameter, or of one of its fields, lets something write there.
//
// The function is then written again with its own copy of the value.
private func lendsParameter(body: *Body, value: Operand, operand: NodeId, expected: TypeId)->bool
{
    let tree = body.tree()
    var root = operand
    while tree.kindOf(root) == .MemberAccessExpr or tree.kindOf(root) == .ParenExpr
    {
        root = tree.slot(root, 0)
    }

    // An address that is only compared, or a value that has no copy, stays the one of the caller.
    let index = tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0_u32
    if index == 0 or
       body.compared == operand or
       not (value.flags & .Parameter) or
       body.typeOf(expected).kind == .Pointer and
       body.typeOf(expected).flags & .Const
    {
        return false
    }

    let local = ref body.locals[index - 1]
    if lifetimeOf(body.program, local.value.type) & .Unique or
       not local.isParam or
       local.isExpanded or
       local.isOuter or
       body.kindOf(local.value.type) != .Struct
    {
        return false
    }

    if not body.isLooking and not body.written.contains(local.name)
    {
        body.written.add(local.name)
    }

    return true
}

// Returns the type of a part of the receiver or of a `let` variable that names and indices reach without following an
// address, or `Native.Invalid`.
//
// `.x`, `x` and `values[i]` are read-only where `me` or `values` is, but a cast can take their address to write there.
// The whole variable, what a written `me` reaches and what is known at compile time stay read-only. `isWhole` is set
// for the whole, and `isComputed` once an index is only known when the program runs.
private func partByName(body: *Body, node: NodeId, isWhole: bool, isComputed = false)->TypeId
{
    let tree  = body.tree()
    let types = ref body.program.types
    switch tree.kindOf(node)
    {
    case .Identifier:
        let name  = body.nameOf(node)
        let index = body.findLocal(name)
        if index != 0
        {
            let local   = ref body.locals[index - 1]
            let isFixed = isWhole or
                          local.isParam or
                          local.isFixed or
                          not (local.value.flags & .Let) or
                          local.known.isKnown() and
                          not isComputed
            return isFixed ? Native.Invalid : local.value.type
        }

        let field = body.receiver != Native.Invalid ? findField(types, types.structOf(body.receiver), name) : NoValue
        return field == NoValue ? Native.Invalid : types.fields[field].type

    case .AutoMemberAccessExpr:
        let name  = body.nameOf(tree.child(node, Slot.AutoMemberAccessExpr.Name))
        let field = body.receiver != Native.Invalid ? findField(types, types.structOf(body.receiver), name) : NoValue
        return field == NoValue ? Native.Invalid : types.fields[field].type

    case .MemberAccessExpr:
        let name = tree.child(node, Slot.MemberAccessExpr.Name)
        let left = partByName(body, tree.child(node, Slot.MemberAccessExpr.Left), false, isComputed)
        if tree.kindOf(name) != .Identifier or
           left == Native.Invalid or
           body.kindOf(left) != .Struct and
           body.kindOf(left) != .Record
        {
            return Native.Invalid
        }

        let field = findField(types, types.structOf(left), body.nameOf(name))
        return field == NoValue ? Native.Invalid : types.fields[field].type

    case .IndexExpr:
        let index    = lookQuietly(body, tree.child(node, Slot.IndexExpr.Index))     // Its code is already written
        let isLooked = isComputed or not index.isKnown()
        let left     = partByName(body, tree.child(node, Slot.IndexExpr.Value), false, isLooked)
        return body.kindOf(left) == .Array ? body.typeOf(left).element : Native.Invalid

    default:
        return Native.Invalid
    }
}

private func evaluateReference(body: *Body, node, operand: NodeId, expected: TypeId)->Operand
{
    let program = body.program
    let types   = ref program.types
    let value   = openSlot(body, evaluateSlot(body, operand), operand)
    if value.isError()
    {
        return value
    }

    writeContract(body, operand, 0)

    // What holds the address can change the place without being seen.
    forgetPath(body, value.path)
    if value.kind == .Functions
    {
        return referFunction(body, value, node, expected)
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, operand)
    }

    let isArray = body.kindOf(value.type) == .Array and not isVector(program, value.type)
    if value.kind == .Data and body.isAggregate(value.type)
    {
        let type = isArray ? types.blockPointerTo(value.type, .Const) : types.pointerTo(value.type, .Const)
        return Operand.data(type, value.bits)
    }

    if value.isKnown() and value.local == 0
    {
        let stored = constantPlace(body, operand)
        let form   = body.tree().kindOf(operand)
        if stored.kind != .Data and form == .UnaryExpr and body.operatorOf(operand) == .KwdDeref
        {
            return evaluateValue(body, body.tree().child(operand, Slot.UnaryExpr.Value))
        }

        return stored.kind == .Data
               ? Operand.data(types.pointerTo(value.type, .Const), stored.bits)
               : body.reject(.SemaErrTakeAddressConstant, operand)
    }

    // A part of a value without name has an address too, which must not leave the statement.
    let form   = body.tree().kindOf(operand)
    let isPart = form == .MemberAccessExpr or form == .IndexExpr
    if value.kind != .Place or value.flags & .Temporary and not isPart or isLaneCopy(program, value)
    {
        return rejectAddress(body, node, operand)
    }

    body.locate(node)

    // A parameter has its own copy of what is not shared with the caller.
    let isOwn = value.flags & .Parameter and
                value.local != 0 and
                not body.locals[value.local - 1].isFixed and
                body.tree().kindOf(operand) == .Identifier and
                not body.isAggregate(value.type)
    let isWritable = isOwn or
                     value.flags & .Temporary != .Zero or
                     lendsParameter(body, value, operand, expected) or
                     (isArray ? value.hasWritableElements() : cast(bool, value.flags & .Mutable))
    let flags   = isWritable ? TypeFlags.Zero : .Const
    let type    = isArray ? types.blockPointerTo(value.type, flags) : types.pointerTo(value.type, flags)
    var address = body.addressOf(value)
    let element = body.lastElement
    if element.count != 0 and
       element.address == value.first and
       body.tree().kindOf(operand) == .IndexExpr
    {
        // The address of the first element can also be the one of what holds the array.
        address = address == value.first ? body.builder.compute(.Copy, .I64, address) : address
        body.builder.origins.add({address, element.index, element.known, element.count, element.size})
    }

    let known = value.local != 0 ? body.locals[value.local - 1].known : Operand.nothing()
    if known.isKnown() and body.tree().kindOf(operand) == .Identifier
    {
        var offset = known.bits
        if known.kind != .Data or not body.isAggregate(known.type)
        {
            let record = deref body.typeOf(known.type)
            offset = program.addData(record.size, record.align)
            body.storeData(offset, known)
        }

        body.referred     = Operand.data(type, offset)
        body.referredFrom = address
    }

    var result = Operand.value(type, address)
    if not isWritable and partByName(body, operand, true) != Native.Invalid
    {
        result.flags |= .Unlocked
    }

    return result
}

func evaluateUnary(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program  = body.program
    let operator = body.operatorOf(node)
    let operand  = body.tree().child(node, Slot.UnaryExpr.Value)
    if operator == .KwdRef
    {
        return evaluateReference(body, node, operand, expected)
    }

    if operator == .ModifierMove or operator == .ModifierFwd or operator == .ModifierCopy
    {
        return evaluateTransfer(body, node, expected)
    }

    if operator == .KwdNot
    {
        let value = evaluateValue(body, operand)
        let told  = value.isError() ? value : applySpecialUnary(body, operator, value, node)
        if told.kind != .Nothing
        {
            return told
        }

        if value.isValue() and not isCondition(body, value)
        {
            return body.reject(.SemaErrUnaryOperandType, node, {"tok", "not"}, {"type", program.typeName(value.type)})
        }

        let truth = conditionOf(body, value, operand)
        body.locate(node)
        return truth.isError() ? truth : invert(body, truth)
    }

    // The lowest number of a signed type only exists with its sign.
    if operator == .SymMinus and body.tree().kindOf(operand) == .SuffixLiteral
    {
        return evaluateSuffix(body, operand, true)
    }

    let value = evaluateValue(body, operand, expected)
    if value.isError()
    {
        return value
    }

    let told = operator == .KwdDeref ? Operand.nothing() : applySpecialUnary(body, operator, value, node)
    if told.kind != .Nothing
    {
        return told
    }

    if isVector(program, value.type) and operator != .KwdDeref
    {
        return applyUnaryVector(body, operator, value, node)
    }

    let type = value.type
    let kind = program.types.storageKind(type)
    let word = program.tokenText(body.unit, body.tree().node(node).token)
    switch operator
    {
    case .KwdDeref:
        let record = body.typeOf(type)
        if record.kind != .Pointer and record.kind != .BlockPointer or record.element == Native.Void
        {
            return body.reject(.SemaErrDerefOperandType, node, {"type", program.typeName(type)})
        }

        if record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data
        {
            return body.reject(.SemaErrNullableDeref, operand, {"type", program.typeName(type)})
        }

        completeType(program, record.element)
        return pointedBy(body, value, node)

    case .SymPlus:
        return TypeTable.isNumeric(kind)
               ? value
               : body.reject(.SemaErrUnaryOperandType, node, {"tok", word}, {"type", program.typeName(type)})

    case .SymMinus:
        if program.types.kindOf(type) == .Enum or not TypeTable.isNumeric(kind) or kind == .Rune
        {
            return body.reject(.SemaErrUnaryOperandType, node, {"tok", word}, {"type", program.typeName(type)})
        }

        if TypeTable.isFloat(kind) or kind == .FloatLiteral
        {
            if value.kind == .Constant
            {
                return Operand.float(type, -value.toFloat())
            }

            body.locate(node)
            return Operand.value(type, body.builder.compute(.NegF, body.irType(type), body.scalar(value)))
        }

        return negate(body, value, node)

    case .SymTilde:
        // Only flags hold a value for every set of their bits.
        let isFlags = body.kindOf(type) == .Enum and program.types.enumOf(type).isFlags
        if body.kindOf(type) == .Enum and not isFlags
        {
            return body.reject(.SemaErrInvalidOpEnum, node, {"tok", word}, {"type", program.typeName(type)})
        }

        if not isFlags and not TypeTable.isInteger(kind) and kind != .IntegerLiteral and kind != .Rune
        {
            return body.reject(.SemaErrUnaryOperandType, node, {"tok", word}, {"type", program.typeName(type)})
        }

        if value.kind == .Constant
        {
            if kind == .IntegerLiteral
            {
                let wide = program.wideOf(value)
                return literalOf(WideInteger.fromWords(~wide.toBits(), ~wide.upperBits()))
            }

            return Operand.constant(type, canonicalBits(kind, ~value.bits))
        }

        body.locate(node)
        return Operand.value(type, body.builder.compute(.Not, body.irType(type), body.scalar(value)))

    default:
        return body.unsupported(node, "this operator")
    }
}

private func negate(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    let kind    = body.kindOf(value.type)
    if kind == .CharacterLiteral or TypeTable.isInteger(kind) and not TypeTable.isSigned(kind)
    {
        return body.reject(.SemaErrNegateUnsigned, node, {"type", program.typeName(value.type)})
    }

    if value.kind == .Constant
    {
        let wide = program.wideOf(value).negated()
        if kind == .IntegerLiteral
        {
            return literalOf(wide)
        }

        return wide.fits(kind)
               ? Operand.constant(value.type, wide.toBits())
               : body.reject(.SafetyErrIntegerOverflow, node)
    }

    body.locate(node)
    let builder = ref body.builder
    let type    = body.irType(value.type)
    let number  = body.scalar(value)
    if body.has(.Overflow)
    {
        let least = builder.constant(type, 1_u64 << (bitWidth(kind) - 1))
        builder.trapWhen(builder.compare(.Eq, type, number, least), .Overflow)
    }

    return Operand.value(value.type, builder.compute(.Neg, type, number))
}

// Makes an integer constant that still adapts to its context.
//
// What it has above 64 bits is where another value has its registers.
func literalOf(value: WideInteger)->Operand
{
    return {
        kind: .Constant,
        type: Native.IntegerLiteral,
        first: cast(u32, value.high & Swag.U32.Max),
        second: cast(u32, value.high >> 32),
        bits: value.toBits(),
        count: value.isNegative ? 1 : 0}
}

// ------------------------------------------------------------------------------------------------
// Arithmetic

// Returns the type two numeric types have in common, or `Invalid` when no type holds both.
func promote(program: *const Program, left, right: TypeId)->TypeId
{
    if left == right
    {
        return left
    }

    let types = ref program.types
    let a     = types.kindOf(left)
    let b     = types.kindOf(right)
    let width = Math.max(bitWidth(a), bitWidth(b))
    if TypeTable.isFloat(a) or TypeTable.isFloat(b)
    {
        return width <= 32 ? Native.F32 : Native.F64
    }

    let isSigned = TypeTable.isSigned(a)
    if isSigned == TypeTable.isSigned(b)
    {
        return bitWidth(a) >= bitWidth(b) ? left : right
    }

    // Only a wider signed type holds every value of an unsigned one.
    let signedWidth   = bitWidth(isSigned ? a : b)
    let unsignedWidth = bitWidth(isSigned ? b : a)
    if signedWidth > unsignedWidth
    {
        return isSigned ? left : right
    }

    switch unsignedWidth
    {
    case 8:  return Native.S16
    case 16: return Native.S32
    case 32: return Native.S64
    default: return Native.Invalid
    }
}

// Returns whether a value computed at run time from a literal has no type of its own yet.
//
// `1 << count` takes the type its context calls for, as `1` does. It is held in 64 bits until then.
func isLoose(value: Operand)->bool => value.kind == .Value and value.type == Native.IntegerLiteral

// Applies `operator` to two untyped values, one of which is only known at run time.
private func computeLoose(body: *Body, operator: TokenKind, modifiers: u16, left, right: Operand, node, rightNode: NodeId)->Operand
{
    var a = left
    var b = right
    a.type = Native.S64
    b.type = Native.S64
    var result = computeInteger(body, operator, modifiers, a, b, node, rightNode)
    result.type = result.isError() ? result.type : Native.IntegerLiteral
    return result
}

// Returns the type of an operation on two constants whose types have none in common.
private func promoteKnown(program: *Program, left, right: Operand)->TypeId
{
    if left.kind != .Constant or right.kind != .Constant
    {
        return Native.Invalid
    }

    let a = program.wideOf(left)
    let b = program.wideOf(right)
    return a.fits(.S64) and b.fits(.S64) ? Native.S64 : a.fits(.U64) and b.fits(.U64) ? Native.U64 : Native.Invalid
}

// Gives a constant operand the type its neighbour calls for.
func settleBeside(body: *Body, value, peer: Operand, node: NodeId)->Operand
{
    let kind     = body.kindOf(value.type)
    let peerKind = body.kindOf(peer.type)
    if isLoose(value)
    {
        let isKept = peerKind == .IntegerLiteral
        return isKept ? value : TypeTable.isInteger(peerKind) ? convert(body, value, peer.type, node) : settle(body, value, node)
    }

    if value.kind != .Constant or value.isError() or peer.isError()
    {
        return value
    }

    if TypeTable.isLiteral(kind)
    {
        if TypeTable.isLiteral(peerKind)
        {
            // Two adaptable constants stay so, in the widest family.
            if peerKind == .FloatLiteral and kind != .FloatLiteral
            {
                return Operand.float(Native.FloatLiteral, body.program.wideOf(value).toFloat())
            }

            var same = value
            same.type = kind == .IntegerLiteral and peerKind == .CharacterLiteral
                        ? Native.CharacterLiteral
                        : value.type
            return same
        }

        if kind == .FloatLiteral
        {
            if TypeTable.isFloat(peerKind)
            {
                return convert(body, value, peer.type, node)
            }

            // An integer beside it does not make the float wider than it needs to be: one of 32 bits
            // that is only known at run time makes it an `f32`.
            let isOpen = TypeTable.isInteger(peerKind) and peer.kind != .Constant
            return bitWidth(peerKind) > 32
                   ? convert(body, value, Native.F64, node)
                   : isOpen ? convert(body, value, Native.F32, node) : settle(body, value, node)
        }

        // Against another constant, a literal takes its own default width.
        let isLoose = peer.kind == .Constant and TypeTable.isInteger(peerKind) and kind == .IntegerLiteral
        if isLoose and accepts(body.program, value, TypeTable.isSigned(peerKind) ? Native.S32 : Native.U32, {})
        {
            return convert(body, value, TypeTable.isSigned(peerKind) ? Native.S32 : Native.U32, node)
        }

        return isLoose
               ? settle(body, value, node, not TypeTable.isSigned(peerKind))
               : convert(body, value, peer.type, node)
    }

    // A typed constant follows a variable of the other sign when its value allows.
    let isMixed = TypeTable.isInteger(kind) and
                  TypeTable.isInteger(peerKind) and
                  TypeTable.isSigned(kind) != TypeTable.isSigned(peerKind)
    if isMixed and
       peer.kind != .Constant and
       not (value.flags & .Suffixed) and
       accepts(body.program, value, peer.type, {})
    {
        return convert(body, value, peer.type, node)
    }

    return value
}

// Gives the value of an arithmetic or bitwise expression.
//
// The left operands of a chain such as `a + b + c` are read in a loop: generated code has sums of thousands of terms.
func evaluateBinary(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree  = body.tree()
    let kind  = body.kindOf(expected)
    let hint  = kind == .Enum ? expected : 0_u32
    let inner = TypeTable.isNumeric(kind) ? expected : hint     // What the context expects from an operator on the left
    var links: Array!{NodeId}     // The operators on the left of `node`, the innermost one last
    var first = tree.child(node, Slot.BinaryExpr.Left)
    while tree.kindOf(first) == .BinaryExpr
    {
        links.add(first)
        first = tree.child(first, Slot.BinaryExpr.Left)
    }

    let asked = TypeTable.isNumeric(kind) and reachesChoice(body, first) ? expected : hint
    var left  = evaluateValue(body, first, isArrayLiteral(body, first) ? vectorBeside(body, links.isEmpty() ? node : links.back(), expected) : asked)
    for i in reversed(links.count)
    {
        let link = links[i]
        left = settleValue(body, joinOperands(body, link, left, inner), link, inner)
    }

    return joinOperands(body, node, left, expected)
}

// Applies the operator of `node` to its left operand, which is read, and to its right one.
private func joinOperands(body: *Body, node: NodeId, operand: Operand, expected: TypeId)->Operand
{
    let tree      = body.tree()
    let leftNode  = tree.child(node, Slot.BinaryExpr.Left)
    let rightNode = tree.child(node, Slot.BinaryExpr.Right)
    let kind      = body.kindOf(expected)
    let hint      = kind == .Enum ? expected : 0_u32
    var left      = operand
    keepLeft(body, ref left, leftNode, rightNode)

    let isEnum = not left.isError() and body.kindOf(left.type) == .Enum

    // Two literals between which a condition chooses adapt to the other operand as one would.
    let isLoose = not left.isError() and
                  TypeTable.isNumeric(body.kindOf(left.type)) and
                  not TypeTable.isLiteral(body.kindOf(left.type)) and
                  isLooseChoice(body, rightNode)

    // A literal without a type beside a struct is one of the same type.
    let isBare = not left.isError() and
                 body.kindOf(left.type) == .Struct and
                 tree.kindOf(insideParens(tree, rightNode)) == .StructLiteral
    if isBare and tree.node(node).modifiers == 0 and hasSpecial(body, left, "opBinary")
    {
        // The parameter of the operator tells which struct the literal is.
        return applyToLiteral(body, left, operatorNumber(body.program, body.operatorOf(node)), node, rightNode)
    }

    // The elements of a literal beside a vector are its lanes.
    let isLanes = left.isValue() and isVector(body.program, left.type) and isArrayLiteral(body, rightNode)

    let isReached = TypeTable.isNumeric(kind) and reachesChoice(body, rightNode)
    let other     = isEnum or isLoose or isBare or isLanes ? left.type : isReached ? expected : hint
    let right     = evaluateValue(body, rightNode, other)
    return applyBinary(body, body.operatorOf(node), tree.node(node).modifiers, left, right, node, leftNode, rightNode)
}

private func isArrayLiteral(body: *const Body, node: NodeId)->bool => body.tree().kindOf(insideParens(body.tree(), node)) == .ArrayLiteral

// Returns the vector that an array literal on the left of the operator of `node` is: the type of the other operand, or the
// expected one. It is zero when neither is a vector.
private func vectorBeside(body: *Body, node: NodeId, expected: TypeId)->TypeId
{
    let other = evaluateItemQuietly(body, body.tree().child(node, Slot.BinaryExpr.Right))
    return other.isValue() and isVector(body.program, other.type) ? other.type : isVector(body.program, expected) ? expected : 0
}

// Returns whether the expected type of an expression decides that of literals between which a condition chooses.
private func reachesChoice(body: *const Body, node: NodeId)->bool
{
    let tree  = body.tree()
    let inner = insideParens(tree, node)
    return tree.kindOf(inner) == .BinaryExpr or isLooseChoice(body, inner)
}

// Returns whether the operand of a cast to a number has a type of its own, which the cast converts from.
// The arms of `?:` would otherwise be converted one by one, without the modifiers of the cast.
func keepsItsType(body: *const Body, node: NodeId, type: TypeId)->bool
{
    let tree  = body.tree()
    var inner = insideParens(tree, node)
    while tree.kindOf(inner) == .UnaryExpr
    {
        inner = insideParens(tree, tree.slot(inner, 0))
    }

    let kind = tree.kindOf(inner)
    return TypeTable.isNumeric(body.kindOf(type)) and
           (kind == .ConditionalExpr or kind == .IntrinsicCallExpr) and
           not isLooseChoice(body, inner)
}

// Returns whether an expression chooses between literals, which have no type of their own.
func isLooseChoice(body: *const Body, node: NodeId)->bool
{
    let tree = body.tree()

    func isLoose(body: *const Body, node: NodeId)->bool
    {
        let tree = body.tree()
        switch tree.kindOf(node)
        {
        case .ParenExpr, .UnaryExpr:
            return isLoose(body, tree.slot(node, 0))

        case .BinaryExpr:

            // What a literal is shifted by does not give it a type.
            let operator = body.operatorOf(node)
            let isShift  = operator == .SymLowerLower or operator == .SymGreaterGreater
            return isLoose(body, tree.slot(node, 0)) and (isShift or isLoose(body, tree.slot(node, 1)))

        case .ConditionalExpr:
            return isLoose(body, tree.slot(node, 1)) and isLoose(body, tree.slot(node, 2))

        case .IntegerLiteral, .FloatLiteral, .HexaLiteral, .BinaryLiteral:
            return true

        default:
            return false
        }
    }

    var inner = node
    while tree.kindOf(inner) == .ParenExpr
    {
        inner = tree.slot(inner, 0)
    }

    return tree.kindOf(inner) == .ConditionalExpr and isLoose(body, inner)
}

// Applies an arithmetic or bitwise operator, `=` excluded, to two values.
func applyBinary(body: *Body, operator: TokenKind, modifiers: u16, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    if left.isError() or right.isError()
    {
        return Operand.error()
    }

    if modifiers == 0
    {
        let told = applySpecialBinary(body, operator, left, right, node, leftNode, rightNode)
        if told.kind != .Nothing
        {
            return told
        }
    }

    // A strict alias keeps its type through an operation on what it stands for.
    let isStrict = body.typeOf(left.type).strict != 0
    if isStrict or body.typeOf(right.type).strict != 0
    {
        var a = left
        var b = right
        a.type = body.program.types.plainOf(left.type)
        b.type = body.program.types.plainOf(right.type)
        var result  = applyBinary(body, operator, modifiers, a, b, node, leftNode, rightNode)
        let isShift = operator == .SymLowerLower or operator == .SymGreaterGreater
        let type    = isStrict or isShift ? left.type : right.type
        if not result.isError() and result.type == program.types.plainOf(type)
        {
            result.type = type
        }

        return result
    }

    if isVector(program, left.type) or isVector(program, right.type)
    {
        if modifiers & (NodeModifier.Wrap | NodeModifier.Promote) != 0
        {
            let what = modifiers & NodeModifier.Wrap != 0 ? "#wrap" : "#prom"
            let type = isVector(program, left.type) ? left.type : right.type
            program.reportToken(body.unit, .SemaErrModifierOnlyInteger, body.tree().node(node).token + 1, {"tok", what}, {"type", program.typeName(type)})
            return Operand.error()
        }

        return applyVector(body, operator, left, right, node, leftNode, rightNode)
    }

    let leftKind  = body.kindOf(left.type)
    let rightKind = body.kindOf(right.type)
    let isBitwise = operator == .SymAmpersand or operator == .SymPipe or operator == .SymCircumflex
    let isShift   = operator == .SymLowerLower or operator == .SymGreaterGreater
    if (leftKind == .BlockPointer or leftKind == .Pointer) and (operator == .SymPlus or operator == .SymMinus)
    {
        return offsetPointer(body, operator, left, right, node, leftNode, rightNode)
    }

    if (rightKind == .BlockPointer or rightKind == .Pointer) and
       operator == .SymPlus and
       (TypeTable.isInteger(leftKind) or leftKind == .IntegerLiteral)
    {
        return offsetPointer(body, operator, right, left, node, rightNode, leftNode)
    }

    if leftKind == .Enum or rightKind == .Enum
    {
        if left.type != right.type or not isBitwise
        {
            // The flags of one enum mix with numbers as the number that they are.
            if (leftKind == .Enum) != (rightKind == .Enum)
            {
                let mixed = leftKind == .Enum ? left.type : right.type
                if not program.types.enumOf(mixed).isFlags and isBitwise
                {
                    return body.rejectToken(.SemaErrInvalidOpEnum, node, {"tok", operator.spelling()}, {"type", program.typeName(mixed)})
                }

                if program.types.enumOf(mixed).isFlags
                {
                    var a = left
                    var b = right
                    a.type = leftKind == .Enum ? body.typeOf(mixed).element : a.type
                    b.type = rightKind == .Enum ? body.typeOf(mixed).element : b.type
                    return applyBinary(body, operator, modifiers, a, b, node, leftNode, rightNode)
                }
            }

            return rejectOperands(body, left, right, node, leftNode, rightNode)
        }

        if not program.types.enumOf(left.type).isFlags
        {
            return body.rejectToken(.SemaErrInvalidOpEnum, node, {"tok", operator.spelling()}, {"type", program.typeName(left.type)})
        }

        var a = left
        var b = right
        a.type = body.typeOf(left.type).element
        b.type = a.type
        var result = computeInteger(body, operator, modifiers, a, b, node, rightNode)
        result.type = result.isError() ? result.type : left.type
        return result
    }

    if not TypeTable.isNumeric(leftKind) or not TypeTable.isNumeric(rightKind)
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    var accepted = NodeModifier.Wrap | NodeModifier.Promote
    if isShift
    {
        accepted = NodeModifier.Wrap
    }
    else if isBitwise
    {
        accepted = 0
    }
    else if operator == .SymSlash or operator == .SymPercent
    {
        accepted = NodeModifier.Promote
    }

    if modifiers & ~accepted != 0
    {
        return body.rejectToken(.SemaErrModifierUnsupported, node, {"what", wordOfModifier(modifiers & ~accepted)}, {"tok", operator.spelling()})
    }

    let isFloating = TypeTable.isFloat(leftKind) or
                     leftKind == .FloatLiteral or
                     TypeTable.isFloat(rightKind) or
                     rightKind == .FloatLiteral
    if modifiers != 0 and isFloating
    {
        // The modifier follows the operator.
        let what = modifiers & NodeModifier.Wrap != 0 and program.tokenKind(body.unit, body.tree().node(node).token + 1) != .ModifierPromote ? "#wrap" : "#prom"
        program.reportToken(body.unit, .SemaErrModifierOnlyInteger, body.tree().node(node).token + 1, {"tok", what}, {"type", program.typeName(left.type)})
        return Operand.error()
    }

    if isShift
    {
        return shift(body, operator == .SymLowerLower, modifiers, left, right, node, leftNode, rightNode)
    }

    // A character that a number only known at run time moves is one too, and no longer a literal that adapts.
    let isMoved = leftKind == .CharacterLiteral and right.kind != .Constant and TypeTable.isInteger(rightKind)
    var a       = isMoved ? settle(body, left, leftNode) : settleBeside(body, left, right, leftNode)
    var b       = settleBeside(body, right, a.isError() ? right : a, rightNode)
    if a.isError() or b.isError()
    {
        return Operand.error()
    }

    if TypeTable.isLiteral(body.kindOf(a.type)) and TypeTable.isLiteral(body.kindOf(b.type))
    {
        if isLoose(a) or isLoose(b)
        {
            return computeLoose(body, operator, modifiers, a, b, node, rightNode)
        }

        a = settleBeside(body, a, b, leftNode)
        return foldLiterals(body, operator, a, b, node, leftNode, rightNode)
    }

    var type = promote(program, a.type, b.type)
    if type == Native.Invalid
    {
        type = promoteKnown(program, a, b)
    }

    if type == Native.Invalid
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    if modifiers & NodeModifier.Promote != 0 and bitWidth(body.kindOf(type)) < 32
    {
        type = TypeTable.isSigned(body.kindOf(type)) ? Native.S32 : Native.U32
    }

    let isFloat = TypeTable.isFloat(body.kindOf(type))
    if isFloat and (isBitwise or operator == .SymPercent)
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    // Both conversions only widen: the common type holds every value of each side.
    a = convert(body, a, type, leftNode, {role: .Explicit})
    b = convert(body, b, type, rightNode, {role: .Explicit})
    if a.isError() or b.isError()
    {
        return Operand.error()
    }

    return isFloat
           ? computeFloat(body, operator, a, b, node)
           : computeInteger(body, operator, modifiers, a, b, node, rightNode)
}

// Tells after an error that a struct of the program could have the function of an operator.
func helpMissing(program: *Program, type: TypeId, name: string)
{
    let index = program.types.kindOf(type) == .Struct ? program.types.structOf(type).symbol : 0_u32
    if index != 0 and program.wasReported and not program.units[program.symbols[index].unit].isLazy
    {
        let symbol = deref ref program.symbols[index]
        program.reportToken(symbol.unit, .SemaHelpMissingSpecOp, symbol.token, {"spec-op", name}, {"decl-sym", program.names.get(symbol.name)})
    }
}

// Reports an operator that does not accept its operands, at the operator itself.
func rejectOperands(body: *Body, left, right: Operand, node, leftNode, rightNode: NodeId, id: DiagnosticId = .SemaErrBinaryOperandType)->Operand
    where ends any Program.kept
{
    let program   = body.program
    let token     = body.tree().node(node).token
    let pointed   = body.typeOf(right.type)
    let isAddress = pointed.kind == .Pointer and pointed.element == left.type
    let isLeftBad = not isAddress and not TypeTable.isNumeric(body.kindOf(left.type))
    let first     = operandType(body, left, leftNode)
    let second    = operandType(body, right, rightNode)
    program.reportToken(body.unit, id, token, {"tok", program.tokenText(body.unit, token)}, {"left", first}, {"right", second})
    if id == .SemaErrCompareOperandType and left.kind != .Type and body.kindOf(left.type) == .Struct
    {
        let isEqual = body.operatorOf(node) == .SymEqualEqual or body.operatorOf(node) == .SymBangEqual
        helpMissing(program, left.type, isEqual ? "opEquals" : "opCompare")
        return Operand.error()
    }

    body.report(.SemaNoteOperandHasType, isLeftBad ? leftNode : rightNode, {"type", isLeftBad ? first : second})
    if isAddress
    {
        program.explain(.SemaHelpDereferencePointerOperand, {"type", program.typeName(left.type)})
    }

    return Operand.error()
}

// Returns the type of an operand for a message: what the source writes, when it is a type or a literal without one.
private func operandType(body: *Body, value: Operand, node: NodeId)->String
{
    let name = body.program.typeName(value.type)
    if value.kind == .Type
    {
        return Format.toString("typeinfo(%)", name)
    }

    if value.kind == .Function
    {
        return signatureOf(body.program, body.program.owners[value.first])
    }

    let literal = plainLiteral(body.tree(), node)
    return literal.count != 0 ? String.from(literal) : name
}

// Returns the kind of a number that is written without a type, or nothing for anything else.
func plainLiteral(tree: *const SyntaxTree, node: NodeId)->string
{
    let given = node == 0 ? 0_u32 : insideParens(tree, node)
    switch given == 0 ? AstKind.Invalid : tree.kindOf(given)
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral: return "integer"
    case .FloatLiteral:     return "float"
    case .CharacterLiteral: return "character"
    default: return ""
    }
}

private func foldLiterals(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    if body.kindOf(left.type) == .FloatLiteral
    {
        switch operator
        {
        case .SymPlus, .SymMinus, .SymAsterisk, .SymSlash: return Operand.float(left.type, foldFloat(.F64, operator, left.toFloat(), right.toFloat()))
        default: return rejectOperands(body, left, right, node, leftNode, rightNode)
        }
    }

    var result: WideInteger
    switch foldInteger(.IntegerLiteral, operator, program.wideOf(left), program.wideOf(right), ref result)
    {
    case .DivideByZero: return rejectDivision(body, node, rightNode)
    case .Overflow:     return body.reject(.SafetyErrIntegerOverflow, node)
    default:            break
    }

    if body.kindOf(left.type) == .CharacterLiteral
    {
        return result.fits(.U32)
               ? Operand.constant(Native.CharacterLiteral, result.magnitude)
               : body.reject(.SafetyErrIntegerOverflow, node)
    }

    return literalOf(result)
}

func rejectDivision(body: *Body, node, rightNode: NodeId)->Operand
{
    body.program.reportToken(body.unit, .SafetyErrDivisionZero, body.tree().node(node).token)
    body.report(.SemaNoteZeroDivisorHere, rightNode)
    return Operand.error()
}

private func computeFloat(body: *Body, operator: TokenKind, left, right: Operand, node: NodeId)->Operand
{
    let kind = body.kindOf(left.type)
    if left.kind == .Constant and right.kind == .Constant
    {
        let value = foldFloat(kind, operator, left.toFloat(), right.toFloat())
        return Operand.float(left.type, kind == .F32 ? cast(f64, cast(f32, value)) : value)
    }

    var op: IrOp
    switch operator
    {
    case .SymPlus:     op = .AddF
    case .SymMinus:    op = .SubF
    case .SymAsterisk: op = .MulF
    default:           op = .DivF
    }

    body.locate(node)
    let first  = body.scalar(left)
    let second = body.scalar(right)
    return Operand.value(left.type, body.builder.compute(op, body.irType(left.type), first, second))
}

private func computeInteger(body: *Body, operator: TokenKind, modifiers: u16, left, right: Operand, node, rightNode: NodeId)->Operand
{
    let program    = body.program
    let storage    = body.kindOf(left.type)
    let kind       = storage == .Rune ? TypeKind.U32 : storage
    let wraps      = modifiers & NodeModifier.Wrap != 0
    let isDivision = operator == .SymSlash or operator == .SymPercent
    if isDivision and right.kind == .Constant and right.bits == 0
    {
        return rejectDivision(body, node, rightNode)
    }

    if left.kind == .Constant and right.kind == .Constant
    {
        var result: WideInteger
        let outcome = foldInteger(kind, operator, program.wideOf(left), program.wideOf(right), ref result)
        if outcome == .Overflow and not wraps
        {
            return body.reject(.SafetyErrIntegerOverflow, node)
        }

        return Operand.constant(left.type, canonicalBits(kind, result.toBits()))
    }

    body.locate(node)
    let builder  = ref body.builder
    let type     = irTypeOf(kind)
    let isSigned = TypeTable.isSigned(kind)
    let a        = body.scalar(left)
    let b        = body.scalar(right)
    let checks   = body.has(.Overflow) and not wraps
    switch operator
    {
    case .SymAmpersand:
        return Operand.value(left.type, builder.compute(.And, type, a, b))

    case .SymPipe:
        return Operand.value(left.type, builder.compute(.Or, type, a, b))

    case .SymCircumflex:
        return Operand.value(left.type, builder.compute(.Xor, type, a, b))

    case .SymSlash, .SymPercent:
        if body.has(.Math) and right.kind != .Constant
        {
            builder.trapWhen(builder.compare(.Eq, type, b, builder.constant(type, 0)), .DivideByZero)
        }

        if isSigned and not wraps
        {
            builder.markValue(.Quotient, type, a, b)
        }

        // The minimum value divided by -1 is one past the maximum.
        let isMinusOne = right.kind == .Constant and
                         program.wideOf(right).isNegative and
                         program.wideOf(right).magnitude == 1
        if isSigned and checks and (right.kind != .Constant or isMinusOne)
        {
            let least = builder.compare(.Eq, type, a, builder.constant(type, 1_u64 << (bitWidth(kind) - 1)))
            let minus = builder.compare(.Eq, type, b, builder.constant(type, Swag.U64.Max))
            builder.trapWhen(builder.compute(.And, .I8, least, minus), .Overflow)
        }

        let isQuotient = operator == .SymSlash
        let op         = isSigned ? (isQuotient ? IrOp.DivS : IrOp.RemS) : isQuotient ? IrOp.DivU : IrOp.RemU
        return Operand.value(left.type, builder.compute(op, type, a, b))

    case .SymAsterisk:
        if checks and not isSigned and (left.kind == .Constant or right.kind == .Constant)
        {
            // Nothing is lost up to the largest number that the constant can multiply.
            let factor = left.kind == .Constant ? left : right
            let number = left.kind == .Constant ? b : a
            let count  = program.wideOf(factor).magnitude
            if count > 1
            {
                let most = Swag.U64.Max >> (64 - bitWidth(kind))
                builder.trapWhen(builder.compare(.LtU, type, builder.constant(type, most / count), number), .Overflow)
            }

            return Operand.value(left.type, multiply(body, kind, a, b, false))
        }

        return Operand.value(left.type, multiply(body, kind, a, b, checks))

    default:
        break
    }

    let isAdd  = operator == .SymPlus
    let result = builder.compute(isAdd ? .Add : .Sub, type, a, b)
    if not checks
    {
        return Operand.value(left.type, result)
    }

    var failed: IrValue
    if not isSigned
    {
        failed = isAdd ? builder.compare(.LtU, type, result, a) : builder.compare(.LtU, type, a, b)
    }
    else if right.kind == .Constant or isAdd and left.kind == .Constant
    {
        // The result moves the way the sign of the constant tells.
        let isFirst = right.kind != .Constant
        let other   = isFirst ? b : a
        let grows   = program.isNegative(isFirst ? left : right) != isAdd
        failed = grows ? builder.compare(.LtS, type, result, other) : builder.compare(.LtS, type, other, result)
    }
    else
    {
        // The sign of the result differs from both operands, or from the first one of a difference.
        let first  = builder.compute(.Xor, type, a, isAdd ? result : b)
        let second = builder.compute(.Xor, type, isAdd ? b : a, result)
        let both   = builder.compute(.And, type, first, second)
        failed = builder.compare(.LtS, type, both, builder.constant(type, 0))
    }

    builder.trapWhen(failed, .Overflow)
    return Operand.value(left.type, result)
}

private func multiply(body: *Body, kind: TypeKind, a, b: IrValue, checks: bool)->IrValue
{
    let builder  = ref body.builder
    let type     = irTypeOf(kind)
    let isSigned = TypeTable.isSigned(kind)
    if not checks
    {
        return builder.compute(.Mul, type, a, b)
    }

    if bitWidth(kind) < 64
    {
        let left    = resize(body, a, kind, .I64)
        let right   = resize(body, b, kind, .I64)
        let product = builder.compute(.Mul, .I64, left, right)
        let result  = builder.compute(.Truncate, type, product)
        let back    = resize(body, result, kind, .I64)
        builder.trapWhen(builder.compare(.Ne, .I64, back, product), .Overflow)
        return result
    }

    // The high half of the product only repeats the sign of the low one, or is zero.
    let high   = builder.compute(.MulHigh, type, a, b)
    let result = builder.compute(.Mul, type, a, b)
    if not isSigned
    {
        builder.trapWhen(builder.compare(.Ne, type, high, builder.constant(type, 0)), .Overflow)
        return result
    }

    // An operand below zero was read as a number that is 2^64 too large.
    let sign   = builder.constant(type, 63)
    let first  = builder.compute(.And, type, builder.compute(.ShrS, type, a, sign), b)
    let second = builder.compute(.And, type, builder.compute(.ShrS, type, b, sign), a)
    let whole  = builder.compute(.Sub, type, builder.compute(.Sub, type, high, first), second)
    builder.trapWhen(builder.compare(.Ne, type, whole, builder.compute(.ShrS, type, result, sign)), .Overflow)
    return result
}

private func shift(body: *Body, isLeft: bool, modifiers: u16, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program     = body.program
    let leftKind    = body.kindOf(left.type)
    let rightKind   = body.kindOf(right.type)
    let isCount     = TypeTable.isInteger(rightKind) or rightKind == .IntegerLiteral
    let isShiftable = TypeTable.isInteger(leftKind) or
                      leftKind == .IntegerLiteral or
                      leftKind == .Rune or
                      leftKind == .CharacterLiteral
    if not isCount or not isShiftable
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    let wraps = modifiers & NodeModifier.Wrap != 0
    var value = left
    if isLoose(right)
    {
        return shift(body, isLeft, modifiers, left, settle(body, right, rightNode), node, leftNode, rightNode)
    }

    if right.kind != .Constant and leftKind != .IntegerLiteral
    {
        value = settle(body, left, leftNode)
    }

    let kind  = body.kindOf(value.type)
    let width = bitWidth(kind)
    if right.kind == .Constant
    {
        let amount = program.wideOf(right)
        if amount.isNegative
        {
            body.program.reportToken(body.unit, .SafetyErrNegativeShift, body.tree().node(node).token)
            body.report(.SemaNoteNegativeShiftAmountHere, rightNode)
            return Operand.error()
        }

        // A literal has no width to exceed: the number itself is shifted, whatever type it gets.
        if kind == .IntegerLiteral and value.kind == .Constant
        {
            var wide  = program.wideOf(value)
            let count = amount.high != 0 ? Swag.U64.Max : amount.magnitude
            if not isLeft
            {
                wide.shiftRight(count)
                return literalOf(wide)
            }

            return wide.shiftLeft(count) ? literalOf(wide) : body.reject(.SafetyErrIntegerOverflow, node)
        }

        if (amount.high != 0 or amount.magnitude >= width) and not wraps
        {
            body.program.reportToken(body.unit, .SafetyErrLargeShift, body.tree().node(node).token)
            body.report(.SemaNoteLargeShiftAmountHere, rightNode)
            return Operand.error()
        }

        if value.kind == .Constant
        {
            var bits = 0_u64
            discard foldShift(kind, isLeft, value.bits, amount.magnitude, false, wraps, ref bits)
            return Operand.constant(value.type, bits)
        }
    }

    body.locate(node)
    let builder = ref body.builder
    let type    = body.irType(value.type)
    let number  = body.scalar(value)
    var amount: IrValue
    if right.kind == .Constant
    {
        amount = builder.constant(type, right.bits % width)
    }
    else
    {
        // The count is compared in the wider of both types, where a negative one is large.
        let count = body.scalar(right)
        let wide  = resize(body, count, rightKind, .I64)
        let limit = builder.constant(.I64, width)
        if body.has(.Overflow) and not wraps
        {
            builder.trapWhen(builder.compare(.LeU, .I64, limit, wide), .BadShift)
        }
        else if body.has(.Overflow) and TypeTable.isSigned(rightKind)
        {
            builder.trapWhen(builder.compare(.LtS, .I64, wide, builder.constant(.I64, 0)), .BadShift)
        }

        let kept = builder.compute(.And, .I64, wide, builder.constant(.I64, width - 1))
        amount = type == .I64 ? kept : builder.compute(.Truncate, type, kept)
    }

    // The sign of a literal decides, and a value computed from one is held as a signed number.
    let isSigned = TypeTable.isSigned(kind) or isLoose(value) or value.kind == .Constant and program.isNegative(value)
    let op       = isLeft ? IrOp.Shl : isSigned ? IrOp.ShrS : IrOp.ShrU
    return Operand.value(value.type, builder.compute(op, type, number, amount))
}

private func offsetPointer(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(left.type)
    if record.kind == .Pointer
    {
        program.reportToken(body.unit, .SemaErrPointerArithmeticValuePtr, body.tree().node(node).token, {"type", program.typeName(left.type)})
        body.report(.SemaNotePointerOperandHasType, leftNode, {"type", program.typeName(left.type)})
        return Operand.error()
    }

    if program.types.plainOf(record.element) == Native.Void
    {
        discard body.rejectToken(.SemaErrPointerArithmeticVoidPtr, node, {"type", program.typeName(left.type)})
        body.report(.SemaNotePointerOperandHasType, leftNode, {"type", program.typeName(left.type)})
        return Operand.error()
    }

    let builder = ref body.builder
    let size    = Math.max(strideOf(body, record.element, node), 1)
    let kind    = body.kindOf(right.type)
    if TypeTable.isAddress(kind) and
       operator == .SymMinus and
       body.typeOf(right.type).element == record.element
    {
        body.locate(node)
        let distance = builder.compute(.Sub, .I64, body.scalar(left), body.scalar(right))
        return Operand.value(Native.S64, size == 1 ? distance : builder.compute(.DivS, .I64, distance, builder.constant(.I64, size)))
    }

    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    body.locate(node)
    let base = body.scalar(left)
    var step: IrValue
    if right.kind == .Constant
    {
        step = builder.constant(.I64, right.bits * #wrap size)
    }
    else
    {
        let count = resize(body, body.scalar(right), kind, .I64)
        step = size == 1 ? count : builder.compute(.Mul, .I64, count, builder.constant(.I64, size))
    }

    return Operand.value(provenType(body, left), builder.compute(operator == .SymPlus ? .Add : .Sub, .I64, base, step))
}

// ------------------------------------------------------------------------------------------------
// Comparisons

// Tells a memory comparison whether finding the first differing byte would give a result no one reads.
private func testsZero(body: *Body, call, other: NodeId)->NodeId
{
    let tree = body.tree()
    let kind = tree.kindOf(call)
    if kind != .IntrinsicCallExpr and kind != .IntrinsicCall
    {
        return 0
    }

    let literal = insideParens(tree, other)
    let form    = tree.kindOf(literal)
    var number: WideInteger
    return (form == .IntegerLiteral or form == .HexaLiteral or form == .BinaryLiteral) and
           parseInteger(body.program.tokenText(body.unit, tree.node(literal).token), ref number) and number.isZero() ? call : 0
}

func evaluateRelational(body: *Body, node: NodeId)->Operand
{
    let tree      = body.tree()
    let leftNode  = tree.child(node, Slot.RelationalExpr.Left)
    let rightNode = tree.child(node, Slot.RelationalExpr.Right)

    // A side without a type of its own takes it from the other one, which `null` does not have.
    let isBare = tree.kindOf(leftNode) == .AutoMemberAccessExpr
    if isBare and
       tree.kindOf(rightNode) != .AutoMemberAccessExpr and
       tree.kindOf(rightNode) != .NullLiteral
    {
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let facts = saveFacts(body)
        let peer  = evaluate(body, rightNode)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
        let left = evaluate(body, leftNode, peer.isError() ? 0 : peer.type)
        return compareValues(body, body.operatorOf(node), left, evaluate(body, rightNode, left.type), node, leftNode, rightNode)
    }

    let isEquality = body.operatorOf(node) == .SymEqualEqual or body.operatorOf(node) == .SymBangEqual
    if isEquality
    {
        body.nullTested = insideParens(tree, leftNode)
        body.zeroTested = testsZero(body, body.nullTested, rightNode)
    }

    // Whether a `late` value was given can be asked without reading it.
    body.compared = tree.kindOf(leftNode) == .UnaryExpr ? tree.slot(leftNode, 0) : 0_u32
    var left = tree.kindOf(rightNode) == .NullLiteral ? evaluateSlot(body, leftNode, false) : evaluate(body, leftNode)
    body.zeroTested = 0
    if left.isError() and tree.kindOf(rightNode) == .AutoMemberAccessExpr
    {
        return left
    }

    keepLeft(body, ref left, leftNode, rightNode)

    // Comparing writes nothing, so a literal can be seen as a slice that is only read.
    let peer = not left.isValue() ? 0_u32 : body.kindOf(left.type) == .Slice ? body.program.types.withFlags(left.type, .Const) : left.type
    if isEquality
    {
        body.nullTested = insideParens(tree, rightNode)
        body.zeroTested = testsZero(body, body.nullTested, leftNode)
    }

    body.compared = tree.kindOf(rightNode) == .UnaryExpr ? tree.slot(rightNode, 0) : 0_u32
    var expected = left.isValue() ? left.type : 0
    if tree.kindOf(rightNode) == .ArrayLiteral and body.kindOf(expected) == .Slice
    {
        // Its elements are only read.
        expected = body.program.types.withFlags(expected, .Const)
    }

    let right = tree.kindOf(leftNode) == .NullLiteral
                ? evaluateSlot(body, rightNode, false)
                : evaluate(body, rightNode, peer)
    body.zeroTested = 0
    if tree.kindOf(leftNode) == .ArrayLiteral and right.isValue() and body.kindOf(right.type) == .Slice
    {
        let view = body.program.types.withFlags(right.type, .Const)
        return compareValues(body, body.operatorOf(node), convert(body, left, view, leftNode), right, node, leftNode, rightNode)
    }

    return compareValues(body, body.operatorOf(node), left, right, node, leftNode, rightNode)
}

// Compares two values with a relational operator.
// Returns whether an enum stores values that can be compared with those of a kind.
private func holdsLike(body: *Body, type: TypeId, kind: TypeKind)->bool
{
    if body.kindOf(type) != .Enum
    {
        return false
    }

    let stored = body.kindOf(body.typeOf(type).element)
    return TypeTable.isInteger(stored)
           ? TypeTable.isInteger(kind) or kind == .IntegerLiteral
           : TypeTable.isFloat(stored)
           ? TypeTable.isFloat(kind) or TypeTable.isLiteral(kind)
           : stored == kind and (kind == .Bool or kind == .String or kind == .Rune) or stored == .Rune and kind == .CharacterLiteral
}

func compareValues(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    if left.isError() or right.isError()
    {
        return Operand.error()
    }

    let program    = body.program
    let isEquality = operator == .SymEqualEqual or operator == .SymBangEqual
    let isSame     = operator == .SymEqualEqual
    if isEquality and (left.kind == .Generic or right.kind == .Generic)
    {
        let a = genericType(body, left)
        let b = genericType(body, right)
        if a.kind != .Generic and b.kind != .Generic
        {
            return compareValues(body, operator, a, b, node, leftNode, rightNode)
        }
    }

    if left.kind == .Type and right.kind == .Type and isEquality
    {
        // The description of a type does not depend on whether its values can be null.
        let first  = program.types.unnamed(program.types.withoutFlags(left.type, .Maybe))
        let second = program.types.unnamed(program.types.withoutFlags(right.type, .Maybe))
        return Operand.boolean((first == second) == isSame)
    }

    let isInfo = isInfoPointer(program, left.type) or isInfoPointer(program, right.type)
    if isEquality and
       isInfo and
       (left.kind == .Type or left.isValue()) and
       (right.kind == .Type or right.isValue())
    {
        let a = valueOfType(body, left)
        let b = valueOfType(body, right)
        if isInfoPointer(program, a.type) and isInfoPointer(program, b.type)
        {
            body.locate(node)
            let result = compareInfos(body, a, b)
            return isSame ? result : invert(body, result)
        }
    }

    if left.kind == .Type and right.isValue() or left.isValue() and right.kind == .Type
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
    }

    if left.isValue() and
       right.isValue() and
       (body.typeOf(left.type).strict != 0 or body.typeOf(right.type).strict != 0)
    {
        var a = left
        var b = right
        a.type = program.types.plainOf(left.type)
        b.type = program.types.plainOf(right.type)
        return compareValues(body, operator, a, b, node, leftNode, rightNode)
    }

    if not left.isValue()
    {
        return rejectNonValue(body, left, leftNode)
    }

    if not right.isValue()
    {
        return rejectNonValue(body, right, rightNode)
    }

    let told = compareSpecial(body, operator, left, right, node, leftNode, rightNode)
    if told.kind != .Nothing
    {
        return told
    }

    if isVector(program, left.type) or isVector(program, right.type)
    {
        return compareVectors(body, operator, left, right, node, leftNode, rightNode)
    }

    let leftKind  = body.kindOf(left.type)
    let rightKind = body.kindOf(right.type)
    if leftKind == .Null or rightKind == .Null
    {
        let value  = leftKind == .Null ? right : left
        let isKept = program.types.allowsNull(value.type) or TypeTable.acceptsMaybe(body.kindOf(value.type))
        if not isEquality or not isKept
        {
            return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
        }

        if body.kindOf(value.type) == .Null
        {
            return Operand.boolean(isSame)
        }

        body.locate(node)
        let present = testNonZero(body, value)
        return isSame ? invert(body, present) : present
    }

    if TypeTable.isNumeric(leftKind) and TypeTable.isNumeric(rightKind)
    {
        return compareNumbers(body, operator, left, right, node, leftNode, rightNode)
    }

    // The value of an enum can be compared with one of the type that stores it, whatever name it has.
    if isEquality and (holdsLike(body, left.type, rightKind) or holdsLike(body, right.type, leftKind))
    {
        var a = left
        var b = right
        a.type = leftKind == .Enum ? body.typeOf(left.type).element : left.type
        b.type = rightKind == .Enum ? body.typeOf(right.type).element : right.type
        return compareValues(body, operator, a, b, node, leftNode, rightNode)
    }

    if leftKind == .Enum and left.type == right.type
    {
        var a = left
        var b = right
        a.type = body.typeOf(left.type).element
        b.type = a.type
        return TypeTable.isNumeric(body.kindOf(a.type))
               ? compareNumbers(body, operator, a, b, node, leftNode, rightNode)
               : compareValues(body, operator, a, b, node, leftNode, rightNode)
    }

    if not isEquality and not (TypeTable.isAddress(leftKind) and TypeTable.isAddress(rightKind))
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
    }

    if TypeTable.isAddress(leftKind) and TypeTable.isAddress(rightKind)
    {
        // Any two pointers can be compared, but the signatures of functions must agree.
        let isLink  = isPointerKind(leftKind) and isPointerKind(rightKind)
        let isAlike = isLink or left.type == right.type
        if not isAlike and
           not accepts(program, left, right.type, {}) and
           not accepts(program, right, left.type, {})
        {
            return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
        }

        let isKnown      = left.kind == right.kind and (left.kind == .Constant or left.kind == .Data or left.kind == .Function)
        let areAddresses = left.kind == .Constant and right.kind == .Constant
        if not isEquality and areAddresses
        {
            let order = left.bits < right.bits ? -1 : left.bits > right.bits ? 1 : 0
            return foldOrder(operator, order)
        }

        if isEquality and isKnown
        {
            let isEqual = left.kind == .Function ? left.first == right.first : left.bits == right.bits
            return Operand.boolean(isEqual == isSame)
        }

        body.locate(node)
        let first  = body.scalar(left)
        let second = body.scalar(right)
        if operator == .SymLessEqualGreater
        {
            return orderValues(body, .LtU, .I64, first, second)
        }

        let swaps   = operator == .SymGreater or operator == .SymGreaterEqual
        let compare = isEquality ? isSame ? IrOp.Eq : IrOp.Ne : operator == .SymLess or
                                                                operator == .SymGreater ? IrOp.LtU : IrOp.LeU
        return Operand.value(Native.Bool, body.builder.compare(compare, .I64, swaps ? second : first, swaps ? first : second))
    }

    if leftKind == .Closure and
       rightKind == .Closure and
       hasSameSignature(ref program.types, left.type, right.type)
    {
        body.locate(node)
        let equal = Operand.value(Native.Bool, equalClosures(body, left, right))
        return isSame ? equal : invert(body, equal)
    }

    if leftKind == .Any and rightKind == .Any
    {
        // They are the same when they refer to the same value.
        body.locate(node)
        let first  = body.pair(left)
        let second = body.pair(right)
        let place  = body.builder.compare(.Eq, .I64, first.first, second.first)
        let kind   = body.builder.compare(.Eq, .I64, first.second, second.second)
        let result = Operand.value(Native.Bool, body.builder.compute(.And, .I8, place, kind))
        return isSame ? result : invert(body, result)
    }

    if leftKind == .Slice and rightKind == .Array or leftKind == .Array and rightKind == .Slice
    {
        // An array is compared with a slice as a view of it.
        let isFirst = leftKind == .Array
        let view    = program.types.withFlags(isFirst ? right.type : left.type, .Const)
        let array   = isFirst ? left : right
        if body.typeOf(array.type).element == body.typeOf(view).element and accepts(program, array, view, {})
        {
            let seen = convert(body, array, view, isFirst ? leftNode : rightNode)
            return compareValues(body, operator, isFirst ? seen : left, isFirst ? right : seen, node, leftNode, rightNode)
        }
    }

    let isAlike = left.type == right.type or canCompareContent(body, left.type, right.type)
    var met: Array!{TypeId}
    if not isAlike or not isComparable(body, left.type, ref met)
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
    }

    if left.kind == .Data and right.kind == .Data
    {
        let known = compareData(body, left, right)
        if not known.isError()
        {
            return isSame ? known : invert(body, known)
        }
    }

    if leftKind == .Bool and left.kind == .Constant and right.kind == .Constant
    {
        return Operand.boolean((left.bits == right.bits) == isSame)
    }

    body.locate(node)
    let equal = Operand.value(Native.Bool, equalValues(body, left, right))
    return isSame ? equal : invert(body, equal)
}

// Two closures are equal when they run the same function on the same captured bytes.
private func equalClosures(body: *Body, left, right: Operand)->IrValue
{
    let size = body.builder.constant(.I64, body.sizeOf(left.type))
    return body.builder.compute(.MemEqual, .I8, body.addressOf(left), body.addressOf(right), size)
}

// Returns whether two types only differ by qualifiers that do not change their content.
private func canCompareContent(body: *Body, left, right: TypeId)->bool
{
    let a        = body.typeOf(left)
    let b        = body.typeOf(right)
    let isFirst  = a.kind == .Record or a.kind == .Struct
    let isSecond = b.kind == .Record or b.kind == .Struct
    if isFirst and isSecond
    {
        return hasSameFields(body, left, right)
    }

    // A string has the content of a slice of bytes.
    if a.kind == .String and b.kind == .Slice or a.kind == .Slice and b.kind == .String
    {
        return (a.kind == .String ? b : a).element == Native.U8
    }

    return a.kind == b.kind and
           a.element == b.element and
           a.count == b.count and
           (a.kind != .Array or a.index == b.index) and
           (TypeTable.isPair(a.kind) or a.kind == .Array)
}

// Returns whether two structs or records have the same fields, whatever their order.
//
// Two declared structs must also agree on the order, which gives a meaning to positions.
private func hasSameFields(body: *Body, left, right: TypeId)->bool
{
    let types = ref body.program.types
    if left == right
    {
        return true
    }

    let a = types.kindOf(left)
    let b = types.kindOf(right)
    if (a != .Struct and a != .Record) or (b != .Struct and b != .Record)
    {
        return false
    }

    completeType(body.program, left)
    completeType(body.program, right)
    let first  = deref types.structOf(left)
    let second = deref types.structOf(right)
    if first.fieldCount != second.fieldCount or cast(bool, (types.get(left).flags | types.get(right).flags) & .Tuple)
    {
        return false
    }

    for i in first.fieldCount
    {
        let field     = types.fields[first.firstField + i]
        let other     = findField(types, second, field.name)
        let isOrdered = a == .Record or b == .Record or other == second.firstField + i
        if other == NoValue or
           not isOrdered or
           not hasSameFields(body, field.type, types.fields[other].type)
        {
            return false
        }
    }

    return true
}

// Returns the field of a struct that has this name, or `NoValue`.
func findField(types: *const TypeTable, layout: StructLayout, name: NameId)->u32
{
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        if types.fields[i].name == name
        {
            return i
        }
    }

    return NoValue
}

private func compareNumbers(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    var a       = settleBeside(body, left, right, leftNode)
    var b       = settleBeside(body, right, a.isError() ? right : a, rightNode)
    if a.isError() or b.isError()
    {
        return Operand.error()
    }

    let isBare = TypeTable.isLiteral(body.kindOf(a.type)) and TypeTable.isLiteral(body.kindOf(b.type))
    if isLoose(a) and isBare or isLoose(b) and isBare
    {
        a.type = Native.S64
        b.type = Native.S64
    }
    else if isBare
    {
        a = settleBeside(body, a, b, leftNode)
    }
    else
    {
        var type      = body.kindOf(a.type) == .Bool ? Native.Bool : promote(program, a.type, b.type)
        let isWritten = body.tree().kindOf(leftNode) == .SuffixLiteral and body.tree().kindOf(rightNode) == .SuffixLiteral
        if type == Native.Invalid and not isWritten
        {
            // Two values that say their types are compared as such, even when both are known.
            type = promoteKnown(program, a, b)
        }

        if type == Native.Invalid
        {
            return rejectOperands(body, left, right, node, leftNode, rightNode)
        }

        // A 32-bit integer is compared exactly, which a 32-bit float cannot hold.
        let isShort = type == Native.F32 and
                      (bitWidth(body.kindOf(a.type)) == 32 and not TypeTable.isFloat(body.kindOf(a.type)) or bitWidth(body.kindOf(b.type)) == 32 and not TypeTable.isFloat(body.kindOf(b.type)))
        let common = isShort ? Native.F64 : type
        a = convert(body, a, common, leftNode, {role: .Explicit})
        b = convert(body, b, common, rightNode, {role: .Explicit})
    }

    let kind    = body.kindOf(a.type)
    let isFloat = TypeTable.isFloat(kind) or kind == .FloatLiteral
    if a.kind == .Constant and b.kind == .Constant
    {
        var order = 0
        if isFloat
        {
            let x = a.toFloat()
            let y = b.toFloat()
            order = x < y ? -1 : x > y ? 1 : x == y ? 0 : 2
        }
        else
        {
            order = program.wideOf(a).orderOf(program.wideOf(b))
        }

        return foldOrder(operator, order)
    }

    body.locate(node)
    let builder  = ref body.builder
    let type     = body.irType(a.type)
    let first    = body.scalar(a)
    let second   = body.scalar(b)
    let isSigned = TypeTable.isSigned(kind)
    let below    = isFloat ? IrOp.LtF : isSigned ? IrOp.LtS : IrOp.LtU
    let atMost   = isFloat ? IrOp.LeF : isSigned ? IrOp.LeS : IrOp.LeU
    switch operator
    {
    case .SymEqualEqual:   return Operand.value(Native.Bool, builder.compare(isFloat ? .EqF : .Eq, type, first, second))
    case .SymBangEqual:    return Operand.value(Native.Bool, builder.compare(isFloat ? .NeF : .Ne, type, first, second))
    case .SymLess:         return Operand.value(Native.Bool, builder.compare(below, type, first, second))
    case .SymLessEqual:    return Operand.value(Native.Bool, builder.compare(atMost, type, first, second))
    case .SymGreater:      return Operand.value(Native.Bool, builder.compare(below, type, second, first))
    case .SymGreaterEqual: return Operand.value(Native.Bool, builder.compare(atMost, type, second, first))
    default:               return orderValues(body, below, type, first, second)
    }
}

// Writes the order of two numbers or addresses: -1, 0 or 1.
private func orderValues(body: *Body, below: IrOp, type: IrType, first, second: IrValue)->Operand
{
    let builder = ref body.builder
    let isMore  = resize(body, builder.compare(below, type, second, first), .Bool, .I32)
    let isLess  = resize(body, builder.compare(below, type, first, second), .Bool, .I32)
    return Operand.value(Native.S32, builder.compute(.Sub, .I32, isMore, isLess))
}

private func isPointerKind(kind: TypeKind)->bool => kind == .Pointer or kind == .BlockPointer

// Returns the result of a comparison from the order of its operands: -1, 0, 1, or 2 without any.
private func foldOrder(operator: TokenKind, order: s32)->Operand
{
    switch operator
    {
    case .SymEqualEqual:   return Operand.boolean(order == 0)
    case .SymBangEqual:    return Operand.boolean(order != 0)
    case .SymLess:         return Operand.boolean(order == -1)
    case .SymLessEqual:    return Operand.boolean(order <= 0)
    case .SymGreater:      return Operand.boolean(order == 1)
    case .SymGreaterEqual: return Operand.boolean(order == 0 or order == 1)
    default:               return Operand.constant(Native.S32, canonicalBits(.S32, cast #bit (u32, order == 2 ? 0 : order)))
    }
}

// Returns whether the values of a type can be compared by content.
private func isComparable(body: *Body, type: TypeId, met: *Array!{TypeId})->bool
{
    let record = deref body.typeOf(type)
    switch record.kind
    {
    case .Slice, .Array:
        return isComparable(body, record.element, met)

    case .Struct, .Record:
        if record.flags & .Union and not isTagged(body.program, type)
        {
            // Nothing tells which field it holds, so its bytes are compared.
            return true
        }

        // A struct can hold a slice of itself.
        if met.contains(type) or equalsOf(body.program, type) != NoValue
        {
            return true
        }

        met.add(type)
        completeType(body.program, type)
        let layout = deref body.program.types.structOf(type)
        for i in layout.fieldCount
        {
            let field = deref ref body.program.types.fields[layout.firstField + i]
            if isCompared(body.program, field) and not isComparable(body, field.type, met)
            {
                return false
            }
        }

        return true

    case .Invalid, .Void, .Any:
        return false

    default:
        return true
    }
}

// Returns whether two equal values of a type always have the same bytes.
private func isBitwise(body: *Body, type: TypeId)->bool
{
    let record = body.typeOf(type)
    let kind   = body.program.types.storageKind(type)
    return record.kind == .Array
           ? isBitwise(body, record.element)
           : TypeTable.isInteger(kind) or
             kind == .Closure or
             kind == .Bool or
             kind == .Rune or
             TypeTable.isAddress(kind)
}

// Returns the place in the module of the function that compares two values of a struct.
private func equalityOf(program: *Program, type: TypeId)->u32
{
    let known = program.equalities.tryFind(type)
    if known != null
    {
        return program.function(known.value).target
    }

    let index = addFunction(program, {
        kind: .Equal,
        signatureState: .Done,
        container: RootSymbol,
        receiver: type,
        returnType: Native.Bool})
    program.equalities.add(type, index)
    return program.function(index).target
}

// Writes the function that compares two values of a struct, given by their addresses.
func lowerEquality(program: *Program, index: u32)
{
    let info = deref program.function(index)
    var body = Body.forConstants(program, info.unit, info.container)
    let name = Format.toString("%.==", program.typeName(info.receiver).toString())
    body.builder.start(name.toString(), .I8)
    let left  = body.builder.newValue(.I64)
    let right = body.builder.newValue(.I64)
    body.builder.target.paramCount = 2
    body.builder.leave(equalValues(ref body, Operand.place(info.receiver, left), Operand.place(info.receiver, right)))
    body.builder.finish()
    deref ref program.module.functions[info.target] = #move body.builder.target
    program.function(index).bodyState = .Done
}

// Compares two constants kept in the module data, or gives an error when one holds an address.
private func compareData(body: *Body, left, right: Operand)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(left.type)
    switch record.kind
    {
    case .String:
        return Operand.boolean(program.textOf(left) == program.textOf(right))

    case .Slice, .Array:
        let count = record.kind == .Array ? record.count : left.count
        if record.kind == .Slice and left.count != right.count
        {
            return Operand.boolean(false)
        }

        let size = body.sizeOf(record.element)
        for i in count
        {
            let a     = body.loadData(record.element, left.bits + i * size)
            let equal = compareKnown(body, a, body.loadData(record.element, right.bits + i * size))
            if equal.isError() or equal.bits == 0
            {
                return equal
            }
        }

        return Operand.boolean(true)

    case .Struct, .Record:
        if left.type == right.type and equalsOf(program, left.type) != NoValue
        {
            return Operand.error()
        }

        let layout = deref program.types.structOf(left.type)
        if layout.tag != Native.Invalid
        {
            return compareCases(body, left, right)
        }

        if record.flags & .Union
        {
            return Operand.error()
        }

        for i in layout.fieldCount
        {
            let field = deref ref program.types.fields[layout.firstField + i]
            let index = left.type == right.type ? layout.firstField + i : findField(ref program.types, program.types.structOf(right.type), field.name)
            let other = deref ref program.types.fields[index]
            if not isCompared(program, field)
            {
                continue
            }

            let equal = compareKnown(body, placeOfField(body, left, ref field), placeOfField(body, right, ref other))
            if equal.isError() or equal.bits == 0
            {
                return equal
            }
        }

        return Operand.boolean(true)

    default:
        return Operand.error()
    }
}

func compareKnown(body: *Body, left, right: Operand)->Operand
{
    if left.kind == .Data and right.kind == .Data
    {
        return compareData(body, left, right)
    }

    if left.kind != .Constant or right.kind != .Constant
    {
        return Operand.error()
    }

    let isFloat = TypeTable.isFloat(body.kindOf(left.type))
    return Operand.boolean(isFloat ? left.toFloat() == right.toFloat() : left.bits == right.bits)
}

// Returns a register that tells whether two values of the same comparable type are equal.
func equalValues(body: *Body, left, right: Operand)->IrValue
{
    let builder = ref body.builder
    let program = body.program
    let record  = deref body.typeOf(left.type)
    switch record.kind
    {
    case .String, .Slice:
        let a      = body.pair(left)
        let b      = body.pair(right)
        let result = builder.newValue(.I8)
        let same   = builder.addBlock()
        let after  = builder.addBlock()
        builder.copyTo(result, builder.constant(.I8, 0))
        builder.branch(builder.compare(.Eq, .I64, a.second, b.second), same, after)
        builder.begin(same)
        let element = record.kind == .String ? Native.U8 : record.element
        builder.copyTo(result, equalElements(body, element, a.first, b.first, a.second))
        builder.begin(after)
        return result

    case .Array:
        let count = builder.constant(.I64, record.count)
        return equalElements(body, record.element, body.addressOf(left), body.addressOf(right), count)

    case .Struct, .Record:
        let a    = body.placeOf(left)
        let b    = body.placeOf(right)
        let hook = left.type == right.type ? equalsOf(program, left.type) : NoValue
        if hook != NoValue
        {
            return body.scalar(emitCall(body, .Call, targetOf(program, hook), [a, b], Native.Bool, {}, 0))
        }

        let layout = deref program.types.structOf(left.type)
        if layout.tag != Native.Invalid
        {
            return equalCases(body, a, b)
        }

        if record.flags & .Union
        {
            return equalElements(body, Native.U8, body.addressOf(a), body.addressOf(b), builder.constant(.I64, record.size))
        }

        var result = builder.constant(.I8, 1)
        for i in layout.fieldCount
        {
            let field = deref ref program.types.fields[layout.firstField + i]
            let index = left.type == right.type ? layout.firstField + i : findField(ref program.types, program.types.structOf(right.type), field.name)
            let other = deref ref program.types.fields[index]
            if not isCompared(program, field)
            {
                continue
            }

            let equal = equalValues(body, placeOfField(body, a, ref field), placeOfField(body, b, ref other))
            result = builder.compute(.And, .I8, result, equal)
        }

        return result

    case .Closure:
        return equalClosures(body, left, right)

    case .Interface:
        let a = body.pair(left)
        let b = body.pair(right)
        return builder.compute(.And, .I8, builder.compare(.Eq, .I64, a.first, b.first), builder.compare(.Eq, .I64, a.second, b.second))

    default:
        let type    = body.irType(left.type)
        let isFloat = type == .F32 or type == .F64
        let first   = body.scalar(left)
        return builder.compare(isFloat ? .EqF : .Eq, type, first, body.scalar(right))
    }
}

// Compares `count` elements one by one, or all their bytes at once when that is the same.
private func equalElements(body: *Body, element: TypeId, left, right, count: IrValue)->IrValue
{
    let builder = ref body.builder
    let size    = body.sizeOf(element)
    if isBitwise(body, element)
    {
        let bytes = size == 1 ? count : builder.compute(.Mul, .I64, count, builder.constant(.I64, size))
        return builder.compute(.MemEqual, .I8, left, right, bytes)
    }

    let stride = Math.max(size, 1)
    let total  = stride == 1 ? count : builder.compute(.Mul, .I64, count, builder.constant(.I64, stride))
    let offset = builder.newValue(.I64)
    let result = builder.newValue(.I8)
    let test   = builder.addBlock()
    let next   = builder.addBlock()
    let step   = builder.addBlock()
    let after  = builder.addBlock()
    builder.copyTo(offset, builder.constant(.I64, 0))
    builder.copyTo(result, builder.constant(.I8, 1))
    builder.begin(test)
    builder.branch(builder.compare(.LtU, .I64, offset, total), next, after)
    builder.begin(next)
    let a = Operand.place(element, builder.compute(.Add, .I64, left, offset))
    let b = Operand.place(element, builder.compute(.Add, .I64, right, offset))
    if body.kindOf(element) == .Struct
    {
        // A struct can hold a slice of itself, whose depth is only known at run time.
        let function = equalityOf(body.program, element)
        builder.copyTo(result, builder.call(.Call, .I8, function, [a.first, b.first]))
    }
    else
    {
        builder.copyTo(result, equalValues(body, a, b))
    }

    builder.branch(result, step, after)
    builder.begin(step)
    builder.copyTo(offset, builder.compute(.Add, .I64, offset, builder.constant(.I64, stride)))
    builder.jump(test)
    builder.begin(after)
    return result
}

// ------------------------------------------------------------------------------------------------
// Conditions

// Names what kind of value a condition asks the presence of.
private func absentFamily(kind: TypeKind)->string
{
    switch kind
    {
    case .Any:       return "an any"
    case .Interface: return "an interface"
    case .CString:   return "a cstring"
    case .Function:  return "a function"
    case .Closure:   return "a function"
    default:         return "a typeinfo"
    }
}

// Returns whether an expression names a parameter of a macro that is declared `maybe`.
private func isTestableParam(body: *Body, node: NodeId)->bool
{
    var item = node
    while body.tree().kindOf(item) == .ParenExpr
    {
        item = body.tree().slot(item, 0)
    }

    if body.expansion == 0 or body.tree().kindOf(item) != .Identifier
    {
        return false
    }

    let local = body.findLocal(body.nameOf(item))
    return local != 0 and body.locals[local - 1].isTestable
}

// Returns a value as the `bool` a condition tests.
func conditionOf(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    if value.isError()
    {
        return value
    }

    let kind = body.kindOf(value.type)
    let name = program.typeName(value.type)
    if kind == .Bool
    {
        var result = value
        result.type = Native.Bool
        return result
    }

    let isPointer = TypeTable.isAddress(kind) or kind == .Closure
    if (isPointer or TypeTable.isPair(kind) and kind != .Variadic) and
       not program.types.allowsNull(value.type) and
       not isTestableParam(body, node)
    {
        if isLateSlot(body, node)
        {
            return body.reject(.SemaErrBoolTestLateSlot, node, {"type", name})
        }

        if isPointerKind(kind) and not isInfoPointer(program, value.type)
        {
            return body.reject(.SemaErrBoolTestNotNullable, node, {"type", name})
        }

        if kind != .String and kind != .Slice
        {
            return body.reject(.SemaErrBoolTestNotNullableAbsence, node, {"type", name}, {"a-type-fam", absentFamily(kind)})
        }

        return body.reject(.SemaErrBoolTestNotNullableEmptiness, node, {"type", name}, {"a-type-fam", kind == .String ? "a string" : "a slice"})
    }

    let isFlags = kind == .Enum and program.types.enumOf(value.type).isFlags
    if isPointer or TypeTable.isPair(kind) and kind != .Variadic or isFlags or TypeTable.isNumeric(kind)
    {
        body.locate(node)
        var stored = value
        stored.type = isFlags ? body.typeOf(value.type).element : value.type
        if kind == .FloatLiteral
        {
            return Operand.boolean(value.toFloat() != 0)
        }

        return kind == .IntegerLiteral and value.kind == .Constant
               ? Operand.boolean(not program.wideOf(value).isZero())
               : testNonZero(body, stored)
    }

    if kind == .Struct and findCast(program, value, Native.Bool, {}) != NoValue
    {
        return convert(body, value, Native.Bool, node)
    }

    return body.reject(.SemaErrCannotCast, node, {"type", name}, {"requested-type", "bool"})
}

// Returns whether a value can be tested as a `bool`, even when the answer is always the same.
private func isCondition(body: *Body, value: Operand)->bool
{
    let kind = body.kindOf(value.type)
    return kind == .Bool or
           kind == .Closure or
           TypeTable.isAddress(kind) or
           TypeTable.isPair(kind) and
           kind != .Variadic or
           TypeTable.isNumeric(kind) or
           kind == .Enum and
           body.program.types.enumOf(value.type).isFlags or
           kind == .Struct and
           findCast(body.program, value, Native.Bool, {}) != NoValue
}

// Evaluates one side of `and` or `or`, and tells its type.
private func lowerSide(body: *Body, node: NodeId, yes, no: u32)->Operand
{
    body.side = {isWanted: true}
    let result = lowerCondition(body, node, yes, no)
    body.side.isWanted = false
    return result
}

func evaluateLogical(body: *Body, node: NodeId)->Operand
{
    let builder = ref body.builder
    let yes     = builder.addBlock()
    let no      = builder.addBlock()
    let after   = builder.addBlock()
    let known   = lowerCondition(body, node, yes, no)
    if known.isError() or known.isKnown()
    {
        let isTrue = known.isKnown() and known.bits != 0
        builder.begin(isTrue ? no : yes)
        if known.isError()
        {
            builder.jump(after)
        }

        builder.begin(isTrue ? yes : no)
        builder.begin(after)
        return known
    }

    let result = builder.newValue(.I8)
    builder.begin(yes)
    builder.copyTo(result, builder.constant(.I8, 1))
    builder.jump(after)
    builder.begin(no)
    builder.copyTo(result, builder.constant(.I8, 0))
    builder.begin(after)
    return Operand.value(Native.Bool, result)
}

// Names the blocks that the two sides of `and` or `or` lead to.
private struct ConditionExits
{
    yes, no: u32     // What the second side leads to
    decided: u32     // Where the first side goes when the other one does not run
}

// Goes to `yes` or to `no` by one truth value, when each exit of `and` or `or` has a block of its own.
//
// A block that several tests lead to has no place in the nested choices of a device, and would need a test more.
private func joinExits(body: *Body, exits: ConditionExits, known: Operand, isAnd: bool, yes, no: u32)
{
    let builder = ref body.builder
    let result  = builder.newValue(.I8)
    let join    = builder.addBlock()
    for block in [exits.decided, exits.yes, exits.no]
    {
        let isTrue = block == exits.yes or block == exits.decided and not isAnd
        builder.begin(block)
        builder.copyTo(result, builder.constant(.I8, isTrue ? 1_u64 : 0))
        builder.jump(join)
    }

    builder.begin(join)
    if known.isKnown()
    {
        builder.jump(known.bits != 0 ? yes : no)
        return
    }

    builder.branch(result, yes, no)
}

// Writes a condition as jumps to `yes` or to `no`, and returns its value when it is constant.
//
// The code after it belongs to neither block: the caller begins both. When the condition is
// constant, only the chosen one is reached.
func lowerCondition(body: *Body, node: NodeId, yes, no: u32)->Operand
{
    let tree    = body.tree()
    let builder = ref body.builder
    let kind    = tree.kindOf(node)
    let keeps   = body.keepsParts
    let program = body.program
    program.depth += 1
    defer program.depth -= 1
    if program.depth > DepthLimit
    {
        return rejectDepth(body, node)
    }

    if kind == .ParenExpr
    {
        return lowerCondition(body, tree.slot(node, 0), yes, no)
    }

    let isSide   = body.side.isWanted
    let negation = body.side.negation
    body.side = {}
    if kind == .UnaryExpr and body.operatorOf(node) == .KwdNot
    {
        body.side.negation = node
        let inner = lowerCondition(body, tree.slot(node, 0), no, yes)
        body.side = {type: inner.isError() ? Native.Invalid : Native.Bool}
        return inner.isKnown() ? Operand.boolean(inner.bits == 0) : inner
    }

    body.keepsParts = false
    if kind == .LogicalExpr
    {
        let isAnd    = body.operatorOf(node) == .KwdAnd
        let leftNode = tree.child(node, Slot.LogicalExpr.Left)
        let next     = builder.addBlock()
        let exits    = program.machine.isDevice
                       ? ConditionExits{builder.addBlock(), builder.addBlock(), builder.addBlock()}
                       : ConditionExits{yes, no, isAnd ? no : yes}
        body.part = {}
        let left = isAnd
                   ? lowerSide(body, leftNode, next, exits.decided)
                   : lowerSide(body, leftNode, exits.decided, next)
        let first = body.side
        let facts = saveFacts(body)
        builder.begin(next)

        // The left part of a long chain is itself one, which was looked at for its own right part.
        var part = applyPart(body, leftNode, isAnd)

        // The other side has no effect once the first one decides.
        let wasConstant = body.isConstant
        body.isConstant = wasConstant and not (left.isKnown() and (left.bits != 0) != isAnd)
        let right  = lowerSide(body, tree.child(node, Slot.LogicalExpr.Right), exits.yes, exits.no)
        let second = body.side
        body.side       = {type: Native.Bool}
        body.isConstant = wasConstant
        body.part       = #move part
        if (first.isRefused or second.isRefused) and
           first.type != Native.Invalid and
           second.type != Native.Invalid
        {
            let word = body.program.tokenText(body.unit, tree.node(node).token)
            body.program.reportToken(body.unit, .SemaErrBinaryOperandType, tree.node(node).token, {"tok", word}, {"left", body.program.typeName(first.type)}, {"right", body.program.typeName(second.type)})
        }

        mergeFacts(body, facts)
        let known = left.isKnown() and (left.bits != 0) == isAnd ? right : left
        if program.machine.isDevice
        {
            joinExits(body, exits, known, isAnd, yes, no)
        }

        if left.isError() or right.isError()
        {
            return Operand.error()
        }

        // A constant that decides alone hides the other side, which was still checked.
        if left.isKnown()
        {
            return (left.bits != 0) == isAnd ? right : left
        }

        return Operand.value(Native.Bool, NoValue)
    }

    // What it builds ends before the paths part, unless both meet again in the same statement.
    let mark      = body.defers.count
    let given     = evaluateValue(body, node)
    let isRefused = not given.isError() and not isCondition(body, given)
    body.side = {type: given.isError() ? Native.Invalid : given.type, isRefused: isSide and isRefused}
    if negation != NoValue and isRefused
    {
        return body.reject(.SemaErrUnaryOperandType, negation, {"tok", "not"}, {"type", body.program.typeName(given.type)})
    }

    let value = isSide and isRefused ? Operand.error() : conditionOf(body, given, node)
    let test  = value.isKnown() ? NoValue : body.scalar(value)
    if not keeps
    {
        finishTemporaries(body, mark)
    }

    if value.isKnown()
    {
        builder.jump(value.bits != 0 ? yes : no)
        return value
    }

    body.locate(node)
    builder.branch(test, yes, no)
    return value
}
