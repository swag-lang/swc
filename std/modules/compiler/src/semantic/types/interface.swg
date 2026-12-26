#global internal
#global namespace Semantic

using Core, Swag

// Holds one `impl Interface for Struct`.
struct Implementation
{
    owner:   SymbolId     // Struct
    goal:    TypeId       // Interface
    symbol:  SymbolId     // Scope that holds its functions
    next:    u32          // Next implementation of the same struct plus one, or zero
    isWrong: bool         // Something it lacks was reported
}

// Holds every implementation of a program.
//
// The value of an interface is the address of an object, then that of a table of the module data. This table
// holds the address of the description of the struct, then that of each method in the order of the interface.
struct InterfaceTable
{
    items:  Array!{Implementation}     // Implementations, in the order they were met
    pairs:  HashTable!{u64, u32}       // Place of the one of a struct and an interface plus one
    firsts: HashTable!{u32, u32}       // Place of the last one of each struct plus one
    tables: HashTable!{u64, u64}       // Offset of the table of a struct for an interface
}

impl InterfaceTable
{
    // Forgets every implementation.
    mtd clear()
    {
        .items.clear()
        .pairs.clear()
        .firsts.clear()
        .tables.clear()
    }
}

// Tells how a value of a struct gives an object that implements an interface.
struct Implementer
{
    type:      TypeId     // Struct that implements it, or `Invalid`
    offset:    u64        // Where the struct holds it, or the pointer to it
    isPointer: bool       // It holds a pointer
}

// Number of levels of `using` a conversion looks at, and those that a search at run time does.
const DirectLevels = 1_u32
const AllLevels    = 8_u32

private func pairKey(owner: SymbolId, goal: TypeId)->u64 => cast(u64, owner) << 32 | goal

// ------------------------------------------------------------------------------------------------
// Declarations

// Collects an interface. Its methods follow each other in the functions of the program.
func collectInterface(program: *Program, item: Symbol, before: NodeId, traits: Traits)
{
    let tree  = program.treeOf(item.unit)
    var added = item
    added.kind  = .Interface
    added.token = tree.child(item.node, Slot.InterfaceDecl.Name)
    added.name  = program.nameOf(item.unit, added.token)
    if tree.child(item.node, Slot.InterfaceDecl.GenericParams) != 0 or
       tree.child(item.node, Slot.InterfaceDecl.Constraints) != 0
    {
        program.report(item.unit, .SemaErrNotSupported, item.node, {"what", "a generic interface"})
        return
    }

    let id   = declareUnique(program, added)
    let type = program.types.addInterface(added.name, id)
    program.symbols[id].type = type
    let content = tree.child(item.node, Slot.InterfaceDecl.Body)
    if content == 0
    {
        return
    }

    let index = cast(u32, program.types.interfaces.count - 1)
    let first = cast(u32, program.functions.count)
    let list  = tree.childList(content, Slot.AggregateBody.Children)
    for child in list where tree.kindOf(child) == .CompilerIf
    {
        program.report(item.unit, .SemaErrNotSupported, child, {"what", "a condition in an interface"})
        return
    }

    collectAll(program, item.unit, id, list, before, traits)
    let last = cast(u32, program.functions.count)
    for i in first until last
    {
        program.function(i).slot = i - first + 1
        if program.function(i).generic != 0
        {
            program.report(item.unit, .SemaErrNotSupported, program.function(i).node, {"what", "a generic method of an interface"})
        }
    }

    program.types.interfaces[index].firstMethod = first
    program.types.interfaces[index].methodCount = last - first
}

// Checks that an implementation is that of an interface.
func isInterfaceNamed(body: *Body, node: NodeId)->bool
{
    let program = body.program
    let found   = evaluate(body, node)
    if found.isError()
    {
        return false
    }

    if found.kind == .Scope
    {
        let name = program.names.get(program.symbols[found.first].name)
        body.report(.SemaErrImplNotInterface, node, {"sym", name}, {"a-sym-fam", "a namespace"})
        return false
    }

    let type = resolveType(body, node)
    let kind = program.types.kindOf(type)
    if type == Native.Invalid or kind == .Interface
    {
        return type != Native.Invalid
    }

    let family = kind == .Struct ? "a struct" : kind == .Enum ? "an enum" : "a type"
    body.report(.SemaErrImplNotInterface, node, {"sym", program.typeName(type)}, {"a-sym-fam", family})
    return false
}

