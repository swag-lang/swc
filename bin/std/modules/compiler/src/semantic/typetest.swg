#global internal
#global namespace Semantic

using Core

// Types compared by `is`, and the dynamic views that go through the pointers a struct lends with `using`.

// Tells how to reach a part of a struct: the address of the whole is moved by the first distance, then each
// other one follows the pointer found there.
struct ViewPath
{
    offsets: Array!{u64}
    seen:    HashSet!{TypeId}     // Structs already looked into
    type:    TypeId     // The part
    isConst: bool       // One of the pointers only lets its target be read
}

// Pointers followed at most, since a struct can point at another one of its type.
private const MaxSteps = 8_u32

// Finds a part of type `goal`, which can be an interface, in a struct or behind the pointers it lends.
func findThrough(program: *Program, type, goal: TypeId, path: *ViewPath, distance = 0_u64, depth = 0_u32)->bool
{
    completeType(program, type)
    if program.types.kindOf(type) != .Struct or depth > MaxSteps or path.seen.contains(type)
    {
        return false
    }

    // Two structs can lend each other, and many ways can lead to the same one.
    path.seen.add(type)
    let isShape = program.types.kindOf(goal) == .Interface
    if type == goal or isShape and implementationFor(program, type, goal) != 0
    {
        path.offsets.add(distance)
        path.type = type
        return true
    }

    let layout = deref program.types.structOf(type)
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = deref ref program.types.fields[i]
        if not field.isUsing
        {
            continue
        }

        let record  = deref program.types.get(field.type)
        let isLink  = record.kind == .Pointer and record.strict == 0
        let count   = path.offsets.count
        let isConst = path.isConst
        if isLink
        {
            path.offsets.add(distance + field.offset)
            path.isConst = isConst or record.flags & .Const != .Zero
        }

        if findThrough(program, isLink ? record.element : field.type, goal, path, isLink ? 0_u64 : distance + field.offset, depth + 1)
        {
            return true
        }

        path.offsets.resize(count)
        path.isConst = isConst
    }

    return false
}

// Returns the address that a path leads to, or zero when one of the pointers is null.
func followPath(body: *Body, address: IrValue, path: *const ViewPath)->IrValue
{
    let builder = ref body.builder
    let result  = builder.newValue(.I64)
    let after   = builder.addBlock()
    var place   = address
    for offset, i in path.offsets
    {
        let next = builder.addBlock()
        builder.copyTo(result, place)
        builder.branch(builder.compare(.Ne, .I64, place, builder.constant(.I64, 0)), next, after)
        builder.begin(next)
        let isLast = i + 1 == path.offsets.count
        place = isLast ? builder.addressAt(place, offset) : builder.compute(.Load, .I64, place, imm: offset)
    }

    builder.copyTo(result, place)
    builder.jump(after)
    builder.begin(after)
    return result
}

// Returns whether what has a type can be seen as another one, which is what `is` tells about two types.
func isCompatible(body: *Body, type, goal: TypeId, node: NodeId)->bool
{
    let program = body.program
    let from    = deref program.types.get(type)
    let result  = deref program.types.get(goal)
    if type == goal
    {
        return true
    }

    let isLink = from.kind == .Pointer or from.kind == .BlockPointer
    let isRead = from.flags & .Const != .Zero and not (result.flags & .Const)
    if from.strict != 0 or result.strict != 0 or from.flags & .Maybe and not (result.flags & .Maybe)
    {
        return false
    }

    var path: ViewPath
    switch result.kind
    {
    case .Interface:
        if from.kind == .Interface
        {
            return not isRead and program.types.interfaceOf(type).type == program.types.interfaceOf(goal).type
        }

        let source = isLink ? from.element : type
        let shape  = program.types.interfaceOf(goal).type
        if not findThrough(program, source, shape, ref path)
        {
            return false
        }

        if not (result.flags & .Const) and (path.isConst or isLink and isRead)
        {
            return false
        }

        let tried = beginAttempt(program)
        let isMet = isAllowed(body, path.type, shape, node)
        endAttempt(program, tried)
        return isMet

    case .Pointer, .BlockPointer:
        if not isLink or isRead
        {
            return false
        }

        if from.element == result.element
        {
            return true
        }

        return result.kind == .Pointer and
               program.types.kindOf(result.element) == .Struct and
               findThrough(program, from.element, result.element, ref path) and
               (result.flags & .Const != .Zero or not path.isConst)

    case .Slice:
        return from.kind == .Slice and from.element == result.element and not isRead

    case .Struct:
        return from.kind == .Struct and findThrough(program, type, goal, ref path) and not path.isConst

    default:
        return false
    }
}

// Returns the description that the target of `is` gives when it is a value, or nothing when it is a type.
func targetInfo(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    var item = node
    while tree.kindOf(item) == .NamedType or tree.kindOf(item) == .ParenExpr
    {
        item = tree.slot(item, 0)
    }

    let kind     = tree.kindOf(item)
    let isChoice = kind == .ConditionalExpr
    if kind != .Identifier and kind != .MemberAccessExpr and kind != .CallExpr and not isChoice
    {
        return Operand.nothing()
    }

    let mark   = body.builder.mark()
    let ends   = body.defers.count
    let tried  = beginAttempt(body.program)
    let wanted = isChoice ? infoPointer(body.program) : 0_u32
    let facts  = saveFacts(body)
    let found  = evaluate(body, item, wanted)
    endAttempt(body.program, tried)
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    if not found.isValue() or not isInfoPointer(body.program, found.type)
    {
        return Operand.nothing()
    }

    return evaluate(body, item, wanted)
}

// Tells whether what a value or a description has as its type can be seen as the type that a description names.
func testInfo(body: *Body, value, goal: Operand, node: NodeId)->Operand
{
    discard loadReflection(body.program)
    return callLibrary(body, isInfoPointer(body.program, value.type) ? "fits" : "holdsType", [value, goal], node)
}
