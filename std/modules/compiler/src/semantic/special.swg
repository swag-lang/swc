#global internal
#global namespace Semantic

using Core

// Describes a function that gives a meaning to an operator.
private struct SpecialName
{
    name:    string     // Name
    shape:   string     // Declaration it must have
    generic: string     // Type of its only generic parameter, or nothing
    first:   u32        // Least number of parameters, the receiver included
    last:    u32        // Largest one
}

// The largest number of parameters of the functions that take any number of indices.
private const ManyIndices = 255_u32

private const SpecialNames: [?] SpecialName =
    [
        {"opCount", "mtd opCount() -> u64", "", 1, 1},
        {"opData", "mtd opData() -> *<type>", "", 1, 1},
        {"opCast", "mtd opCast() -> <type>", "", 1, 1},
        {"opEquals", "mtd opEquals(value: <type>) -> bool", "", 2, 2},
        {"opCompare", "mtd opCompare(value: <type>) -> s32", "", 2, 2},
        {"opBinary", "mtd const opBinary!{op: Swag.Operator}(other: <type>) -> <struct>", "Operator", 2, 2},
        {"opBinaryRight", "mtd const opBinaryRight!{op: Swag.Operator}(other: <type>) -> <struct>", "Operator", 2, 2},
        {"opUnary", "mtd const opUnary!{op: Swag.Operator}() -> <struct>", "Operator", 1, 1},
        {"opAssign", "mtd opAssign!{op: Swag.Operator}(value: <type>) -> void", "Operator", 2, 2},
        {"opSet", "mtd opSet(value: <type>) -> void", "", 2, 2},
        {"opSetLiteral", "mtd opSetLiteral!{suffix: string}(value: <type>) -> void", "string", 2, 2},
        {"opSlice", "mtd opSlice(low: u64, up: u64) -> <string or slice>", "", 3, 3},
        {"opIndex", "mtd opIndex(index: <type>[, index: <same type>...]) -> <type>", "", 2, ManyIndices},
        {"opIndexAssign",
         "mtd opIndexAssign!{op: Swag.Operator}(index: <type>[, index: <same type>...], value: <type>) -> void",
         "Operator",
         3,
         ManyIndices},
        {"opIndexSet", "mtd opIndexSet(index: <type>[, index: <same type>...], value: <type>) -> void", "", 3, ManyIndices},
        {"opIndexPtr", "mtd opIndexPtr(index: <type>[, index: <same type>...]) -> *<type>", "", 2, ManyIndices},
        {"opVisit", "mtd opVisit!{ptr: bool}(stmt: #code) -> void", "bool", 2, 2}]

// The members of `Swag.Operator`, in their order.
private const OperatorNames: [?] string =
    [
        "Add", "Sub", "Mul", "Div", "Mod", "BitAnd", "BitOr", "BitXor", "Shl", "Shr", "Not", "Pos", "Neg", "BitNot",
        "AddAssign", "SubAssign", "MulAssign", "DivAssign", "ModAssign", "BitAndAssign", "BitOrAssign", "BitXorAssign",
        "ShlAssign", "ShrAssign"]

// Returns the place of a member of `Swag.Operator`, or `NoValue`.
func operatorNamed(name: string)->u32
{
    for text, i in OperatorNames where text == name
    {
        return cast(u32, i)
    }

    return NoValue
}

// Tells which function an operator reaches.
struct SpecialChoice
{
    function: u32      // The function, or `NoValue`
    hasAny:   bool     // The type has functions of this name
    isWrong:  bool     // An argument has an error
}

// ------------------------------------------------------------------------------------------------
// Declarations

private func findSpecial(name: string)->maybe *const SpecialName
{
    for ref item in SpecialNames where item.name == name
    {
        return item
    }

    return null
}

// Returns whether a name is reserved for the functions that the operators call.
func isSpecialName(name: string)->bool
{
    return name.count > 2 and name[0 to 1] == "op" and name[2] >= 'A' and name[2] <= 'Z'
}

// Returns whether the language gives a meaning to a name of this kind.
func isReserved(name: string)->bool => findSpecial(name) != null

// Reports a function that an operator could not call the way it is declared.
func checkSpecialFunction(program: *Program, index: u32)
{
    let info   = deref program.function(index)
    let symbol = deref ref program.symbols[info.symbol]
    let name   = program.names.get(symbol.name)
    let known  = info.receiver != Native.Invalid ? findSpecial(name) : null
    if known == null or info.isInferred and info.returnType == Native.Invalid
    {
        return
    }

    if not hasRightShape(program, info, known)
    {
        reportShape(program, info, name, known.shape)
    }
}

// Reports a function whose name asks for another signature, `shape`.
func reportShape(program: *Program, info: FunctionInfo, name, shape: string)
{
    let token = program.symbols[info.symbol].token
    program.reportToken(info.unit, .SemaErrSpecOpSignature, token, {"tok", name})
    program.reportToken(info.unit, .SemaNoteExpectedSignature, token, {"value", shape})
}