// Returns whether the constraints of its methods let a struct have an interface, with a report otherwise.
func isAllowed(body: *Body, type, goal: TypeId, node: NodeId)->bool
{
    let program = body.program
    let place   = program.interfaces.items[implementationFor(program, type, goal) - 1].symbol
    let shape   = program.types.interfaceOf(goal).symbol
    let count   = program.constrainedIn.contains(place) ? program.constrained.count : 0_u64
    for i in count
    {
        let index = program.constrained[i]
        let info  = deref program.function(index)
        if info.container != place or
           info.generic != 0 or
           program.find(shape, program.symbols[info.symbol].name) == 0
        {
            continue
        }

        resolveSignature(program, index)
        if not acceptsConstraints(body, index, node)
        {
            return false
        }

        if hasConditions(program, index)
        {
            let name = program.names.get(program.symbols[info.symbol].name)
            body.report(.SemaErrFunctionConditionUse, node, {"sym", name}, {"what", "a call through its interface"})
            return false
        }
    }

    return true
}

// Returns whether a value of type `type`, or what a pointer of this type points at, gives an interface.
func implementsNow(body: *Body, type, goal: TypeId, node: NodeId)->bool
{
    let program = body.program
    let record  = deref program.types.get(type)
    let isLink  = record.kind == .Pointer and record.strict == 0 and not (record.flags & (TypeFlags.Const | .Maybe))
    let found   = implementerOf(program, isLink ? record.element : type, goal, DirectLevels)
    if found.type == Native.Invalid
    {
        return false
    }

    let tried  = beginAttempt(program)
    let result = isAllowed(body, found.type, goal, node)
    endAttempt(program, tried)
    return result
}

// Adds an implementation of an interface to a struct, and returns the scope of its functions, or zero after
// an error.
func addInterfaceImpl(program: *Program, owner: SymbolId, item: Postponed)->SymbolId
{
    let tree = program.treeOf(item.unit)
    let node = tree.child(item.node, Slot.Impl.Name)
    var body = Body.forConstants(program, item.unit, item.parent)
    if not isInterfaceNamed(ref body, node)
    {
        return 0
    }

    let goal  = program.types.plainOf(resolveType(ref body, node))
    let table = ref program.interfaces
    let key   = pairKey(owner, goal)
    let known = table.pairs.tryFind(key)
    let token = tree.node(item.node).token
    if known != null
    {
        let what  = program.names.get(program.symbols[owner].name)
        let other = program.symbols[table.items[known.value - 1].symbol]
        program.reportToken(item.unit, .SemaErrInterfaceAlreadyImplemented, token, {"sym", program.typeName(goal)}, {"what", what})
        if other.unit == item.unit
        {
            program.reportToken(item.unit, .SemaNoteOtherImplementation, other.token)
        }

        return 0
    }

    // Who sees the interface and the struct sees each implementation of the one for the other: it is in one of their two modules.
    let shape  = program.types.interfaceOf(goal).symbol
    let module = program.units[item.unit].module
    if program.units[program.symbols[shape].unit].module != module and program.units[program.symbols[owner].unit].module != module
    {
        let what = program.names.get(program.symbols[owner].name)
        program.reportToken(item.unit, .SemaErrImplOutsideModules, token, {"sym", program.typeName(goal)}, {"what", what})
        return 0
    }

    // No name of the program reaches this scope by itself: it would hide the interface.
    let id = cast(u32, program.symbols.count)
    program.symbols.add(Symbol{
        kind: .Implementation,
        name: program.symbols[program.types.interfaceOf(goal).symbol].name,
        parent: owner,
        unit: item.unit,
        node: item.node,
        token: token,
        isPublic: true,
        type: program.symbols[owner].type})
    let first = table.firsts.tryFind(owner)
    table.items.add(Implementation{owner: owner, goal: goal, symbol: id, next: first == null ? 0_u32 : first.value})
    table.pairs.add(key, cast(u32, table.items.count))
    if first == null
    {
        table.firsts.add(owner, cast(u32, table.items.count))
    }
    else
    {
        first.value = cast(u32, table.items.count)
    }

    return id
}

