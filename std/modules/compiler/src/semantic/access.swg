#global internal
#global namespace Semantic

using Core

// Remembers that a source implements a type, which lets its code use what the type hides.
func addImplementation(program: *Program, owner: SymbolId, unit: u32)
{
    program.implementers.add(cast(u64, owner) << 32 | unit, true)
}

// Returns whether the code of `body` can use what the declaration `owner` of a type hides.
//
// The source that declares the type can, and so can those that implement it. An expression belongs
// to the source it is written in, wherever it is expanded. An `impl` in another module opens nothing.
func isInsideType(body: *Body, owner: SymbolId)->bool
{
    let program = body.program
    return program.symbols[owner].unit == body.unit or not isOfOther(body, owner) and isImplementer(program, owner, body.unit)
}

// Returns whether a source holds an `impl` of the declaration `owner` of a type.
func isImplementer(program: *const Program, owner: SymbolId, unit: u32)->bool
{
    return program.implementers.contains(cast(u64, owner) << 32 | unit)
}

// Refuses a member that a type does not have, or that it does not show to the code.
func rejectMember(body: *Body, what: string, type: TypeId, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let text    = program.names.get(name)
    let owner   = body.kindOf(type) == .Struct
                  ? program.types.structOf(type).symbol
                  : body.kindOf(type) == .Enum ? program.types.enumOf(type).symbol : 0_u32
    let hidden = owner == 0 or isOfOther(body, owner) ? 0_u32 : program.find(owner, name)
    if hidden != 0 and program.symbols[hidden].isPrivate and program.symbols[hidden].kind == .Function
    {
        return body.reject(.SemaErrMethodPrivate, node, {"sym", text}, {"type", program.typeName(type)})
    }

    let id   = unknownMemberOf(body, type)
    let near = id == .SemaErrUnknownSymbol ? nearestMember(body, owner, type, name) : ""
    return near.count == 0
           ? body.reject(id, node, {"what", what}, {"type", program.typeName(type)}, {"sym", text})
           : body.reject(id, node, {"what", what}, {"type", program.typeName(type)}, {"sym", text}, {"value", near})
}

// Returns whether a source can use a private declaration of another one, which is a member of a type that both of
// them implement or declare.
func sharesHidden(program: *const Program, unit: u32, id: SymbolId)->bool
{
    let symbol = ref program.symbols[id]
    let owner  = ref program.symbols[symbol.parent]
    let kind   = owner.kind
    if kind != .Struct and kind != .Enum and kind != .Implementation or program.units[unit].module != program.units[symbol.unit].module
    {
        return false
    }

    return owner.unit == unit or program.implementers.contains(cast(u64, symbol.parent) << 32 | unit)
}

// Returns whether the code of `body` can use what the struct `type` hides.
func reachesHidden(body: *Body, type: TypeId)->bool
{
    let owner = body.program.types.structOf(type).symbol
    return owner == 0 or body.receiver == type and not isOfOther(body, owner) or isInsideType(body, owner)
}

// Returns whether the code of `body` can write a field of the struct `type`, where it sees this field.
func canWrite(body: *Body, type: TypeId, field: *const Field)->bool
{
    let isKept = field.isPrivate or field.isReadOnly or body.builder.isStrict and isOfBlock(body, type, field)
    return not isKept or reachesHidden(body, type)
}

// Returns whether strict code leaves a field to the functions of its type: the address of a block without a bound, a number beside it, which can
// tell how much is there, or the interface that can release it. The trusted code of the type believes them. In a union, each field has the bytes
// of the address.
func isOfBlock(body: *Body, type: TypeId, field: *const Field)->bool
{
    let program = body.program
    let types   = ref program.types
    return not body.isTrusted and
           program.units[body.unit].asksStrict and
           findBlock(types, type) != 0 and
           (types.get(type).flags & .Union or holdsNumber(types, field.type))
}

// Refuses the write of a field that the code of `body` cannot write, with `id` when its declaration says so.
func reportKept(body: *Body, id: DiagnosticId, node: NodeId, type: TypeId, field: *const Field)
{
    let program = body.program
    let name    = program.names.get(field.name)
    if not field.isPrivate and not field.isReadOnly and isOfBlock(body, type, field)
    {
        let block = program.names.get(findBlock(ref program.types, type))
        body.report(.StrictErrUntrustedOperation, node, {"sym", name}, {"type", program.typeName(type)}, {"value", block})
    }
    else if id == .SemaErrFieldReadonly
    {
        body.report(id, node, {"sym", name}, {"type", program.typeName(type)})
    }
    else
    {
        body.report(id, node, {"requested-type", program.typeName(type)}, {"value", name})
    }
}

