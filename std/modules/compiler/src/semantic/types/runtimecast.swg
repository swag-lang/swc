#global internal
#global namespace Semantic

using Core

// Converts a value, or a type, to the one that a description names.
//
// The result is an `any` that still refers to the value, or a description. Only the runtime knows how the types of
// a program are related once their names are gone.

// Bytes of `RuntimeValueCastStorage`: the `any`, then the interface that it can refer to.
private const StorageSize = 32_u64

func castToInfo(body: *Body, goal: Operand, operand, node: NodeId)->Operand
{
    let program = body.program
    let builder = ref body.builder
    if not body.acceptsFailure and not body.propagates
    {
        return body.reject(.SemaErrFallibleCastRequiresHandler, node)
    }

    discard loadContext(program)
    let target = body.detach(goal)
    var value  = evaluateItem(body, operand)
    if value.isError()
    {
        return value
    }

    let open = program.types.withFlags(infoPointer(program), .Maybe)
    let kind = convert(body, target, open, node)
    body.locate(node)
    if value.kind == .Type or isInfoPointer(program, value.type)
    {
        let given  = convert(body, valueOfType(body, value), open, operand)
        let result = callRuntimeCast(body, "__runtimeTypeCast", [kind, given], node)
        failCast(body, builder.compare(.Ne, .I64, body.scalar(result), builder.constant(.I64, 0)), node)
        return Operand.value(infoPointer(program), body.scalar(result))
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, operand)
    }

    let isFixed = program.types.get(value.type).flags & .Const
    let source  = program.types.withFlags(Native.Any, .Maybe | isFixed)
    value = convert(body, value, source, operand)
    if value.isError()
    {
        return value
    }

    let given = Operand.place(source, builder.addSlot(16, 8))
    let room  = builder.addSlot(StorageSize, 8)
    body.store(given, value)
    let index  = runtimeCast(program, "__runtimeValueCast")
    let params = program.paramsOf(index)
    let from   = Operand.value(params[1].type, given.first)
    let into   = Operand.value(params[2].type, room)
    let result = callRuntimeCast(body, "__runtimeValueCast", [kind, from, into, Operand.boolean(isFixed != .Zero)], node)
    failCast(body, body.scalar(result), node)
    builder.markPlace(.Cast, room, 0, builder.position)
    return body.detach(Operand.place(program.types.withFlags(Native.Any, isFixed), room))
}

// Returns a function of the runtime by its name.
private func runtimeCast(program: *Program, name: string)->u32
{
    let index = program.symbols[program.find(runtimeScope(program), program.names.intern(name))].index
    resolveSignature(program, index)
    return index
}

private func callRuntimeCast(body: *Body, name: string, values: [..] const Operand, node: NodeId)->Operand
{
    let program = body.program
    let index   = runtimeCast(program, name)
    return emitCall(body, .Call, targetOf(program, index), values, program.function(index).returnType, {}, node)
}