// Returns the struct whose values start those that implement an interface, or `Invalid`.
func interfaceBase(program: *Program, type: TypeId)->TypeId
{
    let index  = program.types.get(type).index
    let layout = deref ref program.types.interfaces[index]
    if layout.state != .Waiting
    {
        return layout.base
    }

    program.types.interfaces[index].state = .Running
    let symbol = deref ref program.symbols[layout.symbol]
    let node   = program.treeOf(symbol.unit).child(symbol.node, Slot.InterfaceDecl.Base)
    var base   = Native.Invalid
    if node != 0
    {
        var body = Body.forConstants(program, symbol.unit, symbol.parent)
        base = resolveType(ref body, node)
        if base != Native.Invalid and program.types.kindOf(base) != .Struct
        {
            program.report(symbol.unit, .SemaErrInterfaceBaseNotStruct, node, {"sym", program.names.get(symbol.name)}, {"type", program.typeName(base)})
            base = Native.Invalid
        }
    }

    program.types.interfaces[index].base  = base
    program.types.interfaces[index].state = .Done
    return base
}

// Checks that a struct starts with what the interface it implements needs.
func checkImplementation(program: *Program, id: SymbolId)
{
    for ref item in program.interfaces.items where item.symbol == id
    {
        let known = deref item
        let base  = interfaceBase(program, known.goal)
        let type  = program.symbols[known.owner].type
        completeType(program, type)
        var offset = 0_u64
        if base == Native.Invalid or base == type or findBase(program, type, base, ref offset) and offset == 0
        {
            return
        }

        let name = program.typeName(known.goal)
        program.reportToken(program.symbols[id].unit, .SemaErrInterfaceBaseNotEmbedded, program.symbols[id].token, {"sym", name}, {"requested-type", program.typeName(base)}, {"type", program.typeName(type)})
        return
    }
}

// ------------------------------------------------------------------------------------------------
// Names

// Returns the implementation a struct declares for an interface of this name, or zero.
private func implementationNamed(program: *const Program, owner: SymbolId, name: NameId)->SymbolId
{
    let first = program.interfaces.firsts.tryFind(owner)
    var next  = first == null ? 0_u32 : first.value
    while next != 0
    {
        let item = ref program.interfaces.items[next - 1]
        if program.symbols[item.symbol].name == name
        {
            return item.symbol
        }

        next = item.next
    }

    return 0
}

// Returns the operand of `value.Interface` or of `Struct.Interface`, or `Nothing`.
//
// A value is kept in [[Body.qualified]] for the method that follows.
func implementationOf(body: *Body, subject: Operand, name: NameId)->Operand
{
    let program = body.program
    body.qualified = {}
    if body.kindOf(subject.type) != .Struct
    {
        return Operand.nothing()
    }

    let layout = deref program.types.structOf(subject.type)
    let id     = implementationNamed(program, layout.symbol, name)
    if id != 0
    {
        body.qualified = subject.kind == .Type ? Operand{} : subject
        return {kind: .Scope, first: id}
    }

    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.isUsing and program.types.kindOf(field.type) == .Struct
        {
            let inner = subject.kind == .Type ? Operand.typeName(field.type) : readLate(body, placeOfField(body, subject, ref field), 0)
            let found = implementationOf(body, inner, name)
            if found.kind != .Nothing
            {
                return found
            }
        }
    }

    return Operand.nothing()
}

// Returns whether a struct or what it lends implements an interface of this name.
func hasImplementation(program: *const Program, type: TypeId, name: NameId)->bool
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    return implementationNamed(program, program.types.structOf(type).symbol, name) != 0
}

// Returns the implementation of the type `owner` that holds the code, or zero.
private func innerScope(body: *const Body, owner: SymbolId)->SymbolId
{
    let symbols = ref body.program.symbols
    var place   = body.parent
    while place != 0
    {
        if symbols[place].kind == .Implementation
        {
            return symbols[place].parent == owner ? place : 0
        }

        place = symbols[place].parent
    }

    return 0
}