private func hasRightShape(program: *Program, info: FunctionInfo, known: *const SpecialName)->bool
{
    let types = ref program.types
    if types.kindOf(info.receiver) != .Struct or
       info.paramCount < known.first or
       info.paramCount > known.last
    {
        return false
    }

    if info.bindings == 0 and not hasRightGeneric(program, info, known.generic)
    {
        return known.generic == "bool"
    }

    if info.generic != 0
    {
        // The types of its parameters are not known yet, and those of an instance are checked with it.
        return known.name != "opIndexAssign" or hasOneIndexType(program, info)
    }

    for param in program.paramsOf(program.symbols[info.symbol].index)
    {
        if param.type == Native.Invalid
        {
            // It was already reported.
            return true
        }
    }

    // The receiver can be `me` or a parameter that takes the value.
    let first     = types.get(program.params[info.firstParam].type)
    let isConst   = first.flags & .Const or first.kind == .Struct
    let result    = deref types.get(types.plainOf(info.returnType))
    let isNothing = info.returnType == Native.Void
    var isSame    = true
    if known.last == ManyIndices
    {
        let hasValue = known.name == "opIndexAssign" or known.name == "opIndexSet"
        let count    = hasValue ? info.paramCount - 1 : info.paramCount
        for i in 2_u32 until Math.max(count, 2)
        {
            isSame = isSame and program.params[info.firstParam + i].type == program.params[info.firstParam + 1].type
        }
    }

    switch known.name
    {
    case "opCount":
        return info.returnType == Native.U64

    case "opData":
        return TypeTable.isAddress(result.kind)

    case "opEquals":
        return info.returnType == Native.Bool

    case "opCompare":
        return info.returnType == Native.S32

    case "opCast":
        return not isNothing

    case "opUnary":
        return isConst and info.returnType == info.receiver

    case "opBinary", "opBinaryRight":
        let other   = types.get(program.params[info.firstParam + 1].type)
        let isFixed = not TypeTable.isAddress(other.kind) or other.flags & .Const
        return isConst and isFixed and info.returnType == info.receiver

    case "opSet", "opSetLiteral":
        let given = program.params[info.firstParam + 1].type
        return isNothing and given != info.receiver and types.get(given).element != info.receiver

    case "opSlice":
        let isView = result.kind == .Slice or result.kind == .String
        return isView and
               program.params[info.firstParam + 1].type == Native.U64 and
               program.params[info.firstParam + 2].type == Native.U64

    case "opIndex":
        return not isNothing and isSame

    case "opIndexPtr":
        return result.kind == .Pointer and not (result.flags & .Maybe) and isSame

    default:
        return isNothing and isSame
    }
}

// Returns whether the indices of a generic function have one type, as far as their names tell.
private func hasOneIndexType(program: *Program, info: FunctionInfo)->bool
{
    let tree   = program.treeOf(info.unit)
    let params = program.paramsOf(program.symbols[info.symbol].index)
    let first  = params[1].typeNode
    for i in 2_u64 until Math.max(params.count - 1, 2)
    {
        let other = params[i].typeNode
        if tree.kindOf(first) == .BuiltinType and
           tree.kindOf(other) == .BuiltinType and
           tree.node(first).token != tree.node(other).token and
           program.tokenKind(info.unit, tree.node(first).token) != program.tokenKind(info.unit, tree.node(other).token)
        {
            return false
        }
    }

    return true
}

// Returns whether a declaration has the generic parameter that its operator gives, and no other.
private func hasRightGeneric(program: *Program, info: FunctionInfo, wanted: string)->bool
{
    if info.generic == 0
    {
        return wanted.count == 0
    }

    let decl = deref ref program.generics[info.generic - 1]
    if wanted.count == 0 or decl.paramCount != 1
    {
        return false
    }

    let param = program.genericParams[decl.firstParam]
    if not param.isValue or param.type == 0 or param.init != 0
    {
        return false
    }

    let tree = program.treeOf(info.unit)
    var item = param.type
    while tree.kindOf(item) == .NamedType or tree.kindOf(item) == .MemberAccessExpr
    {
        item = tree.kindOf(item) == .NamedType ? tree.slot(item, 0) : tree.child(item, Slot.MemberAccessExpr.Name)
    }

    return program.tokenText(info.unit, tree.node(item).token) == wanted
}

// ------------------------------------------------------------------------------------------------
// Choice

// Returns the struct whose functions the operators on a value call, or `Invalid`.
func specialOwner(program: *const Program, value: Operand)->TypeId
{
    if not value.isValue()
    {
        return Native.Invalid
    }

    let type   = program.types.plainOf(value.type)
    let record = program.types.get(type)
    if record.kind == .Struct
    {
        return type
    }

    let isPresent = not (record.flags & .Maybe) or value.flags & .Checked
    let element   = record.kind == .Pointer and isPresent ? program.types.plainOf(record.element) : 0_u32
    return element != 0 and program.types.kindOf(element) == .Struct ? element : Native.Invalid
}

// Returns whether an operator on a value can call a function named `name`.
func hasSpecial(body: *Body, value: Operand, name: string)->bool
{
    let type = specialOwner(body.program, value)
    if type == Native.Invalid
    {
        return false
    }

    completeType(body.program, type)
    let id     = body.program.names.intern(name)
    var target = Operand.place(type, 0)
    if ownsSpecial(body.program, type, id)
    {
        return true
    }

    for _ in 8
    {
        let next = lentType(body, target.type, id)
        if next == Native.Invalid
        {
            return false
        }

        if ownsSpecial(body.program, next, id)
        {
            return true
        }

        target.type = next
    }

    return false
}

// Returns whether the `impl` of a struct declares an operator, whatever the sources that see it: what an
// operator means does not depend on the place that uses it.
private func ownsSpecial(program: *const Program, type: TypeId, name: NameId)->bool
{
    let symbol = program.types.structOf(type).symbol
    return symbol != 0 and program.find(symbol, name) != 0
}

