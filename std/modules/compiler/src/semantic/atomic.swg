#global internal
#global namespace Semantic

using Core

// Reads or changes an integer in memory in one access.
//
// Except for a load and a store, the result has the type of the first number, which can be the one of a
// strict alias.
func lowerAtomic(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let builder = ref body.builder
    let types   = ref body.program.types
    let address = values[0]
    let pointer = deref body.typeOf(address.type)
    let type    = types.plainOf(pointer.element)
    if not isMemory(body, address, true) or not TypeTable.isInteger(types.kindOf(type))
    {
        return rejectArgument(body, address, node)
    }

    markAddress(body, address, 0, list[0], node)
    var numbers: [2] Operand
    for i in values.count - 1
    {
        // A strict alias of the type of the integer is one of its values.
        numbers[i] = values[i + 1]
        if types.plainOf(numbers[i].type) == type and numbers[i].isValue()
        {
            continue
        }

        numbers[i] = convert(body, numbers[i], type, list[i + 1])
        if numbers[i].isError()
        {
            return Operand.error()
        }
    }

    let place  = body.scalar(address)
    let width  = body.irType(type)
    let first  = values.count > 1 ? body.scalar(numbers[0]) : NoValue
    let result = values.count > 1 ? numbers[0].type : type
    switch kind
    {
    case .AtomicGet:
        return Operand.value(type, builder.compute(.AtomicLoad, width, place))

    case .AtomicAdd:
        return Operand.value(result, builder.compute(.AtomicAdd, width, place, first))

    case .AtomicAnd:
        return Operand.value(result, builder.compute(.AtomicAnd, width, place, first))

    case .AtomicOr:
        return Operand.value(result, builder.compute(.AtomicOr, width, place, first))

    case .AtomicXor:
        return Operand.value(result, builder.compute(.AtomicXor, width, place, first))

    case .AtomicXchg:
        let old = builder.compute(.AtomicExchange, width, place, first)
        markStore(body, type)
        return Operand.value(result, old)

    case .AtomicCmpXchg:
        let next = body.scalar(numbers[1])
        let old  = builder.compute(.AtomicCompare, width, place, next, first)
        markStore(body, type)
        return Operand.value(result, old)

    default:
        builder.emit({op: .AtomicStore, type: width, dst: NoValue, a: place, b: first})
        markStore(body, type)
        return Operand.nothing()
    }
}

// Tells the analysis of the views when the store just written puts a number of type `type` in its place.
private func markStore(body: *Body, type: TypeId)
{
    if isNumber(body.program, type)
    {
        body.builder.markNumberStore()
    }
}