// Returns the operand of a member of an interface: one of its methods, or what its base has.
func memberOfInterface(body: *Body, subject: Operand, node, access: NodeId)->Operand
{
    let program = body.program
    let name    = body.nameOf(node)
    if program.types.allowsNull(subject.type) and not (subject.flags & .Checked)
    {
        let isMember = body.tree().kindOf(access) == .MemberAccessExpr
        return body.reject(.SemaErrNullableMemberAccess, isMember ? body.tree().slot(access, 0) : node, {"type", program.typeName(subject.type)})
    }

    let found = findVisible(program, body.unit, program.types.interfaceOf(subject.type).symbol, name)
    if found != 0
    {
        return symbolOperand(body, found, node)
    }

    let base = interfaceBase(program, subject.type)
    if base != Native.Invalid
    {
        return memberOf(body, baseOfInterface(body, subject), node)
    }

    return body.reject(.SemaErrUnknownSymbol, node, {"what", "interface"}, {"type", program.typeName(subject.type)}, {"sym", program.names.get(name)})
}

// Returns the interface that an implementation gives to its struct.
func goalOf(program: *const Program, symbol: SymbolId)->TypeId
{
    for ref item in program.interfaces.items where item.symbol == symbol
    {
        return item.goal
    }

    return Native.Invalid
}

// Returns the first declaration of a name in a type. The code of an implementation sees its own first.
func findOwned(body: *Body, owner: SymbolId, name: NameId)->SymbolId
{
    let inner = innerScope(body, owner)
    let found = inner == 0 ? 0 : findVisible(body.program, body.unit, inner, name)
    let own   = found != 0 ? found : findVisible(body.program, body.unit, owner, name)
    return own != 0 ? own : findNested(body, owner, name)
}

// Returns a method of a type that the functions around the code declare, or zero.
private func findNested(body: *Body, owner: SymbolId, name: NameId)->SymbolId
{
    let program = body.program
    var place   = body.parent
    while program.symbols[place].kind == .Block
    {
        let found = program.find(place, name)
        if found != 0 and program.symbols[found].kind == .Function
        {
            let info = program.function(program.symbols[found].index)
            if info.isMethod and
               program.types.kindOf(info.receiver) == .Struct and
               program.types.structOf(info.receiver).symbol == owner
            {
                return found
            }
        }

        place = program.symbols[place].parent
    }

    return 0
}

// Returns the operand of what [[findOwned]] finds, with the overloads that the type declares by itself.
func ownedOperand(body: *Body, owner, found: SymbolId, name: NameId, node: NodeId)->Operand
{
    var result = symbolOperand(body, found, node)
    if result.kind == .Functions and body.program.symbols[found].parent != owner
    {
        result.second = findVisible(body.program, body.unit, owner, name)
    }

    return result
}

// ------------------------------------------------------------------------------------------------
// Tables

// Finds the object of a struct that implements an interface.
func implementerOf(program: *const Program, type, goal: TypeId, levels: u32)->Implementer
{
    let types = ref program.types
    let plain = types.plainOf(type)
    if types.kindOf(plain) != .Struct
    {
        return {}
    }

    let layout = types.structOf(plain)
    if program.interfaces.pairs.contains(pairKey(layout.symbol, goal))
    {
        return {type: plain}
    }

    if levels == 0
    {
        return {}
    }

    for i in layout.fieldCount
    {
        let field = ref types.fields[layout.firstField + i]
        if not field.isUsing
        {
            continue
        }

        let record    = types.get(field.type)
        let isPointer = record.kind == .Pointer and not (record.flags & .Maybe)
        var found     = implementerOf(program, isPointer ? record.element : field.type, goal, isPointer ? 0 : levels - 1)
        if found.type != Native.Invalid and not (isPointer and found.isPointer)
        {
            found.offset    += field.offset
            found.isPointer = found.isPointer or isPointer
            return found
        }
    }

    return {}
}

func implementationFor(program: *const Program, type, goal: TypeId)->u32
{
    let known = program.interfaces.pairs.tryFind(pairKey(program.types.structOf(type).symbol, goal))
    return known == null ? 0_u32 : known.value
}

// Returns whether a method takes the same arguments as the one of an interface, receivers aside.
private func takesSame(program: *const Program, method, other: u32)->bool
{
    let left  = program.paramsOf(method)
    let right = program.paramsOf(other)
    if left.count != right.count or right.count == 0 or not right[0].isMe
    {
        return false
    }

    for i in 1 until left.count
    {
        if left[i].type != right[i].type or left[i].isMove != right[i].isMove
        {
            return false
        }
    }

    return true
}