// Returns whether a struct can be taken as it is for another one, and refuses it when the code cannot write each field of this one.
func acceptsFields(body: *Body, source, target: TypeId, node: NodeId)->bool
{
    let types = ref body.program.types
    if types.plainOf(source) == types.plainOf(target) or
       types.kindOf(source) != .Struct or
       types.kindOf(target) != .Struct
    {
        return true
    }

    let layout = types.structOf(target)
    for ref field in rangeOf(ref types.fields, layout.firstField, layout.fieldCount)
    {
        if not canWrite(body, target, field) or isForeign(body, layout, field)
        {
            reportKept(body, .SemaErrStructCastFieldAccess, node, target, field)
            return false
        }
    }

    return true
}

// Returns the name of the first field of a struct that shows a block without a bound, or zero. A union among its fields is a part of it.
func findBlock(types: *const TypeTable, type: TypeId)->NameId
{
    let layout = types.structOf(type)
    for ref field in rangeOf(ref types.fields, layout.firstField, layout.fieldCount)
    {
        var inner = types.plainOf(field.type)
        while types.kindOf(inner) == .Array
        {
            inner = types.plainOf(types.get(inner).element)
        }

        if types.kindOf(inner) == .BlockPointer or
           (types.kindOf(inner) == .Struct or types.kindOf(inner) == .Record) and types.get(inner).flags & .Union and findBlock(types, inner) != 0
        {
            return field.name
        }
    }

    return 0
}

// Returns whether strict code can choose a number, an address of a block or an interface in a value of the type `type`. A struct answers for what it
// hides, and for the numbers beside its own block.
func holdsNumber(types: *const TypeTable, type: TypeId)->bool
{
    let plain = types.plainOf(type)
    let kind  = types.storageKind(plain)
    if kind == .Array
    {
        return holdsNumber(types, types.get(plain).element)
    }

    if kind != .Struct and kind != .Record
    {
        return kind == .BlockPointer or kind == .Interface or TypeTable.isInteger(kind)
    }

    if findBlock(types, plain) != 0
    {
        return false
    }

    let layout = types.structOf(plain)
    for ref field in rangeOf(ref types.fields, layout.firstField, layout.fieldCount) where not field.isPrivate and not field.isReadOnly
    {
        if holdsNumber(types, field.type)
        {
            return true
        }
    }

    return false
}

// ------------------------------------------------------------------------------------------------
// Private names

// Reports a name that only another source of the module can use, and returns whether there is one.
//
// `space` is the only place to look in, or zero for the code of `body`. What a source hides outside of any
// namespace is as if it did not exist.
func reportHidden(body: *Body, node: NodeId, name: NameId, space: SymbolId)->bool
{
    let program = body.program
    var hidden  = space != 0 ? findHidden(body, space, name) : 0_u32
    var around  = space != 0 ? 0_u32 : body.parent
    while hidden == 0 and around != 0
    {
        hidden = around != RootSymbol and not isModuleSpace(program, around) ? findHidden(body, around, name) : 0
        for i in program.usings.count where hidden == 0
        {
            let item = program.usings[i]
            hidden = item.place == around and item.unit == body.unit ? findHidden(body, item.from, name) : 0
        }

        around = around == RootSymbol ? 0 : program.symbols[around].parent
    }

    if hidden == 0
    {
        return false
    }

    let symbol = deref ref program.symbols[hidden]
    let text   = program.names.get(name)
    body.report(.SemaErrSymbolPrivate, node, {"sym", text}, {"value", Path.fileName(program.units[symbol.unit].source.path) orelse ""})
    program.reportToken(symbol.unit, .SemaNotePrivateSymbolDeclaredHere, symbol.token, {"sym", text})
    return true
}

// Returns the declaration of a scope that another source of the same module keeps for itself, or zero.
private func findHidden(body: *const Body, space: SymbolId, name: NameId)->SymbolId
{
    let program = body.program
    var symbol  = program.find(space, name)
    while symbol != 0
    {
        let item = ref program.symbols[symbol]
        if item.isPrivate and
           item.unit != body.unit and
           item.token != NoToken and
           not program.units[item.unit].isOwn and
           program.units[item.unit].module == program.units[body.unit].module
        {
            return symbol
        }

        symbol = item.next
    }

    return 0
}

// Returns whether the declaration of a struct has errors, which leaves its methods without a meaning.
func isBroken(program: *const Program, type: TypeId)->bool
{
    let layout = program.types.structOf(type)
    if layout.state == .Failed
    {
        return true
    }

    let last = Math.min(cast(u64, layout.firstField) + layout.fieldCount, program.types.fields.count)
    for i in layout.firstField until last where program.types.fields[i].type == Native.Invalid
    {
        return true
    }

    return false
}
