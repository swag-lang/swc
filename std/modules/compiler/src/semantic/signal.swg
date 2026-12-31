#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Returns the type of the object that holds the signal a function is called on, or `Invalid` when the function
// is not one of a struct with `Swag.Signal`.
//
// The signal must be written as a field: `button.sigPressed` belongs to a `button`.
func signalOwner(body: *Body, site: *const CallSite, function: u32)->TypeId
{
    let program  = body.program
    let receiver = program.function(function).receiver
    if receiver == Native.Invalid or
       body.kindOf(receiver) != .Struct or
       not site.hasReceiver or
       not (program.symbols[program.types.structOf(receiver).symbol].attributes.flags & .Signal)
    {
        return Native.Invalid
    }

    let tree   = body.tree()
    var signal = site.calleeNode
    switch tree.kindOf(signal)
    {
    case .MemberAccessExpr: signal = tree.child(signal, Slot.MemberAccessExpr.Left)
    case .AssignStmt:       signal = tree.child(signal, Slot.AssignStmt.Left)
    default: return Native.Invalid
    }

    if tree.kindOf(signal) == .MemberAccessExpr
    {
        return pointedStruct(body, lookQuietly(body, tree.child(signal, Slot.MemberAccessExpr.Left)).type)
    }

    if tree.kindOf(signal) != .AutoMemberAccessExpr
    {
        return Native.Invalid
    }

    let name = body.nameOf(tree.child(signal, Slot.AutoMemberAccessExpr.Name))
    for ref subject in body.subjects.toSlice().reversed() where hasField(body, pointedStruct(body, subject.type), name)
    {
        return pointedStruct(body, subject.type)
    }

    return body.receiver
}

// Returns a struct, or the one that a pointer points to, or `Invalid`.
private func pointedStruct(body: *const Body, type: TypeId)->TypeId
{
    let types  = ref body.program.types
    let plain  = types.plainOf(type)
    let target = TypeTable.isAddress(types.kindOf(plain)) ? types.plainOf(types.get(plain).element) : plain
    return types.kindOf(target) == .Struct ? target : Native.Invalid
}

// Returns the type of the callbacks that a signal of `owner` takes where its functions ask for `type`.
//
// The first argument that a callback receives is the owner, so it can take it as any struct from the one that
// `type` names to the one of the owner. `value` is the callback when it is known, and tells which one it takes.
func signalType(body: *Body, type, owner: TypeId, value: Operand)->TypeId
    where ends any Program.types
{
    if owner == Native.Invalid
    {
        return type
    }

    let program  = body.program
    let asked    = firstStruct(program, type)
    let given    = value.isValue() ? firstStruct(program, value.type) : Native.Invalid
    let receives = given != Native.Invalid ? given : owner
    if asked == Native.Invalid or
       receives == asked or
       not startsWith(program, owner, receives) or
       not startsWith(program, receives, asked)
    {
        return type
    }

    var params: Array!{TypeId}
    for i in program.types.get(type).count
    {
        params.add(program.types.statedParamOf(type, i))
    }

    params[0] = program.types.pointerTo(receives, program.types.get(params[0]).flags)
    let record = deref program.types.get(type)
    let plain  = program.types.functionOf(params.toSlice(), record.element, record.flags & ~(TypeFlags.Named | .Default))
    return record.kind == .Closure ? program.types.closureOf(plain) : plain
}

// Returns whether a function literal can be a callback of a signal of `owner`, as any struct that it starts with.
func fitsSignal(body: *Body, node: NodeId, type, owner: TypeId)->bool
    where ends any Program.types
{
    var item = owner
    while item != Native.Invalid
    {
        if fitsLambda(body, node, signalType(body, type, item, Operand.nothing()))
        {
            return true
        }

        item = startOf(body.program, item)
    }

    return false
}

// Returns the struct that the first parameter of a function type points to, or `Invalid`.
private func firstStruct(program: *const Program, type: TypeId)->TypeId
{
    let types = ref program.types
    let kind  = types.kindOf(type)
    if kind != .Function and kind != .Closure or types.get(type).count == 0
    {
        return Native.Invalid
    }

    let first = deref types.get(types.paramOf(type, 0))
    return first.kind == .Pointer and types.kindOf(first.element) == .Struct ? first.element : Native.Invalid
}

// Returns whether the memory of a struct starts with another one that it lends with `using`, or is one.
private func startsWith(program: *Program, type, first: TypeId)->bool
{
    var item = type
    while item != first and item != Native.Invalid
    {
        item = startOf(program, item)
    }

    return item == first
}

// Returns the struct that another one lends from its first bytes, or `Invalid`.
private func startOf(program: *Program, type: TypeId)->TypeId
{
    completeType(program, type)
    let layout = deref program.types.structOf(type)
    if layout.fieldCount == 0
    {
        return Native.Invalid
    }

    let field = deref ref program.types.fields[layout.firstField]
    return field.isUsing and field.offset == 0 and program.types.kindOf(field.type) == .Struct ? field.type : Native.Invalid
}