// Returns whether a method can be called as the one of an interface.
private func answersSame(program: *Program, method, other: u32)->bool
{
    var body   = Body.forConstants(program, program.function(method).unit, program.function(method).container)
    let first  = returnTypeOf(ref body, method, program.function(method).node)
    let second = returnTypeOf(ref body, other, program.function(other).node)

    // One that never fails does what is asked of one that can.
    return first == second and (program.function(method).isFallible or not program.function(other).isFallible)
}

private func reportSignature(program: *Program, method, other: u32)
{
    let known = deref program.function(method)
    let info  = deref program.function(other)
    let token = program.symbols[info.symbol].token
    let name  = program.names.get(program.symbols[known.symbol].name)
    let owner = program.names.get(program.symbols[known.container].name)
    program.reportToken(info.unit, .SemaErrImplMethodSignatureMismatch, token, {"sym", name}, {"value", owner})
    noteMethod(program, method, info.unit)
}

private func noteMethod(program: *Program, method, unit: u32)
{
    let info = deref program.function(method)
    if info.unit == unit
    {
        let symbol = deref ref program.symbols[info.symbol]
        program.reportToken(unit, .SemaNoteInterfaceMethodDeclaredHere, symbol.token, {"sym", program.names.get(symbol.name)})
    }
}

// Checks that a method marked `impl` is one of its interface.
func checkImplMethod(program: *Program, index: u32)
{
    let info  = deref program.function(index)
    let place = deref ref program.symbols[info.container]
    if place.kind != .Implementation or program.treeOf(info.unit).node(info.node).flags & NodeFlag.FuncImpl == 0
    {
        return
    }

    if interfaceMethod(program, index) != NoValue
    {
        return
    }

    let goal  = goalOf(program, info.container)
    let name  = program.symbols[info.symbol].name
    let first = program.find(program.types.interfaceOf(goal).symbol, name)
    if first == 0 or program.symbols[first].kind != .Function
    {
        let text = program.names.get(name)
        program.reportToken(info.unit, .SemaErrImplMethodNotInInterface, program.symbols[info.symbol].token, {"sym", text}, {"value", program.names.get(place.name)})
        return
    }

    reportSignature(program, program.symbols[first].index, index)
}

// Returns the method of an interface that one of an implementation answers, or `NoValue`.
func interfaceMethod(program: *Program, index: u32)->u32
{
    let info  = deref program.function(index)
    let goal  = goalOf(program, info.container)
    let first = program.find(program.types.interfaceOf(goal).symbol, program.symbols[info.symbol].name)
    var next  = first != 0 and program.symbols[first].kind == .Function ? first : 0_u32
    while next != 0
    {
        let method = program.symbols[next].index
        next = program.symbols[next].next
        resolveSignature(program, method)
        if takesSame(program, method, index) and answersSame(program, method, index)
        {
            return method
        }
    }

    return NoValue
}

// Returns the method of an interface that one of an implementation answers, when the program already knows both, or `NoValue`.
//
// It leaves the program as it is: what nothing asked for before stays unread.
func knownInterfaceMethod(program: *const Program, index: u32)->u32
{
    let info = ref program.functions[index]
    if info.signatureState != .Done or not isReturnKnown(info)
    {
        return NoValue
    }

    let goal = goalOf(program, info.container)
    let name = program.symbols[info.symbol].name
    var next = program.find(program.types.interfaceOf(goal).symbol, name)
    if next == 0 or program.symbols[next].kind != .Function
    {
        return NoValue
    }

    while next != 0
    {
        let method = program.symbols[next].index
        let known  = ref program.functions[method]
        next = program.symbols[next].next
        if known.signatureState == .Done and
           isReturnKnown(known) and
           takesSame(program, method, index) and
           known.returnType == info.returnType and
           (known.isFallible or not info.isFallible)
        {
            return method
        }
    }

    return NoValue
}

// Returns whether the type of what a function returns is known, which a body can tell later.
private func isReturnKnown(info: *const FunctionInfo)->bool => not info.isInferred or info.returnType != Native.Invalid

// Returns the first struct lent at the start of another that implements an interface, or `Invalid`.
private func startOf(program: *Program, type, goal: TypeId)->TypeId
{
    completeType(program, type)
    let layout = deref program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if not field.isUsing or field.offset != 0 or program.types.kindOf(field.type) != .Struct
        {
            continue
        }

        let found = implementationFor(program, field.type, goal) != 0 ? field.type : startOf(program, field.type, goal)
        if found != Native.Invalid
        {
            return found
        }
    }

    return Native.Invalid
}