// Returns the type of the field that lends a function to a struct, or `Invalid`.
private func lentType(body: *Body, type: TypeId, name: NameId)->TypeId
{
    let types  = ref body.program.types
    let layout = deref types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref types.fields[layout.firstField + i]
        if field.isUsing and
           types.kindOf(field.type) == .Struct and
           ownsSpecial(body.program, field.type, name)
        {
            return field.type
        }
    }

    return Native.Invalid
}

// Returns the call that an operator makes on `subject`, without its other arguments.
func openSpecial(subject: Operand, node: NodeId, given: Operand = Operand.nothing())->CallSite
{
    var site = CallSite{node: node, calleeNode: node, hasReceiver: true, given: given}
    site.arguments.add(CallArgument{value: subject, isEvaluated: true})
    return site
}

// Finds the function that an operator calls, in the type itself then in those it lends with `using`.
//
// The receiver of `site` becomes the value that the function takes.
private func chooseSpecial(body: *Body, site: *CallSite, name: string)->SpecialChoice
{
    let program = body.program
    let id      = program.names.intern(name)
    var result  = SpecialChoice{function: NoValue}
    var target  = site.arguments[0].value
    if not hasSpecial(body, target, name)
    {
        return result
    }

    target.type = program.types.plainOf(target.type)
    target      = followPointer(body, target, site.node)
    target.type = program.types.plainOf(target.type)
    for _ in 8
    {
        completeType(program, target.type)
        let first = program.find(program.types.structOf(target.type).symbol, id)
        if first != 0 and program.symbols[first].kind == .Function
        {
            site.arguments[0].value = target
            result.hasAny = true
            if not evaluateArguments(body, site)
            {
                result.isWrong = true
                return result
            }

            result.function = bestSpecial(body, site, first, ref result.isWrong)
            if result.isWrong
            {
                return result
            }

            if result.function != NoValue
            {
                return result
            }
        }

        let next = lender(body, target, id, site.node)
        if next.kind == .Nothing or next.isError()
        {
            break
        }

        target = next
    }

    return result
}

