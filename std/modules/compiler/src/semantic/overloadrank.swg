#global internal
#global namespace Semantic

using Core

// Tells which of two functions fits the arguments of a call better.

// Tells which of two functions fits a call better: above zero for `left`, below for `right`.
//
// A function that takes each argument at least as directly as the other one, and one more directly, is
// better. When each takes an argument more directly than the other, neither is. When nothing in the
// arguments tells them apart, the parameters that keep their default value decide, then being generic, and
// the receiver last.
func compareFunctions(body: *Body, site: *const CallSite, left, right: u32)->s32
{
    let program    = body.program
    var leftOrder  = program.takeList()
    var rightOrder = program.takeList()
    defer
    {
        program.giveList(#move leftOrder)
        program.giveList(#move rightOrder)
    }

    discard matchArguments(body, site, left, ref leftOrder)
    discard matchArguments(body, site, right, ref rightOrder)
    var isSplit  = false
    let isBetter = compareArguments(body, site, left, right, ref leftOrder, ref rightOrder, ref isSplit)
    if isBetter != 0 or isSplit
    {
        return isBetter
    }

    let leftDefaults  = usesDefaults(program, left, ref leftOrder)
    let rightDefaults = usesDefaults(program, right, ref rightOrder)
    if leftDefaults != rightDefaults
    {
        return rightDefaults ? 1 : -1
    }

    let isLeftPlain  = program.function(left).bindings == 0
    let isRightPlain = program.function(right).bindings == 0
    if isLeftPlain != isRightPlain
    {
        return isLeftPlain ? 1 : -1
    }

    // A method is preferred on a value, and a function without `me` on a type.
    let isLeftMethod  = program.function(left).isMethod
    let isRightMethod = program.function(right).isMethod
    if isLeftMethod != isRightMethod
    {
        return isLeftMethod == site.hasReceiver ? 1 : -1
    }

    if not site.hasReceiver
    {
        return 0
    }

    let first  = fitOf(body, ref site.arguments[0], paramFor(body, left, ref leftOrder, 0))
    let second = fitOf(body, ref site.arguments[0], paramFor(body, right, ref rightOrder, 0))
    return first == second ? 0 : first > second ? 1 : -1
}

// Returns whether each of two functions takes an argument of the call more directly than the other one.
func splitsArguments(body: *Body, site: *const CallSite, left, right: u32)->bool
{
    let program    = body.program
    var leftOrder  = program.takeList()
    var rightOrder = program.takeList()
    defer
    {
        program.giveList(#move leftOrder)
        program.giveList(#move rightOrder)
    }

    discard matchArguments(body, site, left, ref leftOrder)
    discard matchArguments(body, site, right, ref rightOrder)
    var isSplit = false
    discard compareArguments(body, site, left, right, ref leftOrder, ref rightOrder, ref isSplit)
    return isSplit
}

// Tells which of two functions takes the arguments of a call more directly, as [[compareFunctions]] does.
// Sets `isSplit`, and returns zero, when each takes one of them more directly than the other.
func compareArguments(body: *Body, site: *const CallSite, left, right: u32, leftOrder, rightOrder: *const Array!{u32}, isSplit: maybe *bool = null)->s32
{
    let program = body.program
    let start   = site.hasReceiver ? 1_u64 : 0_u64

    // The two forms of a `#fwd` declaration are one function: a call that mixes values to copy and to move
    // takes the form that the first parameter to differ asks for.
    if areForwardForms(program, left, right)
    {
        for param, i in program.paramsOf(left) where leftOrder[i] != NoValue and leftOrder[i] >= start
        {
            let argument = ref site.arguments[leftOrder[i]]
            let way      = compareArgument(body, argument, left, right, param, program.paramsOf(right)[i])
            if way != 0
            {
                return way
            }
        }

        return 0
    }

    var result = 0_s32
    for i in start until site.arguments.count
    {
        let way = compareArgument(body, ref site.arguments[i], left, right, paramFor(body, left, leftOrder, i), paramFor(body, right, rightOrder, i))
        if way == 0
        {
            continue
        }

        if result != 0 and result != way
        {
            if isSplit != null
            {
                deref isSplit = true
            }

            return 0
        }

        result = way
    }

    return result
}

// Returns whether two functions are the two forms of one declaration with a `#fwd` parameter.
private func areForwardForms(program: *const Program, left, right: u32)->bool
{
    let first  = ref program.symbols[program.functions[left].symbol]
    let second = ref program.symbols[program.functions[right].symbol]
    return first.unit == second.unit and first.token == second.token and hasForward(program, left)
}

// Tells which of two parameters takes an argument more directly, as [[compareArguments]] does.
private func compareArgument(body: *Body, argument: *const CallArgument, left, right: u32, leftParam, rightParam: Parameter)->s32
{
    let program = body.program
    let first   = fitOf(body, argument, leftParam)
    let second  = fitOf(body, argument, rightParam)
    if first != second
    {
        return first > second ? 1 : -1
    }

    // A function becomes a closure for both, and only one of them fails as it does.
    let leftType  = deref body.typeOf(closureGoal(program, leftParam.type))
    let rightType = deref body.typeOf(closureGoal(program, rightParam.type))
    if leftType.kind == .Closure and
       rightType.kind == .Closure and
       (leftType.flags ^ rightType.flags) & .Fail != .Zero
    {
        let canFail = argument.isEvaluated ? cast(bool, body.typeOf(argument.value.type).flags & .Fail) : isFallibleLambda(body, argument.node)
        return canFail == cast(bool, leftType.flags & .Fail) ? 1 : -1
    }

    // A generic function takes a literal with the type it has when nothing asks for another. The types
    // of floating point numbers are not told apart. For a character, it wins over a plain `rune` too.
    let given = body.kindOf(argument.value.type)
    if TypeTable.isLiteral(given) and
       given != .FloatLiteral and
       (given == .CharacterLiteral or leftParam.type != rightParam.type)
    {
        let usual   = settle(body, argument.value, argument.node).type
        let isLeft  = program.function(left).bindings != 0 and leftParam.type == usual
        let isRight = program.function(right).bindings != 0 and rightParam.type == usual
        if isLeft != isRight
        {
            return isLeft ? 1 : -1
        }
    }

    return 0
}

// Returns whether [[rankOf]] tells all that [[compareFunctions]] looks at: a literal is compared by pairs.
func hasRanks(body: *Body, site: *const CallSite)->bool
{
    const MaxArguments = 18_u64
    if site.arguments.count > MaxArguments
    {
        return false
    }

    for ref argument in site.arguments
    {
        let given = body.kindOf(argument.value.type)
        if TypeTable.isLiteral(given) and given != .FloatLiteral
        {
            return false
        }
    }

    return true
}

// Stands for the rank of a function that takes a closure or a `#fwd` parameter, which is compared by pairs too.
const NoRank = Swag.U64.Max

// The bits of a rank below those of the arguments, which take three bits each.
private const TieBits = 6

// The lowest [[fitOf]] of an argument that has the type of its parameter.
const ExactFit = 6_u32

// The lowest [[fitOf]] of an argument that is copied or moved as its parameter asks.
const AskedFit = 4_u32

// Returns whether the function of the rank `first` is better than the one of `second`: no argument fits it
// less, and one fits it more or what comes after the arguments is higher.
func outranks(first, second: u64)->bool
{
    var left  = first >> TieBits
    var right = second >> TieBits
    if left == right
    {
        return first > second
    }

    while right != 0
    {
        if left & 7 < right & 7
        {
            return false
        }

        left  >>= 3
        right >>= 3
    }

    return true
}

// Returns what [[outranks]] compares of a function, as [[compareFunctions]] says.
func rankOf(body: *Body, site: *const CallSite, function: u32, order: *Array!{u32})->u64
{
    let program = body.program
    let info    = program.function(function)
    var result  = 0_u64
    if hasForward(program, function)
    {
        return NoRank
    }

    discard matchArguments(body, site, function, order)
    for i in (site.hasReceiver ? 1_u64 : 0_u64) until site.arguments.count
    {
        let param = paramFor(body, function, order, i)
        if body.kindOf(closureGoal(program, param.type)) == .Closure
        {
            return NoRank
        }

        result = result << 3 | fitOf(body, ref site.arguments[i], param)
    }

    result = result << 1 | (usesDefaults(program, function, order) ? 0_u64 : 1_u64)
    result = result << 1 | (info.bindings == 0 ? 1_u64 : 0_u64)
    result = result << 1 | (info.isMethod == site.hasReceiver ? 1_u64 : 0_u64)
    return result << 3 | (site.hasReceiver ? fitOf(body, ref site.arguments[0], paramFor(body, function, order, 0)) : 0_u32)
}

private func usesDefaults(program: *const Program, function: u32, order: *const Array!{u32})->bool
{
    for param, i in program.paramsOf(function) where order[i] == NoValue and not param.isVariadic
    {
        return true
    }

    return false
}

func paramFor(body: *Body, function: u32, order: *const Array!{u32}, argument: u64)->Parameter
{
    for ref param, i in body.program.paramsOf(function)
    {
        if order[i] == argument
        {
            return deref param
        }
    }

    return {}
}

// Returns how directly an argument fits a parameter: a value that is moved rather goes where it is
// taken, as does one without name when both forms come from `#fwd`.
func fitOf(body: *Body, argument: *const CallArgument, param: Parameter)->u32
{
    let value   = argument.value
    let isBare  = not argument.isEvaluated or isFresh(value)
    let isTaken = value.flags & .Moved or param.isForward and isBare
    let isAsked = param.isMove == isTaken
    let isSame  = argument.isEvaluated
                  ? isExact(body, value, param.type)
                  : value.isValue()
                  ? value.type == param.type
                  : argument.isLiteral
                  ? isExact(body, argument.element, body.typeOf(param.type).element)
                  : isExactLambda(body, argument.node, param.type)
    let isNear = not isSame and isNearest(body, argument, param.type)

    // Nothing can be written in a literal, so a slice that can be written comes last.
    if not argument.isEvaluated and argument.isLiteral
    {
        let record     = body.typeOf(param.type)
        let isWritable = record.kind == .Slice and not (record.flags & .Const)
        return (isAsked ? 4_u32 : 0) + (isWritable ? 0 : isSame ? 3 : 1)
    }

    return (isAsked ? isSame ? 6_u32 : 4 : isSame ? 2 : 0) + (isNear ? 1 : 0)
}

// Returns whether a parameter is the natural one for an argument that has another type, or none: the elements of an
// array that can be written stay so, those of a literal do not, and a name after a dot is first one of the enum
// around it.
private func isNearest(body: *Body, argument: *const CallArgument, type: TypeId)->bool
{
    let node = argument.node != 0 ? insideParens(body.tree(), argument.node) : 0_u32
    if node != 0 and body.tree().kindOf(node) == .ArrayLiteral
    {
        return body.kindOf(type) == .Slice and cast(bool, body.typeOf(type).flags & .Const)
    }

    if not argument.isEvaluated
    {
        return body.openEnums.contains(type) and body.tree().kindOf(node) == .AutoMemberAccessExpr
    }

    return argument.value.type != 0 and
           body.kindOf(argument.value.type) == .Array and
           body.kindOf(type) == .Slice and
           cast(bool, body.typeOf(type).flags & .Const) != cast(bool, argument.value.flags & .Mutable)
}

func isExact(body: *Body, value: Operand, type: TypeId)->bool
{
    if value.type == type
    {
        return true
    }

    // The address of the receiver is taken without converting it.
    let record = body.typeOf(type)
    if record.kind == .Function
    {
        return body.typeOf(value.type).flags & .Fail == record.flags & .Fail and hasSameSignature(ref body.program.types, value.type, type)
    }

    return record.kind == .Pointer and
           record.element == value.type and
           cast(bool, record.flags & .Const) != cast(bool, value.flags & .Mutable)
}