// Returns the function that a struct gives for a method of an interface, or `NoValue`.
private func methodFor(program: *Program, type, goal: TypeId, method: u32, isWrong: *bool)->u32
{
    let place = program.interfaces.items[implementationFor(program, type, goal) - 1].symbol
    let name  = program.symbols[program.function(method).symbol].name
    let first = program.find(place, name)
    var next  = first
    var named = NoValue
    while next != 0
    {
        let item = deref ref program.symbols[next]
        next = item.next
        if item.kind != .Function or program.function(item.index).generic != 0
        {
            continue
        }

        resolveSignature(program, item.index)
        if takesSame(program, method, item.index) and answersSame(program, method, item.index)
        {
            return item.index
        }

        named = named == NoValue ? item.index : named
    }

    if named != NoValue
    {
        // One marked `impl` was reported by itself.
        deref isWrong = true
        let info = deref program.function(named)
        if program.treeOf(info.unit).node(info.node).flags & NodeFlag.FuncImpl == 0
        {
            reportSignature(program, method, named)
        }

        return NoValue
    }

    // What starts the struct can implement it, then the interface itself.
    let start = startOf(program, type, goal)
    if start != Native.Invalid
    {
        return methodFor(program, start, goal, method, isWrong)
    }

    return program.function(method).kind == .Prototype ? NoValue : method
}

// Returns the offset of the table of a struct that implements an interface, or zero after an error.
//
// With `isQuiet`, a table that cannot be made is only left out.
func tableOf(program: *Program, type, goal: TypeId, isQuiet = false)->u64
{
    let key   = pairKey(type, goal)
    let known = program.interfaces.tables.tryFind(key)
    if known != null
    {
        return known.value
    }

    let place = implementationFor(program, type, goal)
    if program.interfaces.items[place - 1].isWrong
    {
        return 0
    }

    let layout  = deref program.types.interfaceOf(goal)
    let symbol  = deref ref program.symbols[program.interfaces.items[place - 1].symbol]
    var isWrong = false
    var found: Array!{u32}
    let tried   = isQuiet ? beginAttempt(program) : 0_u32
    for i in layout.firstMethod until layout.firstMethod + layout.methodCount
    {
        resolveSignature(program, i)
        let method = methodFor(program, type, goal, i, ref isWrong)
        found.add(method)
        if method != NoValue and
           program.rareOf(ref program.function(method).attributes).danger != 0 and
           program.rareOf(ref program.function(i).attributes).danger == 0
        {
            // A call through the interface would not say it.
            isWrong = true
            let info = deref program.function(method)
            let name = deref ref program.symbols[info.symbol]
            program.reportToken(info.unit, .SemaErrNeedsTrustPlace, name.token, {"sym", program.names.get(name.name)}, {"value", program.typeName(goal)})
            noteMethod(program, i, info.unit)
            continue
        }

        if method != NoValue or isWrong
        {
            continue
        }

        isWrong = true
        let name = program.names.get(program.symbols[program.function(i).symbol].name)
        program.reportToken(symbol.unit, .SemaErrInterfaceMethodNotImplemented, symbol.token, {"what", program.typeName(type)}, {"sym", name}, {"value", program.typeName(goal)})
        noteMethod(program, i, symbol.unit)
    }

    if isQuiet
    {
        endAttempt(program, tried)
    }

    if isWrong
    {
        program.interfaces.items[place - 1].isWrong = program.quiet == 0 and not isQuiet
        return 0
    }

    let offset = program.addData((found.count + 1) * 8, 8)
    program.interfaces.tables.add(key, offset)
    program.relocate(offset, describe(program, type))
    for method, i in found
    {
        program.relocate(offset + (i + 1) * 8, targetOf(program, method), true)
    }

    return offset
}

// Returns the interfaces that a struct implements by itself, in the order of their names.
func implementedBy(program: *const Program, symbol: SymbolId)->Array!{TypeId}
{
    var result: Array!{TypeId}
    var names:  Array!{String}
    let first = program.interfaces.firsts.tryFind(symbol)
    var next  = first == null ? 0_u32 : first.value
    while next != 0
    {
        let item  = ref program.interfaces.items[next - 1]
        let name  = scopedName(program, program.types.interfaceOf(item.goal).symbol)
        var place = 0_u64
        while place < names.count and names[place] < name
        {
            place += 1
        }

        names.insertAt(place, name)
        result.insertAt(place, item.goal)
        next = item.next
    }

    return result
}