// Returns the function that suits the arguments best, or `NoValue` when none accepts them. Sets `isWrong`
// when two functions each suit an argument better, which is reported.
private func bestSpecial(body: *Body, site: *CallSite, first: SymbolId, isWrong: *bool)->u32
{
    let program  = body.program
    var best     = NoValue
    var symbol   = first
    var order    = program.takeList()
    var accepted = program.takeList()
    defer
    {
        program.giveList(#move order)
        program.giveList(#move accepted)
    }

    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        symbol = item.next
        if item.kind != .Function or site.isCommuted and not commutes(program, item.index, site.given)
        {
            continue
        }

        resolveSignature(program, item.index)
        if not matchArguments(body, site, item.index, ref order)
        {
            continue
        }

        let tried = beginAttempt(program)
        let index = specializeFor(body, item.index, site)
        endAttempt(program, tried)
        if index == NoValue
        {
            site.rejected.add({item.index, program.lastHushed})
            continue
        }

        if not acceptsArguments(body, site, index)
        {
            continue
        }

        best = best == NoValue or isBetter(body, site, index, best) ? index : best
        accepted.add(index)
    }

    for other in accepted where other != best and splitsArguments(body, site, best, other)
    {
        discard rejectAmbiguous(body, site.node, program.symbols[first].name, [program.function(best).symbol, program.function(other).symbol])
        deref isWrong = true
        return NoValue
    }

    return best
}

private func isBetter(body: *Body, site: *CallSite, index, best: u32)->bool
{
    let order = compareFunctions(body, site, index, best)
    if order != 0
    {
        return order > 0
    }

    // A value that cannot be written rather goes where it is only read.
    let program = body.program
    let first   = program.types.get(program.params[program.function(index).firstParam].type)
    return not (site.arguments[0].value.flags & .Mutable) and cast(bool, first.flags & .Const)
}

private func commutes(program: *Program, index: u32, given: Operand)->bool
{
    let attributes = ref program.function(index).attributes
    let commutes   = program.rareOf(attributes).commutes
    return attributes.flags & .Commutative and
           (commutes == 0 or commutes & (1_u32 << cast(u32, given.bits)) != 0)
}

// Calls the function chosen for an operator, or reports that none accepts the arguments.
private func callSpecial(body: *Body, site: *CallSite, name: string, choice: SpecialChoice)->Operand
{
    let program = body.program
    if choice.isWrong
    {
        return Operand.error()
    }

    if choice.function != NoValue
    {
        let isNew = program.function(choice.function).bindings != 0 and not program.function(choice.function).isRightShape
        if isNew and program.quiet == 0
        {
            // The types of a generic one are only known now.
            program.function(choice.function).isRightShape = true
            checkSpecialFunction(program, choice.function)
        }

        body.locate(site.node)
        return callFunction(body, choice.function, site)
    }

    // The only one there is tells what is wrong.
    let target = site.arguments[0].value
    let owner  = program.types.structOf(specialOwner(program, target)).symbol
    let first  = program.find(owner, program.names.intern(name))
    let errors = program.errors
    if first != 0 and program.symbols[first].next == 0
    {
        let result = callFunction(body, program.symbols[first].index, site)
        if program.errors != errors
        {
            return result
        }
    }

    var candidates: Array!{u32}
    var symbol = first
    while symbol != 0
    {
        candidates.add(program.symbols[symbol].index)
        symbol = program.symbols[symbol].next
    }

    return rejectOverloads(body, site, name, site.node, candidates.toSlice())
}

// ------------------------------------------------------------------------------------------------
// Operators

// Returns the member of `Swag.Operator` for an operator.
func operatorNumber(program: *Program, operator: TokenKind, isAssigned = false)->Operand
{
    var number = 0_u64
    switch operator
    {
    case .SymPlus:           number = 0
    case .SymMinus:          number = 1
    case .SymAsterisk:       number = 2
    case .SymSlash:          number = 3
    case .SymPercent:        number = 4
    case .SymAmpersand:      number = 5
    case .SymPipe:           number = 6
    case .SymCircumflex:     number = 7
    case .SymLowerLower:     number = 8
    case .SymGreaterGreater: number = 9
    default:                 break
    }

    return operatorMember(program, isAssigned ? number + 14 : number)
}

// Returns a member of `Swag.Operator` from its place.
private func operatorMember(program: *Program, number: u64)->Operand
{
    let type = libraryType(program, "Operator")
    completeType(program, type)
    return Operand.constant(type, number)
}

// Applies a unary operator to a struct that defines it, or returns `Nothing`.
func applySpecialUnary(body: *Body, operator: TokenKind, value: Operand, node: NodeId)->Operand
{
    if body.program.types.storageKind(value.type) != .Struct or not hasSpecial(body, value, "opUnary")
    {
        return Operand.nothing()
    }

    let number = operator == .KwdNot ? 10_u64 : operator == .SymPlus ? 11_u64 : operator == .SymMinus ? 12_u64 : 13_u64
    var site   = openSpecial(value, node, operatorMember(body.program, number))
    let choice = chooseSpecial(body, ref site, "opUnary")
    return callSpecial(body, ref site, "opUnary", choice)
}

// Applies the binary operator of a struct to a literal without a type.
func applyToLiteral(body: *Body, left, operator: Operand, node, literal: NodeId)->Operand
{
    var site = openSpecial(left, node, operator)
    site.arguments.add(CallArgument{node: literal})
    let choice = chooseSpecial(body, ref site, "opBinary")
    return callSpecial(body, ref site, "opBinary", choice)
}

// Applies a binary operator that one of the operands defines, or returns `Nothing`.
func applySpecialBinary(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    if specialOwner(program, left) == Native.Invalid and specialOwner(program, right) == Native.Invalid
    {
        return Operand.nothing()
    }

    let given    = operatorNumber(body.program, operator)
    var onLeft   = openSpecial(left, node, given)
    var onRight  = openSpecial(right, node, given)
    var reversed = openSpecial(right, node, given)
    onLeft.arguments.add(CallArgument{node: rightNode, value: right, isEvaluated: true})
    onRight.arguments.add(CallArgument{node: leftNode, value: left, isEvaluated: true})
    reversed.arguments.add(CallArgument{node: leftNode, value: left, isEvaluated: true})
    reversed.isCommuted = true

    let first  = chooseSpecial(body, ref onLeft, "opBinary")
    let second = chooseSpecial(body, ref onRight, "opBinaryRight")
    var third  = SpecialChoice{function: NoValue}
    if second.function == NoValue
    {
        third = chooseSpecial(body, ref reversed, "opBinary")
    }

    let other   = second.function != NoValue ? second.function : third.function
    var isRight = first.function == NoValue and other != NoValue
    if first.function != NoValue and other != NoValue
    {
        let isLeftExact  = takesExactly(body, ref onLeft, first.function)
        let isRightExact = takesExactly(body, ref onRight, other)
        if isLeftExact == isRightExact and first.function != other
        {
            body.report(.SemaErrAmbiguousSymbol, node, {"what", "function name"}, {"sym", "opBinary"})
            for index in [first.function, other]
            {
                let symbol = deref ref program.symbols[program.function(index).symbol]
                program.reportToken(symbol.unit, .SemaNoteCouldBe, symbol.token, {"sym", program.names.get(symbol.name)}, {"a-sym-fam", "a function"})
            }

            return Operand.error()
        }

        isRight = isRightExact and not isLeftExact
    }

    if isRight and second.function != NoValue
    {
        return callSpecial(body, ref onRight, "opBinaryRight", second)
    }

    if isRight
    {
        return callSpecial(body, ref reversed, "opBinary", third)
    }

    if first.function == NoValue
    {
        for item in onLeft.rejected where item.reason == .SemaErrFunctionWhereFailed
        {
            // The type has this operator for other cases.
            return rejectOperands(body, left, right, node, leftNode, rightNode)
        }
    }

    if first.hasAny
    {
        return callSpecial(body, ref onLeft, "opBinary", first)
    }

    return second.hasAny ? callSpecial(body, ref onRight, "opBinaryRight", second) : Operand.nothing()
}

private func takesExactly(body: *Body, site: *CallSite, function: u32)->bool
{
    let params = body.program.paramsOf(function)
    return params.count == 2 and isExact(body, site.arguments[1].value, params[1].type)
}

// Compares two values with a function that one of them defines, or returns `Nothing`.
func compareSpecial(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program    = body.program
    let isEquality = operator == .SymEqualEqual or operator == .SymBangEqual
    let name       = isEquality ? "opEquals" : "opCompare"
    let isLeft     = isSpecialSide(program, left, right)
    let isRight    = isSpecialSide(program, right, left)
    if not isLeft and not isRight
    {
        return Operand.nothing()
    }

    var site   = openSpecial(left, node)
    var choice = SpecialChoice{function: NoValue}
    site.arguments.add(CallArgument{node: rightNode, value: right, isEvaluated: true})
    if isLeft
    {
        choice = chooseSpecial(body, ref site, name)
    }

    var isReversed = false
    if choice.function == NoValue
    {
        // The equality of two values of one type always has a meaning.
        let isAlike = specialOwner(program, left) == specialOwner(program, right)
        if isLeft and isAlike and isEquality
        {
            return Operand.nothing()
        }

        var other  = openSpecial(right, node)
        var second = SpecialChoice{function: NoValue}
        other.arguments.add(CallArgument{node: leftNode, value: left, isEvaluated: true})
        if isRight
        {
            second = chooseSpecial(body, ref other, name)
        }

        if second.function != NoValue
        {
            isReversed = true
            choice     = second
            site       = #move other
        }
        else if not choice.hasAny
        {
            return Operand.nothing()
        }
    }

    let result = callSpecial(body, ref site, name, choice)
    if result.isError()
    {
        return result
    }

    if isEquality
    {
        return operator == .SymEqualEqual ? result : invert(body, result)
    }

    let zero = Operand.constant(Native.S32, 0)
    if operator == .SymLessEqualGreater
    {
        return isReversed ? applyBinary(body, .SymMinus, 0, zero, result, node, leftNode, rightNode) : result
    }

    return isReversed
           ? compareValues(body, operator, zero, result, node, leftNode, rightNode)
           : compareValues(body, operator, result, zero, node, leftNode, rightNode)
}

// Returns whether a value brings its functions in a comparison with another one.
private func isSpecialSide(program: *const Program, value, other: Operand)->bool
{
    if not value.isValue() or not other.isValue()
    {
        return false
    }

    // Two pointers are compared as such.
    let isPointer = TypeTable.isAddress(program.types.storageKind(value.type))
    return specialOwner(program, value) != Native.Invalid and
           not (isPointer and TypeTable.isAddress(program.types.storageKind(other.type)))
}

// Writes a value in a struct with the function it has for that, and returns whether it did, or
// reported why it cannot.
//
// `operator` is the one before `=`, or `Invalid` for a plain assignment. Without `value`, the function
// tells the type of the lambda at `valueNode`.
func setSpecial(body: *Body, target, value: Operand, operator: TokenKind, node, valueNode: NodeId)->bool
{
    let isPlain = operator == .Invalid
    let name    = isPlain ? "opSet" : "opAssign"
    if body.program.types.storageKind(target.type) != .Struct or
       not hasSpecial(body, target, name)
    {
        return false
    }

    var site = openSpecial(target, node, isPlain ? Operand.nothing() : operatorNumber(body.program, operator, true))
    site.arguments.add(CallArgument{node: valueNode, value: value, isEvaluated: value.kind != .Nothing})
    let choice = chooseSpecial(body, ref site, name)

    // Another struct that only a cast turns into this one is reported as such, rather than as a wrong argument.
    let role: CastRole = body.kindOf(value.type) == .Struct ? .Explicit : .Other
    if choice.function == NoValue and
       not choice.isWrong and
       isPlain and
       planCast(body.program, value, target.type, {role: role}).step != .Fail
    {
        return false
    }

    if choice.function == NoValue and not choice.isWrong and not isPlain
    {
        let given = value.kind == .Nothing ? settle(body, evaluate(body, valueNode), valueNode) : value
        discard given.isError() or rejectOperands(body, target, given, node, node, valueNode).isError()
        return true
    }

    discard callSpecial(body, ref site, name, choice)
    return true
}

// Returns the next function of a chain of symbols with one name, its signature resolved, or `NoValue`. `symbol` follows the chain.
func nextFunction(program: *Program, symbol: *u32)->u32
{
    while deref symbol != 0
    {
        let item = deref ref program.symbols[deref symbol]
        deref symbol = item.next
        if item.kind == .Function
        {
            resolveSignature(program, item.index)
            return item.index
        }
    }

    return NoValue
}

// Returns the function `opEquals` that compares two values of one type, or `NoValue`.
func equalsOf(program: *Program, type: TypeId)->u32
{
    let owner  = program.types.kindOf(type) == .Struct ? program.types.structOf(type).symbol : 0_u32
    var symbol = owner != 0 ? program.find(owner, program.names.intern("opEquals")) : 0_u32
    for
    {
        let index = nextFunction(program, ref symbol)
        if index == NoValue
        {
            break
        }

        let info  = deref program.function(index)
        let other = info.paramCount == 2 ? program.params[info.firstParam + 1].type : 0_u32
        if other == type or other != 0 and program.types.kindOf(other) == .Pointer and program.types.get(other).element == type
        {
            return index
        }
    }

    return NoValue
}

// ------------------------------------------------------------------------------------------------
// Conversions

// Returns the function `opSet` of a struct that takes a value, or `NoValue`.
func findSet(program: *Program, value: Operand, target: TypeId, context: CastContext)->u32
{
    let isAsked = context.isGiven or
                  context.role == .Explicit or
                  context.role == .Initial or
                  context.role == .Field
    var best   = NoValue
    var symbol = program.find(program.types.structOf(target).symbol, program.names.intern("opSet"))
    for
    {
        let index = nextFunction(program, ref symbol)
        if index == NoValue
        {
            break
        }

        let info = deref program.function(index)
        if info.paramCount != 2 or info.generic != 0 or not isAsked and not (info.attributes.flags & .Implicit)
        {
            continue
        }

        let type = program.params[info.firstParam + 1].type
        if type == value.type
        {
            return index
        }

        // A struct can only convert itself to something else than a struct.
        let isPart = program.types.storageKind(value.type) == .Struct and program.types.storageKind(type) != .Struct
        if best == NoValue and
           type != target and
           planCast(program, value, type, {role: .Argument, isAlone: not isPart}).step != .Fail
        {
            best = index
        }
    }

    return best
}

// Returns the function `opCast` of a struct that gives a value of type `target`, or `NoValue`.
func findCast(program: *Program, value: Operand, target: TypeId, context: CastContext)->u32
{
    var best   = NoValue
    var symbol = program.find(program.types.structOf(value.type).symbol, program.names.intern("opCast"))
    for
    {
        let index = nextFunction(program, ref symbol)
        if index == NoValue
        {
            break
        }

        let info = deref program.function(index)
        if info.paramCount != 1 or context.role != .Explicit and not (info.attributes.flags & .Implicit)
        {
            continue
        }

        if info.returnType != target and not givesAlike(program, info.returnType, target)
        {
            continue
        }

        // Only an explicit cast leaves a strict alias. The type that accepts null as well does not have it.
        let isLeft  = program.types.allowsNull(target) and not program.types.allowsNull(info.returnType)
        let isOther = not isLeft and program.types.plainOf(info.returnType) != program.types.withoutFlags(info.returnType, .Maybe)
        if context.role != .Explicit and
           isOther and
           program.types.withoutFlags(info.returnType, .Maybe) != program.types.withoutFlags(target, .Maybe)
        {
            continue
        }

        // One that can write its value is only for a variable, for which it is better.
        if program.types.get(program.params[info.firstParam].type).flags & .Const
        {
            best = best == NoValue ? index : best
        }
        else if value.flags & .Mutable
        {
            return index
        }
    }

    return best
}

// Returns whether a type only differs from another one by accepting null.
private func givesAlike(program: *Program, given, target: TypeId)->bool
{
    let types = ref program.types
    let plain = types.plainOf(target)
    let other = types.plainOf(given)
    return other == plain or
           types.allowsNull(target) and
           not types.allowsNull(given) and
           types.withoutFlags(plain, .Maybe) == other
}

// Converts a value with the function that a conversion found.
func convertSpecial(body: *Body, value: Operand, target: TypeId, decided: CastPlan, node: NodeId)->Operand
{
    body.locate(node)
    if decided.step == .Cast
    {
        var site   = openSpecial(value, node)
        let result = callFunction(body, decided.function, ref site)
        return result.isError() ? result : convert(body, result, target, node, {role: .Explicit})
    }

    if needsValue(body, target) and leavesUnset(body.program, decided.function)
    {
        return rejectDefault(body, target, node)
    }

    let place    = body.addStorage(target)
    var receiver = place
    receiver.flags = .Mutable
    initialize(body, place)
    var site = openSpecial(receiver, node)
    site.arguments.add(CallArgument{node: node, value: value, isEvaluated: true})
    let first = body.builder.target.code.count
    if callFunction(body, decided.function, ref site).isError()
    {
        return Operand.error()
    }

    markSet(body, place, body.program.function(decided.function), first)
    return ownedStruct(body, place)
}

private func ownedStruct(body: *Body, place: Operand)->Operand
{
    var result = place
    result.flags = .Temporary
    return lifetimeOf(body.program, place.type) != .Zero ? own(body, result) : result
}

// Returns the literal of an expression whose suffix names no type, which only a struct can receive.
func ownSuffixOf(body: *Body, node: NodeId)->NodeId
{
    let tree = body.tree()
    var item = node
    while tree.kindOf(item) == .ParenExpr or
          tree.kindOf(item) == .InitializerExpr or
          tree.kindOf(item) == .UnaryExpr
    {
        let isSign = tree.kindOf(item) != .UnaryExpr or
                     body.operatorOf(item) == .SymMinus or
                     body.operatorOf(item) == .SymPlus
        if not isSign
        {
            return 0
        }

        item = tree.slot(item, 0)
    }

    if tree.kindOf(item) != .SuffixLiteral
    {
        return 0
    }

    let suffix = suffixName(tree, item)
    if tree.kindOf(suffix) != .Identifier
    {
        return 0
    }

    // A function can have the name of a unit, which never names a type.
    let found = findSymbol(body, body.nameOf(suffix))
    return found == 0 or body.program.symbols[found].kind == .Function ? item : 0
}

private func suffixName(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    let suffix = tree.child(node, Slot.SuffixLiteral.Suffix)
    return tree.kindOf(suffix) == .NamedType ? tree.slot(suffix, 0) : suffix
}

// Gives a literal with a suffix of its own to the struct in `place`, or returns `Nothing` when it is
// something else.
func setLiteral(body: *Body, place: Operand, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let literal = specialOwner(program, place) != Native.Invalid ? ownSuffixOf(body, node) : 0_u32
    if literal == 0 or not hasSpecial(body, place, "opSetLiteral")
    {
        return Operand.nothing()
    }

    var isMinus = false
    var item    = node
    while item != literal
    {
        if tree.kindOf(item) == .UnaryExpr and body.operatorOf(item) == .SymMinus
        {
            isMinus = not isMinus
        }

        item = tree.slot(item, 0)
    }

    var value = evaluate(body, tree.child(item, Slot.SuffixLiteral.Literal))
    if value.isError()
    {
        return value
    }

    if isMinus
    {
        value = value.type == Native.IntegerLiteral
                ? literalOf(program.wideOf(value).negated())
                : Operand.float(value.type, -value.toFloat())
    }

    let name = program.names.get(body.nameOf(suffixName(tree, item)))
    var site = openSpecial(place, node, program.stringOperand(name))
    site.arguments.add(CallArgument{node: node, value: value, isEvaluated: true})
    let choice = chooseSpecial(body, ref site, "opSetLiteral")
    let result = callSpecial(body, ref site, "opSetLiteral", choice)
    return result.isError() ? result : place
}

// Returns a struct of type `type` made from a literal with a suffix of its own, or `Nothing`.
func literalStruct(body: *Body, type: TypeId, node: NodeId)->Operand
{
    if body.program.types.storageKind(type) != .Struct or ownSuffixOf(body, node) == 0
    {
        return Operand.nothing()
    }

    let place    = body.addStorage(type)
    var receiver = place
    receiver.flags = .Mutable
    initialize(body, place)
    let result = setLiteral(body, receiver, node)
    return result.kind != .Place ? result : ownedStruct(body, place)
}

// ------------------------------------------------------------------------------------------------
// Elements

// Gives a struct in a `let` the functions that write through it, like its elements.
private func asWritable(value: Operand)->Operand
{
    var result = value
    if isHeldByLet(value)
    {
        result.flags |= .Mutable
    }

    return result
}

// Returns an element of a struct that defines it, or `Nothing` when it has no function for that.
//
// `isPlace` asks for the element itself rather than for its value.
func indexSpecial(body: *Body, value: Operand, indices: [..] const u32, node: NodeId, isPlace: bool)->Operand
{
    var site = openSpecial(value, node)
    for index in indices
    {
        site.arguments.add(CallArgument{node: index})
    }

    var isKnown = false
    for i in 2
    {
        let name   = isPlace == (i == 0) ? "opIndexPtr" : "opIndex"
        var choice = chooseSpecial(body, ref site, name)
        if isPlace and choice.function != NoValue and name == "opIndexPtr" and isHeldByLet(value)
        {
            let program  = body.program
            let receiver = program.types.get(program.params[program.function(choice.function).firstParam].type)
            if not (receiver.flags & .Const) and hasSpecial(body, value, "opIndex")
            {
                // A value that is only read rather goes to the function that gives a copy.
                isKnown = true
                continue
            }

            // Several of them can tell the place.
            site.arguments[0].value = asWritable(value)
            choice = chooseSpecial(body, ref site, name)
        }

        isKnown = isKnown or choice.hasAny
        if choice.isWrong
        {
            return Operand.error()
        }

        if choice.function != NoValue
        {
            let result = callSpecial(body, ref site, name, choice)
            return result.isError() or name == "opIndex" ? result : pointedBy(body, result, node)
        }
    }

    if not isKnown
    {
        return Operand.nothing()
    }

    if site.arguments.count == 2 and site.arguments[1].isEvaluated
    {
        let index = site.arguments[1].value
        let kind  = body.kindOf(index.type)
        if index.isValue() and not TypeTable.isInteger(kind) and kind != .IntegerLiteral
        {
            return body.reject(.SemaErrIndexNotInt, indices[0], {"type", body.program.typeName(index.type)})
        }
    }

    let name = hasSpecial(body, value, "opIndex") ? "opIndex" : "opIndexPtr"
    return callSpecial(body, ref site, name, chooseSpecial(body, ref site, name))
}

// Returns the type of a parameter of the only function of this name that a struct has, or `Invalid`.
private func soleParameter(body: *Body, value: Operand, name: string, index: u32)->TypeId
{
    let program = body.program
    let owner   = program.types.structOf(specialOwner(program, value)).symbol
    let first   = program.find(owner, program.names.intern(name))
    if first == 0 or program.symbols[first].kind != .Function or program.symbols[first].next != 0
    {
        return Native.Invalid
    }

    resolveSignature(program, program.symbols[first].index)
    let info = deref program.function(program.symbols[first].index)
    return info.generic == 0 and index < info.paramCount ? program.params[info.firstParam + index].type : Native.Invalid
}

// Writes an element of `value` when it is a struct with a function for that, and returns whether it
// did, or reported why it cannot.
//
// `node` is the assignment and `operator` the one before `=`, or `Invalid` for a plain one.
func assignSpecial(body: *Body, value: Operand, node: NodeId, operator: TokenKind)->bool
{
    let tree    = body.tree()
    let isPlain = operator == .Invalid
    let name    = isPlain ? "opIndexSet" : "opIndexAssign"
    if not hasSpecial(body, value, name)
    {
        return false
    }

    let left      = tree.child(node, Slot.AssignStmt.Left)
    let valueNode = tree.child(node, Slot.AssignStmt.Right)

    var site = openSpecial(value, node, isPlain ? Operand.nothing() : operatorNumber(body.program, operator, true))
    if tree.kindOf(left) == .IndexExpr
    {
        site.arguments.add(CallArgument{node: tree.child(left, Slot.IndexExpr.Index)})
    }
    else
    {
        for index in tree.childList(left, Slot.IndexListExpr.Indices)
        {
            site.arguments.add(CallArgument{node: index})
        }
    }

    // The only function there is tells which value it takes.
    var argument = CallArgument{node: valueNode}
    let wanted   = isPlain ? soleParameter(body, value, name, cast(u32, site.arguments.count)) : Native.Invalid
    let isMoved  = tree.node(node).modifiers & NodeModifier.Move != 0
    if wanted != Native.Invalid or isMoved
    {
        argument.value       = isMoved ? evaluateWith(body, valueNode, wanted, NodeModifier.Move) : evaluateGiven(body, valueNode, wanted)
        argument.isEvaluated = true
        if argument.value.isError()
        {
            return true
        }
    }

    site.arguments.add(argument)
    let choice = chooseSpecial(body, ref site, name)
    if value.flags & .Constant and
       (choice.function == NoValue or not (body.typeOf(body.program.paramsOf(choice.function)[0].type).flags & .Const))
    {
        discard checkTarget(body, value, tree.slot(left, 0))
        return true
    }

    if choice.function != NoValue or
       choice.isWrong or
       not isPlain or
       not hasSpecial(body, value, "opIndexPtr")
    {
        discard callSpecial(body, ref site, name, choice)
        return true
    }

    // The element is written where it is.
    let given = deref site.arguments.backPtr()
    site.arguments.removeBack()
    site.arguments[0].value = value
    let found = callSpecial(body, ref site, "opIndexPtr", chooseSpecial(body, ref site, "opIndexPtr"))
    if found.isError()
    {
        return true
    }

    let target = checkTarget(body, pointedBy(body, found, left), left)
    if not target.isError()
    {
        let modifiers = tree.node(node).modifiers
        let written   = given.isEvaluated ? given.value : evaluateWith(body, valueNode, target.type, modifiers)
        write(body, target, written, left, valueNode, modifiers & (NodeModifier.NoDrop | NodeModifier.Relocate) == 0)
    }

    return true
}

// Returns a part of a struct that defines it, or `Nothing`.
func sliceSpecial(body: *Body, value: Operand, range, node: NodeId)->Operand
{
    let tree        = body.tree()
    let low         = tree.child(range, Slot.RangeExpr.Low)
    let high        = tree.child(range, Slot.RangeExpr.High)
    let isInclusive = tree.node(range).flags & NodeFlag.RangeInclusive != 0
    if not hasSpecial(body, value, "opSlice") or high == 0 and not hasSpecial(body, value, "opCount")
    {
        return Operand.nothing()
    }

    let first = low != 0 ? specialBound(body, low) : Operand.constant(Native.U64, 0)
    var last  = Operand.nothing()
    if high != 0
    {
        last = specialBound(body, high)
    }
    else
    {
        last = tellSpecial(body, value, "opCount", node)
        last = last.isValue() ? body.detach(last) : last
    }

    if first.isError() or not last.isValue()
    {
        return Operand.error()
    }

    if first.kind == .Constant and last.kind == .Constant and high != 0
    {
        let from = Format.toString("%", first.bits)
        let end  = Format.toString("%", last.bits)
        if first.bits > last.bits
        {
            return body.reject(.SemaErrRangeInvalidBounds, range, {"left", from}, {"right", end})
        }

        if first.bits == last.bits and not isInclusive
        {
            return body.reject(.SemaErrRangeEmptyOpSlice, range, {"left", from}, {"right", end})
        }
    }

    // The function takes the last position rather than the one after.
    if high == 0 or not isInclusive
    {
        let builder = ref body.builder
        last = last.kind == .Constant
               ? Operand.constant(Native.U64, last.bits - 1)
               : Operand.value(Native.U64, builder.compute(.Sub, .I64, body.scalar(last), builder.constant(.I64, 1)))
    }

    var site = openSpecial(asWritable(value), node)
    site.arguments.add(CallArgument{node: range, value: first, isEvaluated: true})
    site.arguments.add(CallArgument{node: range, value: last, isEvaluated: true})
    return callSpecial(body, ref site, "opSlice", chooseSpecial(body, ref site, "opSlice"))
}

private func specialBound(body: *Body, node: NodeId)->Operand
{
    let value = evaluateValue(body, node, Native.U64)
    return value.isError() ? value : body.detach(indexValue(body, value, node))
}

// Returns the number of elements, or the address of the first one, that a struct tells, or `Nothing`.
func tellSpecial(body: *Body, value: Operand, name: string, node: NodeId)->Operand
{
    if not hasSpecial(body, value, name)
    {
        return Operand.nothing()
    }

    // One that is not `const` is accepted when nothing proves that it writes, as for a `let`.
    var subject = value
    if not (value.flags & .Mutable)
    {
        subject.flags |= .Dotted
    }

    var site = openSpecial(subject, node)
    return callSpecial(body, ref site, name, chooseSpecial(body, ref site, name))
}

// Runs a loop over a struct that defines it. Returns whether it did, or reported why it cannot.
func visitSpecial(body: *Body, node: NodeId, value: Operand)->bool
{
    if not hasSpecial(body, value, "opVisit")
    {
        return false
    }

    let tree  = body.tree()
    let byRef = tree.node(node).flags & NodeFlag.LoopByAddress != 0

    var given = value
    if isFresh(value) or value.flags & .Temporary
    {
        // A part of a value without a name can be written, and the whole value is only read.
        let form   = tree.kindOf(insideParens(tree, tree.slot(node, 1)))
        let isPart = form == .MemberAccessExpr or form == .IndexExpr
        given.flags &= ~OperandFlags.Mutable
        given.flags |= isPart ? .Mutable : .Dotted
    }

    var site = openSpecial(given, node, Operand.boolean(byRef))
    startExpansions(body)
    body.codes.add(CodeValue{
        node: tree.slot(node, 3),
        condition: tree.slot(node, 2),
        binders: tree.slot(node, 0),
        isLoop: true,
        result: Native.Void,
        site: siteOf(body)})
    let type = body.program.types.codeOf(Native.Void)
    let code = Operand{kind: .Code, type: type, first: cast(u32, body.codes.count - 1)}
    site.arguments.add(CallArgument{node: node, value: code, isEvaluated: true, isCode: true})
    let choice = chooseSpecial(body, ref site, "opVisit")
    let source = site.arguments[0].value
    let first  = body.builder.target.code.count
    body.builder.marks.changes.open += 1
    discard callSpecial(body, ref site, "opVisit", choice)
    body.builder.marks.changes.open -= 1
    markVisit(body, source, first, tree.slot(node, 1), tree.slot(node, 3))
    return true
}
