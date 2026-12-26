#global internal
#global namespace Semantic

using Core, Swag

// Chooses between the arms of `?:`, and finds the type that both have.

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

func evaluateConditional(body: *Body, node: NodeId, expected: TypeId)->Operand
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
