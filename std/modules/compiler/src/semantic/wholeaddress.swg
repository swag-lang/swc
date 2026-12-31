#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// A field of a union can replace some bytes of an address that another field holds. The bytes that are left are only known
// when the program starts, so neither a constant nor the first value of a global can keep them. A local variable can,
// since the program writes it.

// Refuses bytes of the module data where a part of an address is left, and returns whether they hold none.
func requireWholeAddresses(body: *Body, type: TypeId, offset, size: u64, node: NodeId)->bool
{
    let program = body.program
    let end     = offset + size
    var place   = program.nextAddress(offset - Math.min(offset, 7), end)
    while place < end
    {
        let relocation = unwrap program.relocationAt(place)
        let isCut      = relocation.parts != 0xFF or place < offset or place + 8 > end
        for i in 8_u64 where isCut and relocation.parts >> cast(u32, i) & 1 != 0
        {
            if place + i >= offset and place + i < end
            {
                body.report(.SemaErrExprNotConst, node, {"type", program.typeName(type)})
                return false
            }
        }

        place = program.nextAddress(place + 1, end)
    }

    return true
}

// Returns the value of a constant, or an error when it holds a part of an address, or one that only another module gives.
func wholeConstant(body: *Body, value: Operand, node: NodeId)->Operand
{
    if value.kind != .Data
    {
        return value
    }

    let types = ref body.program.types
    let kind  = types.storageKind(value.type)
    var size  = TypeTable.isAggregate(kind) ? types.sizeOf(value.type) : 0
    if kind == .Slice
    {
        size = value.count * types.sizeOf(types.get(value.type).element)
    }

    let isWhole = requireWholeAddresses(body, value.type, value.bits, size, node)
    let type    = kind == .Slice ? types.get(value.type).element : value.type
    return isWhole and requireKnownDefaults(body, type, value.bits, size, node) ? value : Operand.error()
}