// ------------------------------------------------------------------------------------------------
// Conversions

// Returns whether no method of an interface can write its receiver.
private func onlyReads(program: *const Program, goal: TypeId)->bool
{
    let layout = program.types.interfaceOf(goal)
    for i in layout.firstMethod until layout.firstMethod + layout.methodCount
    {
        let info = ref program.functions[i]
        if program.treeOf(info.unit).node(info.node).flags & NodeFlag.FuncConst == 0
        {
            return false
        }
    }

    return true
}

// Decides how a value becomes an interface. A field of a receiver that is only read becomes one whose methods all
// promise to read it.
func planToInterface(program: *const Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let types  = ref program.types
    let source = types.get(value.type)
    let result = types.get(target)
    let goal   = types.interfaceOf(target).type
    if source.kind == .Interface
    {
        let isKept = source.index == result.index
        if not isKept
        {
            return {.Fail, .SemaErrCannotCast}
        }

        let isConst = source.flags & .Const and not (result.flags & .Const) and not context.unconst
        return isConst ? {.Fail, .SemaErrCannotCastConst} : {.Retype, .SemaErrCannotCast}
    }

    let isPointer = source.kind == .Pointer
    let owner     = isPointer ? source.element : value.type
    if types.kindOf(owner) != .Struct
    {
        return {.Fail, isPointer ? .SemaErrCannotCast : .SemaErrCannotCastToInterface}
    }

    if implementerOf(program, owner, goal, DirectLevels).type == Native.Invalid
    {
        return {.Fail, .SemaErrCannotCastToInterface}
    }

    if isPointer and
       types.allowsNull(value.type) and
       not types.allowsNull(target) and
       not (value.flags & .Checked)
    {
        return {.Fail, .SemaErrCannotCast}
    }

    // The cast that is written does not take a `let`.
    if not isPointer and
       value.flags & .Let and
       context.role == .Explicit and
       not (result.flags & .Const)
    {
        return {.Fail, .SemaErrCannotCastConst}
    }

    const Writable = OperandFlags.Mutable | .Parameter | .Temporary
    let isHidden = isPointer ? source.flags & .Const != .Zero : value.flags & Writable == .Zero
    let isKept   = result.flags & .Const != .Zero or
                   context.unconst or
                   value.kind == .Place and
                   value.flags & .Dotted and
                   onlyReads(program, goal)
    return isHidden and not isKept ? {.Fail, .SemaErrCannotCastConst} : {.ToInterface, .SemaErrCannotCast}
}

// Makes an interface from a struct, or from a pointer to one.
func makeInterfaceOf(body: *Body, value: Operand, target: TypeId, node: NodeId)->Operand
{
    let program   = body.program
    let builder   = ref body.builder
    let isPointer = body.kindOf(value.type) == .Pointer
    let owner     = isPointer ? body.typeOf(value.type).element : value.type
    let goal      = program.types.interfaceOf(target).type
    completeType(program, owner)
    let found = implementerOf(program, owner, goal, DirectLevels)
    let table = isAllowed(body, found.type, goal, node) ? tableOf(program, found.type, goal) : 0_u64
    if table == 0
    {
        return Operand.error()
    }

    markRawAllocator(body, goal, node)

    // A method can write in a value that was taken for a constant.
    var held = isPointer or body.isConstant ? value : body.lent(value)
    if not isPointer and held.kind != .Place and held.kind != .Data
    {
        held = body.addStorage(owner)
        body.store(held, value)
    }

    if held.kind == .Data and not found.isPointer
    {
        return Operand.data(target, held.bits + found.offset, table)
    }

    if not isPointer
    {
        keepInFrame(body, held)
    }

    let base    = isPointer ? body.scalar(held) : body.addressOf(held)
    let address = found.isPointer ? builder.load(.I64, base, found.offset) : builder.addressAt(base, found.offset)
    let word    = builder.compute(.GlobalAddress, .I64, imm: table)
    if not isPointer or not program.types.allowsNull(value.type) or value.flags & .Checked
    {
        return Operand.value(target, address, word)
    }

    // A null pointer gives no interface at all.
    let result  = Operand.value(target, address, builder.newValue(.I64))
    let present = builder.addBlock()
    let after   = builder.addBlock()
    let zero    = builder.constant(.I64, 0)
    builder.copyTo(result.second, zero)
    builder.branch(builder.compare(.Ne, .I64, base, zero), present, after)
    builder.begin(present)
    builder.copyTo(result.second, word)
    builder.jump(after)
    builder.begin(after)
    return result
}

// Returns the pointer to the base of an object that an interface refers to.
func baseOfInterface(body: *Body, value: Operand)->Operand
{
    let program = body.program
    let base    = interfaceBase(program, value.type)
    let flags   = body.typeOf(value.type).flags & .Const
    return Operand.value(program.types.pointerTo(base, flags), body.pair(value).first)
}

// Returns the description of the struct that an interface holds a value of, which is null when the interface is.
func describeObject(body: *Body, value: Operand)->IrValue
{
    let builder = ref body.builder
    let table   = body.pair(value).second
    if not body.program.types.allowsNull(value.type) or value.flags & .Checked
    {
        return builder.load(.I64, table)
    }

    let result  = builder.newValue(.I64)
    let present = builder.addBlock()
    let after   = builder.addBlock()
    builder.copyTo(result, table)
    builder.branch(builder.compare(.Ne, .I64, table, builder.constant(.I64, 0)), present, after)
    builder.begin(present)
    builder.copyTo(result, builder.load(.I64, table))
    builder.jump(after)
    builder.begin(after)
    return result
}

// Makes an `any` of the struct that an interface holds a value of.
func boxObject(body: *Body, value: Operand)->Operand
{
    let program = body.program
    let held    = body.detach(value)
    let flags   = body.typeOf(value.type).flags & (TypeFlags.Const | .Maybe)
    var result  = Operand.value(program.types.withFlags(Native.Any, flags), body.pair(held).first)
    result.second = describeObject(body, held)
    result.flags  = value.flags & .Checked
    return result
}

// Evaluates `Swag.makeInterface(address, type, Interface)`.
func lowerMakeInterface(body: *Body, object, type, goal: Operand, list: [..] const u32)->Operand
{
    let program = body.program
    let target  = typeOfInfo(program, goal)
    if target == Native.Invalid or program.types.kindOf(target) != .Interface
    {
        return body.reject(.SemaErrNotType, list[2])
    }

    let info = convert(body, type, infoPointer(program), list[1])
    if info.isError()
    {
        return info
    }

    let record    = deref body.typeOf(object.type)
    let isAddress = record.kind == .Pointer or record.kind == .BlockPointer or record.kind == .Null
    if not isAddress
    {
        return body.reject(.SemaErrExpectedTypeFam, list[0], {"type", program.typeName(object.type)}, {"a-requested-type-fam", "a pointer"})
    }

    let isConst = record.flags & .Const
    let known   = typeOfInfo(program, info)
    if record.kind != .Null and (known == Native.Invalid or program.types.plainOf(record.element) != program.types.plainOf(known))
    {
        markRaw(body, .Type, list[0])
    }

    if known != Native.Invalid and program.types.kindOf(known) == .Struct
    {
        completeType(program, known)
        if implementerOf(program, known, program.types.interfaceOf(target).type, DirectLevels).type == Native.Invalid
        {
            return body.reject(.SemaErrCannotCastToInterface, list[1], {"type", program.typeName(known)}, {"requested-type", program.typeName(target)})
        }

        var held = object
        held.type = program.types.pointerTo(known, isConst)
        return makeInterfaceOf(body, held, program.types.withFlags(target, isConst), list[1])
    }

    let result = program.types.withFlags(target, isConst | .Maybe)
    let place  = body.addStorage(result)
    body.store(place, Operand.constant(result, 0))
    let view     = Operand.value(program.types.blockPointerTo(Native.U64), body.addressOf(place))
    let address  = Operand.value(Native.U64, body.scalar(object))
    let goalInfo = infoOf(program, program.types.interfaceOf(target).type)
    discard callLibrary(body, "findInterface", [address, info, goalInfo, view, Operand.constant(Native.S32, 0)], list[0])
    return body.detach(place)
}
