#global internal
#global namespace Semantic

using Core

// Instances that can be requested from inside each other.
private const InstanceDepth = 64_u32

// Instances of a whole program.
private const InstanceLimit = 65536_u64

// Requests shown under an error, from the innermost one.
private const ShownRequests = 4

// Holds one parameter between the braces of a generic declaration.
struct GenericParam
{
    name:    NameId      // Name
    token:   TokenId     // Name in the source
    isValue: bool        // Stands for a value, rather than for a type
    type:    NodeId      // Type of the value
    init:    NodeId      // Default, or zero
    shared:  TypeId      // For `T is Bound`, what `T` is in the code that every call shares, or `Invalid`
}

// Holds a generic declaration, which only its instances give code or a layout to.
struct GenericDecl
{
    name:        NameId                // Name
    symbol:      SymbolId              // Declaration of a struct, or zero
    parent:      SymbolId              // Scope that holds it
    unit:        u32                   // Source
    node:        NodeId                // Declaration
    token:       TokenId               // Name in the source
    before:      NodeId                // Node that precedes all of its own
    traits:      Traits                // What the declaration inherits
    receiver:    TypeId                // Type whose `impl` holds a function, or `Invalid`
    constraints: u32                   // Slot of its constraints
    firstParam:  u32                   // First parameter in [[Compiler.Semantic.Program.genericParams]]
    paramCount:  u32                   // Number of parameters
    impls:       Array!{Postponed}     // Implementation blocks of a struct
    instances:   Array!{u32}           // Instances of a struct
}

// Holds a generic declaration with its arguments.
struct GenericInstance
{
    generic:  u32              // Declaration
    place:    SymbolId         // Scope that declares the arguments by the names of the parameters
    type:     TypeId           // The struct
    function: u32              // The function
    firstArg: u32              // First argument in [[Compiler.Semantic.Program.genericArgs]]
    unit:     u32              // Source of the first request
    node:     NodeId           // Expression that made it
    outer:    u32              // Instance around the request plus one, or zero
    depth:    u32              // Number of instances the request is in, itself included
    text:     NameId           // Its arguments, as `T = s32`
    state:    ResolveState     // Whether the constraints of a struct accept the arguments
}

// Holds the arguments of a generic declaration while they are found.
struct Binding
{
    values:  Array!{Operand}     // Value or type for each parameter, or `Nothing`
    nodes:   Array!{NodeId}      // Where it was given, or zero
    loose:   Array!{bool}        // Comes from a literal, which adapts to the others
    sources: Array!{u32}         // Argument of the call it comes from plus one, or zero
}

// Holds what the deduction of generic arguments needs.
private struct Deduction
{
    decl:    u32          // Declaration
    unit:    u32          // Its source
    parent:  SymbolId     // Scope its patterns are read in
    binding: *Binding     // Receives the arguments
    source:  u32          // Argument of the call being matched plus one
    node:    NodeId       // Its expression
    param:   u32          // Parameter in conflict
    left:    Operand      // What it had
    right:   Operand      // What the argument asks for
    isWrong: bool         // There is a conflict
    outer:   NodeId       // What stands before the dot of the type that a pattern names, or zero
}

// Tells what a constraint answers.
private enum Verdict: u8
{
    Satisfied     // It accepts the arguments
    Failed        // It refuses them
    NotBool       // Its value is not a `bool`
    NotConst      // Its value is not known at compile time
    Wrong         // It has an error of its own
}

// Restores what the errors refer to after the code of another declaration was checked.
struct OuterRequest
{
    instance: u32     // Instance being checked plus one, or zero
    quiet:    u32     // Number of attempts under way
}

// ------------------------------------------------------------------------------------------------
// Attempts and instances

// Starts to try something whose errors are not shown. Its result is for [[endAttempt]].
func beginAttempt(program: *Program)->u32
{
    program.quiet += 1
    return program.hushed
}

// Forgets the errors of an attempt.
func endAttempt(program: *Program, hushed: u32)
{
    program.quiet  -= 1
    program.errors -= program.hushed - hushed
    program.hushed = hushed
}

// Makes the next errors belong to the declarations of `scope`, whatever is being tried.
func enterDeclaration(program: *Program, place: SymbolId)->OuterRequest
{
    let result = OuterRequest{program.instance, program.quiet}
    program.instance = instanceOf(program, place)
    program.quiet    = 0
    return result
}

// Goes back to what was being checked before.
func leaveDeclaration(program: *Program, outer: OuterRequest)
{
    program.instance = outer.instance
    program.quiet    = outer.quiet
}

// Returns the innermost instance that holds a scope plus one, or zero.
func instanceOf(program: *const Program, place: SymbolId)->u32
{
    var parent = place
    while parent != 0
    {
        let symbol = ref program.symbols[parent]
        if symbol.kind == .Namespace
        {
            // Nothing but other namespaces holds it, and a source can nest a great many.
            break
        }

        if symbol.index != 0 and (symbol.kind == .Block or symbol.kind == .Struct)
        {
            return symbol.index
        }

        parent = symbol.parent
    }

    return 0
}

// Returns whether an instance is the code of a function whose parameters are erased, checked where it is declared.
private func isOwnShape(program: *const Program, item: *const GenericInstance, decl: *const GenericDecl)->bool
{
    for i in decl.paramCount
    {
        let shared = program.genericParams[decl.firstParam + i].shared
        if shared == Native.Invalid or program.genericArgs[item.firstArg + i].type != shared
        {
            return false
        }
    }

    return decl.paramCount != 0
}

// Adds to an error the requests that lead to the instance it is in.
func noteInstances(program: *Program)
{
    var next = program.instance
    for ShownRequests
    {
        if next == 0
        {
            return
        }

        let item = program.instances[next - 1]
        let decl = ref program.generics[item.generic]
        if isOwnShape(program, ref item, decl)
        {
            next = item.outer
            continue
        }

        let family = decl.symbol != 0 ? "struct" : "function"
        let name   = program.names.get(decl.name)
        program.note(decl.unit, .SemaNoteGenericContext, decl.token, decl.token, {"generic-sym-fam", family}, {"generic-sym", name}, {"generic-values", program.names.get(item.text)})
        var first, last = 0_u32
        program.extentOf(item.unit, item.node, ref first, ref last)
        program.note(item.unit, .SemaNoteGenericRequestedHere, first, last)
        next = item.outer
    }
}

// ------------------------------------------------------------------------------------------------
// Declarations

// Records a generic declaration and returns its place in the table.
func addGeneric(program: *Program, item: Symbol, before: NodeId, traits: Traits, params, constraints: u32)->u32
    where ends program.genericParams
    where ends program.generics
{
    let tree = program.treeOf(item.unit)
    var decl = GenericDecl{
        name: item.name,
        parent: item.parent,
        unit: item.unit,
        node: item.node,
        token: item.token,
        before: before,
        traits: traits,
        constraints: constraints,
        firstParam: cast(u32, program.genericParams.count)}
    for child in tree.listOf(item.node, params)
    {
        var param = GenericParam{token: tree.node(child).token, isValue: tree.kindOf(child) == .GenericParamValue}
        param.name = program.nameOf(item.unit, param.token)
        param.type = tree.slot(child, 0)
        param.init = tree.slot(child, 1)
        if not param.isValue and param.type != 0
        {
            program.hasErased = true
            if tree.kindOf(item.node) != .FunctionDecl
            {
                program.report(item.unit, .SemaErrErasedParamInStruct, child, {"value", program.names.get(param.name)})
                param.type = 0
            }
        }

        for i in decl.firstParam until cast(u32, program.genericParams.count)
        {
            if program.genericParams[i].name == param.name
            {
                program.reportToken(item.unit, .SemaErrAlreadyDefined, param.token, {"tok", program.names.get(param.name)})
            }
        }

        program.genericParams.add(param)
        decl.paramCount += 1
    }

    program.generics.add(#move decl)
    return cast(u32, program.generics.count - 1)
}

// Adds an implementation block to a generic struct, and to the instances it already has.
func addGenericImpl(program: *Program, symbol: SymbolId, item: Postponed)
{
    let index = program.symbols[symbol].index
    let tree  = program.treeOf(item.unit)
    program.generics[index].impls.add(item)
    if tree.child(item.node, Slot.Impl.For) == 0
    {
        // A generic function that needs no value is called on the name of the struct, without arguments.
        for child in tree.childList(item.node, Slot.Impl.Children)
        {
            let isOwn = tree.kindOf(child) == .FunctionDecl and tree.child(child, Slot.FunctionDecl.GenericParams) != 0
            if isOwn and not takesReceiver(tree, child)
            {
                var only: [1] u32
                only[0] = child
                collectAll(program, item.unit, symbol, only, item.before, item.traits)
            }
        }
    }

    for i in program.generics[index].instances.count
    {
        let instance = program.instances[program.generics[index].instances[i]]
        collectInto(program, program.types.structOf(instance.type).symbol, item)
    }
}

// Returns whether a function is called on a value.
private func takesReceiver(tree: *const SyntaxTree, node: NodeId)->bool
{
    if tree.node(node).flags & NodeFlag.FuncMethod
    {
        return true
    }

    let list = tree.child(node, Slot.FunctionDecl.Params)
    if list == 0
    {
        return false
    }

    let params = tree.listOf(list, 0)
    return params.count != 0 and tree.kindOf(params[0]) == .FunctionParamMe
}

private func collectInto(program: *Program, owner: SymbolId, item: Postponed)
{
    var traits = item.traits
    traits.isLazy = true
    addImplementation(program, owner, item.unit)
    let tree  = program.treeOf(item.unit)
    let place = tree.child(item.node, Slot.Impl.For) != 0 ? addInterfaceImpl(program, owner, item) : owner
    if place != 0
    {
        collectAll(program, item.unit, place, tree.childList(item.node, Slot.Impl.Children), item.before, traits)
    }
}

// ------------------------------------------------------------------------------------------------
// Names

// Evaluates `Name!{arguments}` that is not called.
func evaluateSpecialized(body: *Body, node: NodeId)->Operand
{
    return specialize(body, evaluate(body, body.tree().child(node, Slot.GenericArgListExpr.What)), node)
}

// Evaluates `Name!{arguments}` for its type, which a function that is not called has too: `second` tells that it is one.
func typeOfSpecialized(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let what    = body.tree().child(node, Slot.GenericArgListExpr.What)
    let root    = evaluate(body, what)
    if root.kind != .Functions
    {
        return specialize(body, root, node)
    }

    let choices = functionsNamed(body, root.first)
    var symbol  = deref ref program.symbols[choices.isEmpty() ? root.first : choices[0]]
    if choices.count > 1
    {
        return rejectAmbiguous(body, what, symbol.name, choices.toSlice())
    }

    let function = specializeAlone(body, symbol.index, body.tree().childList(node, Slot.GenericArgListExpr.Arguments), node)
    if function == NoValue
    {
        return Operand.error()
    }

    symbol.index = function
    let type = typeOfFunction(body, symbol, node)
    return type == Native.Invalid ? Operand.error() : {kind: .Type, type: type, first: 1, second: 1}
}

// Gives the arguments of the node `node` to the generic struct `root`.
func specialize(body: *Body, root: Operand, node: NodeId)->Operand
{
    let tree = body.tree()
    if root.isError()
    {
        return root
    }

    let symbol = genericStructOf(body.program, root)
    if symbol == 0
    {
        // An instance of a function is not a value: only a call chooses one.
        return root.kind == .Functions
               ? rejectNonValue(body, root, node)
               : body.unsupported(node, "these generic arguments")
    }

    let index   = body.program.symbols[symbol].index
    var binding = openBinding(body.program, index)
    if not bindExplicit(body, index, ref binding, tree.childList(node, Slot.GenericArgListExpr.Arguments), node)
    {
        return Operand.error()
    }

    fillFromContext(body.program, index, ref binding, body.parent, true)
    let type = structInstance(body, index, ref binding, node)
    return type == Native.Invalid ? Operand.error() : Operand.typeName(type)
}

// Returns the generic struct an operand names, by itself or by the instance the code is in, or zero.
private func genericStructOf(program: *const Program, value: Operand)->SymbolId
{
    if value.kind == .Generic
    {
        return value.first
    }

    if value.kind != .Type or program.types.kindOf(value.type) != .Struct
    {
        return 0
    }

    let instance = instanceOfType(program, value.type)
    return instance == 0 ? 0 : program.generics[program.instances[instance - 1].generic].symbol
}

// Returns the instance a struct is plus one, or zero.
private func instanceOfType(program: *const Program, type: TypeId)->u32
{
    let symbol = program.types.structOf(type).symbol
    return program.symbols[symbol].kind == .Struct ? program.symbols[symbol].index : 0_u32
}

// Returns the instance that a generic struct named without arguments stands for.
//
// The generic declarations around the code and the defaults give the arguments.
func bareStruct(body: *Body, symbol: SymbolId, node: NodeId)->TypeId
{
    let program = body.program
    let index   = program.symbols[symbol].index
    let decl    = ref program.generics[index]
    var binding = openBinding(program, index)
    fillFromContext(program, index, ref binding, body.parent, true)
    for i in decl.paramCount
    {
        if binding.values[i].kind == .Nothing and program.genericParams[decl.firstParam + i].init == 0
        {
            body.report(.SemaErrGenericStructNeedsArgs, node, {"sym", program.names.get(decl.name)})
            return Native.Invalid
        }
    }

    return structInstance(body, index, ref binding, node)
}

// Returns whether a type is an instance of `Swag.MovedFunc`, which holds a closure that owns something.
func isMovedFunc(program: *const Program, type: TypeId)->bool
    where never writes
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    let instance = instanceOfType(program, type)
    if instance == 0
    {
        return false
    }

    let symbol = ref program.symbols[program.generics[program.instances[instance - 1].generic].symbol]
    return program.names.get(symbol.name) == "MovedFunc" and program.names.get(program.symbols[symbol.parent].name) == "Swag"
}

// Returns the `Swag.MovedFunc` that holds a closure of a type, or `Invalid` after an error.
func movedFuncOf(body: *Body, closure: TypeId, node: NodeId)->TypeId
{
    let program = body.program
    let space   = program.find(RootSymbol, program.names.intern("Swag"))
    let name    = program.names.intern("MovedFunc")
    var id      = program.find(space, name)
    if id == 0 and loadMissing(program, space, "MovedFunc")
    {
        id = program.find(space, name)
    }

    if id == 0
    {
        discard body.unsupported(node, "a closure that owns something without the runtime")
        return Native.Invalid
    }

    let index   = program.symbols[id].index
    var binding = openBinding(program, index)
    binding.values[0] = Operand{kind: .Type, type: closure}
    binding.nodes[0]  = node
    let type = structInstance(body, index, ref binding, node)
    completeType(program, type)
    return type
}

// Gives the missing arguments of a declaration those of the instances around `place`.
//
// An argument of the same name is preferred, then the next one of the same nature for a struct.
private func fillFromContext(program: *const Program, index: u32, binding: *Binding, place: SymbolId, isStruct: bool)
{
    if not isMissing(binding, program.generics[index].paramCount)
    {
        return
    }

    // The functions come first.
    var functions, structs: Array!{u32}
    var next = instanceOf(program, place)
    while next != 0
    {
        let instance = program.instances[next - 1]
        if program.generics[instance.generic].symbol != 0
        {
            structs.add(next - 1)
        }
        else
        {
            functions.add(next - 1)
        }

        next = instanceOf(program, program.generics[instance.generic].parent)
    }

    for item in functions
    {
        fillFrom(program, index, binding, item, isStruct and structs.isEmpty())
    }

    if not isStruct
    {
        return
    }

    for item in structs
    {
        fillFrom(program, index, binding, item, true)
    }
}

// Returns whether one of the first `count` arguments is not known.
private func isMissing(binding: *const Binding, count: u32)->bool
{
    for i in count where binding.values[i].kind == .Nothing
    {
        return true
    }

    return false
}

private func fillFrom(program: *const Program, index: u32, binding: *Binding, item: u32, acceptsAny: bool)
{
    if not isMissing(binding, program.generics[index].paramCount)
    {
        return
    }

    let instance = program.instances[item]
    let decl     = ref program.generics[index]
    let given    = ref program.generics[instance.generic]
    var isUsed: Array!{bool}
    isUsed.resize(given.paramCount)
    for i in decl.paramCount
    {
        let param = program.genericParams[decl.firstParam + i]
        for j in given.paramCount where binding.values[i].kind == .Nothing and param.init == 0
        {
            let other = program.genericParams[given.firstParam + j]
            if other.name == param.name and other.isValue == param.isValue
            {
                binding.values[i] = program.genericArgs[instance.firstArg + j]
                isUsed[j]         = true
            }
        }
    }

    if not acceptsAny
    {
        return
    }

    // An argument that was already given stands for the parameter it is equal to.
    for i in decl.paramCount where binding.values[i].kind != .Nothing
    {
        for j in given.paramCount where not isUsed[j]
        {
            let value = program.genericArgs[instance.firstArg + j]
            let own   = binding.values[i]
            if own.type == value.type and
               own.kind == value.kind and
               own.bits == value.bits and
               own.count == value.count
            {
                isUsed[j] = true
                break
            }
        }
    }

    for i in decl.paramCount
    {
        let param = program.genericParams[decl.firstParam + i]
        for j in given.paramCount where binding.values[i].kind == .Nothing and param.init == 0 and not isUsed[j]
        {
            if program.genericParams[given.firstParam + j].isValue == param.isValue
            {
                binding.values[i] = program.genericArgs[instance.firstArg + j]
                isUsed[j]         = true
            }
        }
    }
}

private func openBinding(program: *const Program, index: u32)->Binding
{
    var result: Binding
    let count = program.generics[index].paramCount
    result.values.resize(count)
    result.values.fill(Operand.nothing())
    result.nodes.resize(count)
    result.loose.resize(count)
    result.sources.resize(count)
    return result
}

// Evaluates the arguments written between braces. Returns false after an error.
private func bindExplicit(body: *Body, index: u32, binding: *Binding, list: [..] const u32, node: NodeId)->bool
{
    // Those of an alias are the first ones.
    var known = 0_u64
    while known < binding.values.count and binding.values[known].kind != .Nothing
    {
        known += 1
    }

    let program = body.program
    let first   = program.generics[index].firstParam
    let name    = program.names.get(program.generics[index].name)
    var isRight = true
    if known + list.count > binding.values.count and list.count != 0
    {
        let limit = binding.values.count
        let what  = Format.toString("% generic %", limit, limit == 1 ? "argument" : "arguments")
        let given = Format.toString("%", known + list.count)
        if program.generics[index].symbol != 0
        {
            body.report(.SemaErrGenericStructTooManyArgs, list[limit - known], {"sym", name}, {"what", what}, {"value", given})
        }
        else
        {
            let reason = Format.toString("it accepts %, found %", what.toString(), given.toString())
            body.report(.SemaErrGenericFunctionInstantiationFailed, node, {"sym", name}, {"what", reason})
        }

        return false
    }

    for child, i in list
    {
        let place = known + i
        let param = program.genericParams[first + place]
        if body.tree().kindOf(child) == .NamedArgument
        {
            isRight = not body.unsupported(child, "a named generic argument").isError() and isRight
            continue
        }

        binding.nodes[place] = child
        if param.isValue
        {
            var expected = Native.Invalid
            if body.tree().kindOf(child) == .AutoMemberAccessExpr
            {
                var inner = Body.forConstants(program, program.generics[index].unit, program.generics[index].parent)
                expected = resolveType(ref inner, param.type)
            }

            binding.values[place] = evaluateConstant(body, child, expected, 0)
        }
        else
        {
            let type = resolveType(body, child)
            binding.values[place] = type == Native.Invalid ? Operand.error() : Operand.typeName(type)
        }

        isRight = isRight and not binding.values[place].isError()
    }

    return isRight
}

// Gives a generic function the arguments that an alias holds, after those of the alias that this one names.
private func bindAlias(program: *Program, index: u32, binding: *Binding, lender: SymbolId)->bool
{
    if lender == 0
    {
        return true
    }

    let symbol = deref ref program.symbols[lender]
    if not bindAlias(program, index, binding, cast(u32, symbol.value.count))
    {
        return false
    }

    let tree = program.treeOf(symbol.unit)
    let node = genericList(tree, tree.child(symbol.node, Slot.AliasDecl.Target))
    var body = Body.forConstants(program, symbol.unit, symbol.parent)
    if not bindExplicit(ref body, index, binding, tree.childList(node, Slot.GenericArgListExpr.Arguments), node)
    {
        return false
    }

    // They are not in the source of the call.
    binding.nodes.fill(0)
    return true
}

// ------------------------------------------------------------------------------------------------
// Instances

// Returns the instance of a generic struct for the arguments, or `Invalid` after an error.
private func structInstance(body: *Body, index: u32, binding: *Binding, node: NodeId)->TypeId
{
    let program = body.program
    let number  = instantiate(body, index, binding, node)
    if number == 0
    {
        return Native.Invalid
    }

    let instance = program.instances[number - 1]
    let decl     = deref ref program.generics[index]
    if instance.state == .Done
    {
        return instance.type
    }

    if instance.state == .Running
    {
        body.report(.SemaErrCyclicDependency, node, {"sym", program.names.get(decl.name)})
        return Native.Invalid
    }

    if instance.state == .Failed and program.quiet != 0
    {
        body.report(.SemaErrGenericStructWhereFailed, node, {"sym", program.names.get(decl.name)})
        return Native.Invalid
    }

    program.instances[number - 1].state = .Running
    for child in program.treeOf(decl.unit).listOf(decl.node, decl.constraints)
    {
        // Another request with the same arguments is checked again, at its own place.
        let verdict = judge(program, decl, instance.place, NoValue, child)
        if verdict.answer != .Satisfied
        {
            program.instances[number - 1].state = .Failed
            reportConstraint(body, decl, instance.text, verdict, child, node)
            return Native.Invalid
        }
    }

    program.instances[number - 1].state = .Done

    // The struct has the same name in the scope of its arguments, where it stands for itself.
    var item = deref ref program.symbols[decl.symbol]
    item.kind   = .Struct
    item.state  = .Waiting
    item.parent = instance.place
    item.next   = 0
    item.index  = number
    let id = program.declare(item)
    var name: String = program.names.get(decl.name)
    name.append("!{")
    for i in decl.paramCount
    {
        name.append(i != 0 ? ", " : "")
        name.append(argumentText(program, program.genericArgs[instance.firstArg + i]).toString())
    }

    name.append("}")
    let type = addStructType(program, program.names.intern(name.toString()), id)
    program.symbols[id].type = type
    program.instances[number - 1].type = type
    program.generics[index].instances.add(number - 1)

    let outer = enterDeclaration(program, id)
    defer leaveDeclaration(program, outer)
    var traits = decl.traits
    traits.isLazy = true
    collectBody(program, id, traits)
    for i in program.generics[index].impls.count
    {
        let block = program.generics[index].impls[i]
        collectInto(program, id, block)
    }

    flushPostponed(program)
    return type
}

// Settles the arguments of a generic declaration and finds the instance that has them, or adds it.
//
// Returns its place plus one, or zero after an error.
private func instantiate(body: *Body, index: u32, binding: *Binding, node: NodeId)->u32
{
    let program = body.program
    let decl    = deref ref program.generics[index]
    let same    = knownInstance(program, index, binding)
    if same != 0
    {
        return same
    }

    let place = program.declare({kind: .Block, state: .Done, parent: decl.parent, unit: decl.unit})
    var inner = Body.forConstants(program, decl.unit, place)
    var key: String
    appendWord(ref key, index)
    inner.receiver = decl.receiver
    for i in decl.paramCount
    {
        let param  = program.genericParams[decl.firstParam + i]
        let origin = binding.nodes[i] != 0 ? binding.nodes[i] : node
        var value  = binding.values[i]
        if value.kind == .Nothing and param.init == 0
        {
            let name = program.names.get(param.name)
            if decl.symbol != 0
            {
                body.report(.SemaErrGenericStructMissingArg, node, {"sym", program.names.get(decl.name)}, {"value", name})
            }
            else
            {
                body.report(.SemaErrGenericParameterNotDeduced, nameNode(body, node), {"value", name})
            }

            return 0
        }

        if param.isValue
        {
            let type = resolveType(ref inner, param.type)
            if type == Native.Invalid
            {
                return 0
            }

            completeType(program, type)
            value = value.kind == .Nothing
                    ? requireKnown(ref inner, evaluateInitial(ref inner, param.init, type, 0), param.init)
                    : convert(body, value, type, origin)
        }
        else if value.kind == .Nothing
        {
            value = Operand.typeName(resolveType(ref inner, param.init))
        }

        if value.isError() or value.type == Native.Invalid
        {
            return 0
        }

        if not param.isValue and
           param.type != 0 and
           not isBound(body, ref inner, ref decl, decl.firstParam + i, value.type, origin)
        {
            return 0
        }

        appendKey(program, ref key, value)
        binding.values[i] = value
        discard program.declare({
            kind: param.isValue ? .Constant : .Alias,
            state: .Done,
            name: param.name,
            parent: place,
            unit: decl.unit,
            token: param.token,
            type: value.type,
            value: param.isValue ? value : Operand{}})
    }

    let known = program.instanceKeys.tryFind(key)
    if known != null
    {
        return known.value
    }

    let outer = program.instance
    let depth = outer == 0 ? 1_u32 : program.instances[outer - 1].depth + 1
    if depth > InstanceDepth or program.instances.count >= InstanceLimit
    {
        discard body.unsupported(node, "a generic instance that needs so many others")
        return 0
    }

    var text: String
    for ref value, i in binding.values
    {
        text.append(i != 0 ? ", " : "")
        text.append(program.names.get(program.genericParams[decl.firstParam + i].name))
        text.append(" = ")
        text.append(argumentText(program, value).toString())
    }

    let first = cast(u32, program.genericArgs.count)
    program.genericArgs.add(binding.values.toSlice())
    program.instances.add({
        generic: index,
        place: place,
        function: NoValue,
        firstArg: first,
        unit: body.unit,
        node: node,
        outer: outer,
        depth: depth,
        text: program.names.intern(text.toString())})
    let number = cast(u32, program.instances.count)
    program.symbols[place].index = number
    program.instanceKeys.add(#move key, number)
    return number
}

// Checks that the argument of `T is Bound` starts with the bound.
private func isBound(body, inner: *Body, decl: *const GenericDecl, index: u32, type: TypeId, node: NodeId)->bool
{
    let program = body.program
    let param   = program.genericParams[index]
    let bound   = resolveType(inner, param.type)
    if bound == Native.Invalid
    {
        return false
    }

    let name = program.names.get(param.name)
    if program.types.kindOf(bound) != .Struct
    {
        program.report(decl.unit, .SemaErrErasedParamBoundNotStruct, param.type, {"value", name}, {"type", program.typeName(bound)})
        return false
    }

    completeType(program, bound)
    completeType(program, type)
    if program.genericParams[index].shared == Native.Invalid
    {
        let outer = program.declare({kind: .Block, state: .Done, parent: decl.parent, unit: decl.unit})
        let id    = program.declare({kind: .Alias, state: .Done, name: param.name, parent: outer, unit: decl.unit, token: param.token})
        program.erased.add(id)
        program.genericParams[index].shared = program.types.strictOf(bound, id, param.name)
        program.symbols[id].type = program.genericParams[index].shared
    }

    var offset = 0_u64
    let plain  = program.types.plainOf(type)
    if plain == bound or findBase(program, plain, bound, ref offset) and offset == 0
    {
        return true
    }

    let problem: DiagnosticId = program.types.kindOf(plain) == .Struct ? .SemaErrErasedParamNotBound : .SemaErrErasedParamNotStruct
    body.report(problem, node, {"value", name}, {"requested-type", program.typeName(bound)}, {"type", program.typeName(type)})
    return false
}

// Returns the place plus one of the instance that already has these arguments, or zero when it is not known yet.
//
// Most requests ask for one of those, and adding it declares each argument. One whose arguments are written in another
// way, such as a number that still has to be converted, is only found afterwards.
private func knownInstance(program: *const Program, index: u32, binding: *const Binding)->u32
{
    var key: String
    appendWord(ref key, index)
    for ref value in binding.values
    {
        if value.kind == .Nothing or value.kind == .Error
        {
            return 0
        }

        appendKey(program, ref key, value)
    }

    let known = program.instanceKeys.tryFind(key)
    return known ? known.value : 0
}

// Appends to a key what makes a generic argument different from another one.
private func appendKey(program: *const Program, key: *String, value: Operand)
{
    appendWord(key, cast(u64, cast(u8, value.kind)) << 32 | value.type)
    if value.kind != .Data or not TypeTable.isAggregate(program.types.storageKind(value.type))
    {
        appendWord(key, value.first)
        appendWord(key, value.bits)
        appendWord(key, value.count)
        return
    }

    // Two structs of the same content are at different places.
    for i in program.types.sizeOf(value.type)
    {
        let offset = value.bits + i
        key.append(program.module.data[offset])
        if i % 8 == 0
        {
            let relocation = program.relocationAt(offset)
            appendWord(key, relocation == null ? 0 : (relocation.isFunction ? 1_u64 : 2) | cast(u64, relocation.parts) << 8)
            appendWord(key, relocation == null ? 0 : relocation.target)
        }
    }
}

// Appends the bytes of a number to a key.
private func appendWord(key: *String, word: u64)
{
    var bits = word
    key.append(Swag.makeString(cast([*] const u8, ref bits), 8))
}

// Returns a generic argument as a message shows it.
func argumentText(program: *const Program, value: Operand, isFull = false)->String
{
    // The arguments of an instance are often instances: their names would double at each level.
    const Limit = 256_u64
    var text: String
    if value.kind == .Type
    {
        text = isFull ? fullTypeName(program, value.type) : program.typeName(value.type)
    }
    else if value.kind == .Constant
    {
        text = program.constantText(value)
    }
    else if program.types.kindOf(value.type) == .String and value.count <= Limit
    {
        text = Format.toString("\"%\"", program.textOf(value))
    }

    return text.isEmpty() or text.count > Limit ? "..." : text
}

// ------------------------------------------------------------------------------------------------
// Constraints

private struct Judgement
{
    answer: Verdict     // What the constraint answers
    type:   TypeId      // Type of its value, when it is not a `bool`
}

// Evaluates one constraint for the arguments declared in `scope`, and for the parameters of `function`.
private func judge(program: *Program, decl: GenericDecl, place: SymbolId, function: u32, node: NodeId)->Judgement
{
    let tree     = program.treeOf(decl.unit)
    let instance = program.instance
    defer program.instance = instance
    program.instance = instanceOf(program, place)
    var body = Body.forConstants(program, decl.unit, place)
    body.receiver = decl.receiver
    if function != NoValue
    {
        declareParameters(ref body, function)
    }

    var value: Operand
    var origin = node
    if tree.kindOf(node) == .ConstraintExpr
    {
        origin = tree.child(node, Slot.ConstraintExpr.Condition)
        let tried = beginAttempt(program)
        value = evaluate(ref body, origin)
        endAttempt(program, tried)
        if value.isError() and program.lastHushed == .SemaErrExprNotConst
        {
            return {answer: .NotConst}
        }

        value = value.isError() ? evaluate(ref body, origin) : value
    }
    else
    {
        value = evaluateRun(ref body, node, Native.Bool)
    }

    if value.isError()
    {
        return {answer: .Wrong}
    }

    if value.isValue() and program.types.kindOf(value.type) != .Bool
    {
        return {answer: .NotBool, type: settle(ref body, value, origin).type}
    }

    // A value that is not known is a problem of its own.
    let tried = beginAttempt(program)
    value = requireKnown(ref body, value, origin)
    endAttempt(program, tried)
    if value.isError()
    {
        return {answer: .NotConst}
    }

    return {answer: value.bits != 0 ? .Satisfied : .Failed}
}

// Declares the parameters of a function, whose types are known and whose values are not.
private func declareParameters(body: *Body, function: u32)
{
    let program = body.program
    let info    = deref program.function(function)
    for i in info.paramCount
    {
        let param = program.params[info.firstParam + i]
        if param.type == Native.Invalid
        {
            continue
        }

        let place = body.isAggregate(param.type) ? body.addStorage(param.type) : newRegister(body, param.type)
        discard body.declareLocal(param.name, param.token, place)
    }

    body.outerCount = body.locals.count
    body.scopeStart = body.outerCount
}

private func reportConstraint(body: *Body, decl: GenericDecl, text: NameId, verdict: Judgement, constraint, node: NodeId)
{
    let program  = body.program
    let isStruct = decl.symbol != 0
    var id: DiagnosticId
    switch verdict.answer
    {
    case .Satisfied, .Wrong: return
    case .Failed:   id = isStruct ? .SemaErrGenericStructWhereFailed : .SemaErrFunctionWhereFailed
    case .NotBool:  id = isStruct ? .SemaErrGenericStructWhereNotBool : .SemaErrFunctionWhereNotBool
    case .NotConst: id = isStruct ? .SemaErrGenericStructWhereNotConst : .SemaErrFunctionWhereNotConst
    }

    var type: String
    if verdict.answer == .NotBool
    {
        let tree    = program.treeOf(decl.unit)
        let literal = plainLiteral(tree, tree.kindOf(constraint) == .ConstraintExpr ? tree.slot(constraint, 0) : constraint)
        type = literal.count != 0 ? String.from(literal) : program.typeName(verdict.type)
    }

    body.report(id, isStruct ? node : nameNode(body, node), {"sym", program.names.get(decl.name)}, {"type", type})
    if program.quiet != 0 and not program.keepsMessages()
    {
        return
    }

    if text != 0
    {
        program.explain(.SemaNoteGenericInstantiatedWith, {"values", program.names.get(text)})
    }

    let token       = program.treeOf(decl.unit).node(constraint).token
    var first, last = 0_u32
    program.extentOf(decl.unit, constraint, ref first, ref last)
    let tokens = ref program.units[decl.unit].syntax.tokens
    let start  = tokens.items[token].start
    let end    = tokens.items[last].start + tokens.lengthOf(last)
    let source = program.units[decl.unit].source.slice(start, end - start)
    var line: String
    for word in Tokenize.splitAny(source, [' ', '\t', '\r', '\n'])
    {
        line.append(line.length != 0 ? " " : "")
        line.append(word)
    }

    program.note(decl.unit, .SemaNoteGenericWhereDeclaredHere, token, token, {"value", line})
}

// Returns the name in what a call calls.
private func nameNode(body: *Body, node: NodeId)->NodeId
{
    let tree = body.tree()
    var name = node
    while true
    {
        switch tree.kindOf(name)
        {
        case .CallExpr:             name = tree.child(name, Slot.CallExpr.Callee)
        case .GenericArgListExpr:   name = tree.child(name, Slot.GenericArgListExpr.What)
        case .MemberAccessExpr:     name = tree.child(name, Slot.MemberAccessExpr.Name)
        case .AutoMemberAccessExpr: name = tree.child(name, Slot.AutoMemberAccessExpr.Name)
        default:                    return name
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Functions

// Holds what a call gives to a generic function.
struct GenericRequest
{
    node:         NodeId                   // The whole call
    explicit:     maybe [..] const u32     // Arguments between braces, or null
    lender:       SymbolId                 // The alias that gives those before them, or zero
    values:       Array!{Operand}          // Values of the arguments, `Nothing` for those that have no type of their own
    nodes:        Array!{NodeId}           // Their expressions, or zero for the receiver
    order:        Array!{u32}              // Argument of each parameter, or `NoValue`
    hasMe:        bool                     // The first argument is written before the dot
    given:        Operand                  // The only argument when an operator gives it
    sharedValues: Array!{Operand}          // All of the generic arguments, when they are known
}

// Returns the function that a call reaches in `index`, which is another one when it is generic.
//
// Returns `NoValue` when the arguments cannot be deduced or when a constraint refuses them.
func specialize(body: *Body, index: u32, request: *const GenericRequest)->u32
{
    let program = body.program
    let info    = deref program.function(index)
    if info.generic == 0
    {
        return acceptsConstraints(body, index, request.node) ? index : NoValue
    }

    let place   = info.generic - 1
    var binding = openBinding(program, place)
    if request.given.isValue() and binding.values.count == 1
    {
        binding.values[0] = request.given
    }

    if not request.sharedValues.isEmpty()
    {
        binding.values = request.sharedValues
    }
    else if not bindAlias(program, place, ref binding, request.lender) or
            not bindExplicit(body, place, ref binding, request.explicit orelse [], request.node) or
            not deduceAll(body, index, ref binding, request)
    {
        return NoValue
    }

    fillFromContext(program, place, ref binding, body.parent, false)
    let number = instantiate(body, place, ref binding, request.node)
    if number == 0
    {
        return NoValue
    }

    if program.instances[number - 1].function == NoValue
    {
        var added = info
        added.generic        = 0
        added.container      = program.instances[number - 1].place
        added.signatureState = .Waiting
        added.bodyState      = .Waiting
        added.bindings       = number
        added.isLazy         = true
        added.shared         = sharedInstance(body, index, place, binding, request)
        program.instances[number - 1].function = addFunction(program, added)
    }

    let function = program.instances[number - 1].function
    let errors   = program.errors
    resolveSignature(program, function)
    if program.function(function).signatureState == .Failed
    {
        // What is wrong in the signature is told again to the one that asks for it alone.
        if (program.quiet == 0 or program.keepsMessages()) and program.errors == errors
        {
            body.report(.SemaErrGenericFunctionInstantiationFailed, nameNode(body, request.node), {"sym", program.names.get(program.generics[place].name)})
        }

        return NoValue
    }

    return acceptsConstraints(body, function, request.node) ? function : NoValue
}

// Returns the function that generic arguments alone make of `index`, or [[Compiler.NoValue]] after an error.
func specializeAlone(body: *Body, index: u32, arguments: [..] const u32, node: NodeId)->u32
{
    var request = GenericRequest{node: node, explicit: arguments}
    for body.program.function(index).paramCount
    {
        request.order.add(NoValue)
    }

    return specialize(body, index, ref request)
}

// Returns the function that constants make of the generic function `index`, given by their bits.
func specializeWith(program: *Program, index: u32, bits: [..] const u64)->u32
{
    let info    = deref program.function(index)
    let first   = program.generics[info.generic - 1].firstParam
    var body    = Body.forConstants(program, info.unit, info.container)
    var request = GenericRequest{node: info.node}
    for value, i in bits
    {
        request.sharedValues.add(Operand.constant(resolveType(ref body, program.genericParams[first + i].type), value))
    }

    return specialize(ref body, index, ref request)
}

// Checks the code of a function whose generic parameters are all erased, even when nothing calls it.
func checkErased(program: *Program, index: u32)
    where ends program.module.functions
    where ends program.needed
    where ends program.owners
{
    let info = deref program.function(index)
    if not program.hasErased or info.generic == 0
    {
        return
    }

    let decl    = deref ref program.generics[info.generic - 1]
    var body    = Body.forConstants(program, info.unit, info.container)
    var request = GenericRequest{node: info.node}
    for i in decl.paramCount
    {
        let param = program.genericParams[decl.firstParam + i]
        if param.isValue or param.type == 0
        {
            return
        }
    }

    for i in decl.paramCount
    {
        let place = decl.firstParam + i
        let bound = resolveType(ref body, program.genericParams[place].type)
        if bound == Native.Invalid or not isBound(ref body, ref body, ref decl, place, bound, info.node)
        {
            return
        }

        request.sharedValues.add(Operand.typeName(program.genericParams[place].shared))
    }

    let function = specialize(ref body, index, ref request)
    if function != NoValue
    {
        discard targetOf(program, function)
    }
}

// Returns the instance plus one that has the code of one whose parameters are erased, or zero when it has its own.
private func sharedInstance(body: *Body, index, place: u32, binding: Binding, request: *const GenericRequest)->u32
{
    let program = body.program
    let first   = program.generics[place].firstParam
    var values: Array!{Operand}
    var isOther = false
    for i in binding.values.count
    {
        let shared = program.genericParams[first + i].shared
        values.add(shared == Native.Invalid ? binding.values[i] : Operand.typeName(shared))
        isOther = isOther or shared != Native.Invalid and binding.values[i].type != shared
    }

    if not isOther
    {
        return 0
    }

    var other = deref request
    other.sharedValues = #move values
    let function = specialize(body, index, ref other)
    return function == NoValue ? 0 : function + 1
}

// Returns whether the constraints of a function accept it.
func acceptsConstraints(body: *Body, index: u32, node: NodeId)->bool
{
    let program = body.program
    let info    = deref program.function(index)
    if not info.hasConstraints or info.verdict == .Done
    {
        return true
    }

    if info.verdict == .Failed and program.quiet != 0 and not program.keepsMessages()
    {
        return false
    }

    let symbol = deref ref program.symbols[info.symbol]
    let decl   = GenericDecl{
        name: symbol.name,
        unit: info.unit,
        node: info.node,
        token: symbol.token,
        receiver: info.receiver}
    let text = info.bindings != 0 ? program.instances[info.bindings - 1].text : instanceText(program, info.container)
    let tree = program.treeOf(info.unit)
    for child in tree.childList(info.node, Slot.FunctionDecl.Constraints) where tree.kindOf(child) != .ClauseDecl
    {
        let verdict = judge(program, decl, info.container, index, child)
        if verdict.answer == .NotConst and isOnArguments(program, index, child)
        {
            program.function(index).hasConditions = true
            continue
        }

        if verdict.answer != .Satisfied
        {
            program.function(index).verdict = .Failed
            reportConstraint(body, decl, text, verdict, child, node)
            return false
        }
    }

    program.function(index).verdict = .Done
    return true
}

// Returns whether a function that accepts its constraints tests some of them at each call.
func hasConditions(program: *Program, index: u32)->bool
{
    let info = deref program.function(index)
    if info.hasConstraints and info.verdict != .Done and info.generic == 0
    {
        let tried = beginAttempt(program)
        var body  = Body.forConstants(program, info.unit, info.container)
        discard acceptsConstraints(ref body, index, info.node)
        endAttempt(program, tried)
    }

    return program.function(index).hasConditions
}

// Returns whether a constraint is about a parameter, or about a field of the receiver.
private func isOnArguments(program: *Program, index: u32, node: NodeId)->bool
{
    let info = deref program.function(index)
    let tree = program.treeOf(info.unit)
    if tree.kindOf(node) == .AutoMemberAccessExpr
    {
        return info.isMethod
    }

    if tree.kindOf(node) == .Identifier
    {
        let name = program.nameOf(info.unit, tree.node(node).token)
        for ref param in program.paramsOf(index) where param.name == name
        {
            return true
        }

        return false
    }

    if tree.kindOf(node) == .CompilerRunBlock
    {
        return false
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where isOnArguments(program, index, child)
    {
        return true
    }

    return false
}

private func instanceText(program: *const Program, place: SymbolId)->NameId
{
    let instance = instanceOf(program, place)
    return instance == 0 ? 0 : program.instances[instance - 1].text
}

// ------------------------------------------------------------------------------------------------
// Deduction

// Finds the generic arguments in the types of the arguments of a call. Returns false on a conflict.
private func deduceAll(body: *Body, index: u32, binding: *Binding, request: *const GenericRequest)->bool
{
    let program   = body.program
    let info      = deref program.function(index)
    var deduction = Deduction{
        decl: info.generic - 1,
        unit: info.unit,
        parent: info.container,
        binding: binding}

    // What a function value returns can depend on what the other arguments tell.
    var lambdas: Array!{{pattern: NodeId, node: NodeId, source: u32}}
    for i in info.paramCount
    {
        let param = program.params[info.firstParam + i]
        let start = request.order[i]
        if param.isMe or param.typeNode == 0
        {
            continue
        }

        if start == NoValue
        {
            if param.init != 0 and not param.isVariadic
            {
                var inner = Body.forConstants(program, info.unit, info.container)
                let tried = beginAttempt(program)
                let value = evaluate(ref inner, param.init)
                endAttempt(program, tried)
                deduction.source = 0
                discard deduceValue(ref inner, ref deduction, param.typeNode, value, param.init)
                deduction.isWrong = false
            }

            continue
        }

        let last = param.isVariadic ? cast(u32, request.values.count) : start + 1
        for j in start until last
        {
            var pattern = param.typeNode
            var value   = request.values[j]
            let node    = request.nodes[j]
            deduction.source = j + 1
            deduction.node   = node
            if param.isVariadic
            {
                pattern = variadicElement(program.treeOf(info.unit), pattern)
                let given = deref program.types.get(value.type)
                if start + 1 == last and
                   value.isValue() and
                   given.kind == .Variadic and
                   not (given.flags & .Open)
                {
                    // These arguments are passed on as they are.
                    value.type = given.element
                }
            }

            let shape = codeResult(program.treeOf(info.unit), pattern)
            if shape != NoValue
            {
                // Code gives the type of its value.
                if shape != 0 and mentions(ref deduction, program, shape)
                {
                    let known = lookAtCode(body, node)
                    if known.isError() or known.isValue() and not deduceValue(body, ref deduction, shape, known, node)
                    {
                        return false
                    }
                }

                continue
            }

            if value.kind == .Nothing and mentions(ref deduction, program, pattern)
            {
                if isLambda(body, node)
                {
                    lambdas.add({pattern, node, j + 1})
                    continue
                }

                value = lookAt(body, node)
            }

            if j == 0 and request.hasMe and not TypeTable.isAddress(body.kindOf(value.type))
            {
                pattern = pointedPattern(program.treeOf(info.unit), pattern)
            }

            if value.isError()
            {
                return false
            }

            if value.kind != .Nothing and not deduceValue(body, ref deduction, pattern, value, node)
            {
                reportConflict(body, ref deduction, request)
                return false
            }
        }
    }

    for item in lambdas
    {
        deduction.source = item.source
        deduction.node   = item.node
        if not deduceLambda(body, ref deduction, item.pattern, item.node)
        {
            if deduction.isWrong
            {
                reportConflict(body, ref deduction, request)
            }

            return false
        }
    }

    return true
}

// Matches a function value with the pattern of a parameter: the types it states, then the one of its result.
private func deduceLambda(body: *Body, deduction: *Deduction, pattern, node: NodeId)->bool
{
    let program = body.program
    let tree    = program.treeOf(deduction.unit)
    var shape   = pattern
    while tree.kindOf(shape) == .NamedType or tree.kindOf(shape) == .QualifiedType
    {
        shape = tree.slot(shape, 0)
    }

    if tree.kindOf(shape) != .LambdaType
    {
        return true
    }

    let stated    = statedTypes(body, node)
    let result    = tree.child(shape, Slot.LambdaType.ReturnType)
    var isUnknown = false
    for child, i in tree.childList(shape, Slot.LambdaType.Params) where i + 1 < stated.count
    {
        let type = tree.kindOf(child) == .LambdaParam ? tree.slot(child, 0) : child
        if stated[i] != Native.Invalid and not deduce(program, deduction, type, stated[i])
        {
            return false
        }

        isUnknown = isUnknown or mentions(deduction, program, type)
    }

    if result == 0 or not mentions(deduction, program, result)
    {
        return true
    }

    if stated.back() != Native.Invalid
    {
        return deduce(program, deduction, result, stated.back())
    }

    if isUnknown
    {
        return true
    }

    // Its body tells the type, once the parameters have the ones already found.
    let decl  = deref ref program.generics[deduction.decl]
    let place = program.declare({kind: .Block, state: .Done, parent: deduction.parent, unit: deduction.unit})
    for i in decl.paramCount
    {
        let param = program.genericParams[decl.firstParam + i]
        let value = deduction.binding.values[i]
        if value.kind != .Nothing
        {
            discard program.declare({
                kind: param.isValue ? .Constant : .Alias,
                state: .Done,
                name: param.name,
                parent: place,
                unit: decl.unit,
                token: param.token,
                type: value.type,
                value: param.isValue ? value : Operand{}})
        }
    }

    var inner = Body.forConstants(program, deduction.unit, place)
    var types: Array!{TypeId}
    inner.receiver = decl.receiver
    for child in tree.childList(shape, Slot.LambdaType.Params)
    {
        types.add(resolveType(ref inner, tree.kindOf(child) == .LambdaParam ? tree.slot(child, 0) : child))
        completeType(program, types.back())
    }

    let value = evaluate(body, node, program.types.functionOf(types.toSlice(), Native.Invalid, .Fail))
    return not value.isError() and deduce(program, deduction, result, body.typeOf(value.type).element)
}

// Returns the type of the value that a parameter takes as code, zero when it has none, or `NoValue`
// when the parameter takes no code.
private func codeResult(tree: *const SyntaxTree, pattern: NodeId)->NodeId
{
    var item = pattern
    while tree.kindOf(item) == .NamedType
    {
        item = tree.slot(item, 0)
    }

    return tree.kindOf(item) == .CodeType ? tree.child(item, Slot.CodeType.Type) : NoValue
}

// Returns the value that code has by itself, or `Nothing`.
private func lookAtCode(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    if namesCode(body, node)
    {
        let code = ref body.codes[useLocal(body, body.findLocal(body.nameOf(node))).first]
        return code.result == Native.Void ? Operand.nothing() : Operand.value(code.result, 0)
    }

    let kind = tree.kindOf(node)
    if kind == .CompilerCodeBlock or kind == .EmbeddedBlock
    {
        return Operand.nothing()
    }

    // The names that the caller gives to the parameters of the code have no type yet.
    let hasNames = kind == .CompilerCodeExpr and tree.slot(node, 0) != 0
    return hasNames ? Operand.nothing() : lookAt(body, kind == .CompilerCodeExpr ? tree.slot(node, 1) : node)
}

// Returns the value a contextual argument has by itself, or `Nothing`.
//
// It is only looked at: the parameter gives its elements their type later.
func lookAt(body: *Body, node: NodeId)->Operand
{
    // Only a literal can tell what is wrong in it: a name can also depend on the parameter.
    let kind   = body.tree().kindOf(node)
    let isName = kind == .AutoMemberAccessExpr
    let tried  = isName ? beginAttempt(body.program) : 0_u32
    let mark   = body.builder.mark()
    let ends   = body.defers.count
    let facts  = saveFacts(body)
    body.untyped = insideParens(body.tree(), node)
    let result = evaluate(body, node)
    body.untyped = 0
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    if not isName
    {
        return result
    }

    endAttempt(body.program, tried)
    return result.isError() ? Operand.nothing() : result
}

private func variadicElement(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var item = node
    while tree.kindOf(item) == .NamedType
    {
        item = tree.slot(item, 0)
    }

    return tree.kindOf(item) == .TypedVariadicType ? tree.slot(item, 0) : item
}

// Returns the pattern of what a parameter points at, since a receiver is passed by address.
private func pointedPattern(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var item = node
    while tree.kindOf(item) == .QualifiedType or tree.kindOf(item) == .NamedType
    {
        item = tree.slot(item, 0)
    }

    let isPointer = tree.kindOf(item) == .ValuePointerType or tree.kindOf(item) == .BlockPointerType
    return isPointer ? tree.slot(item, 0) : node
}

// Returns whether a pattern has a parameter that is not known yet.
private func mentions(deduction: *const Deduction, program: *Program, pattern: NodeId)->bool
{
    let tree = program.treeOf(deduction.unit)
    if tree.kindOf(pattern) == .Identifier
    {
        let place = placeOfParam(deduction, program, pattern)
        return place != NoValue and deduction.binding.values[place].kind == .Nothing
    }

    var children: Array!{NodeId}
    tree.children(pattern, ref children)
    for child in children
    {
        if mentions(deduction, program, child)
        {
            return true
        }
    }

    return false
}

// Returns the place of the generic parameter an identifier names, or `NoValue`.
private func placeOfParam(deduction: *const Deduction, program: *Program, node: NodeId)->u32
{
    let decl = ref program.generics[deduction.decl]
    let name = program.nameOf(deduction.unit, program.treeOf(deduction.unit).node(node).token)
    for i in decl.paramCount
    {
        if program.genericParams[decl.firstParam + i].name == name
        {
            return i
        }
    }

    return NoValue
}

private func deduceValue(body: *Body, deduction: *Deduction, pattern: NodeId, value: Operand, node: NodeId)->bool
{
    if not value.isValue() or value.type == Native.Null
    {
        return true
    }

    let isLoose = TypeTable.isLiteral(body.kindOf(value.type))
    return deduce(body.program, deduction, pattern, isLoose ? settle(body, value, node).type : provenType(body, value), isLoose)
}

// Matches a type with the pattern of a parameter. Another shape is no conflict: the call tells it.
private func deduce(program: *Program, deduction: *Deduction, pattern: NodeId, type: TypeId, isLoose = false)->bool
{
    let tree   = program.treeOf(deduction.unit)
    let types  = ref program.types
    let record = deref types.get(type)
    let kind   = record.kind
    if type == Native.Invalid
    {
        return true
    }

    switch tree.kindOf(pattern)
    {
    case .NamedType, .CompilerTypeExpr, .ParenExpr:
        return deduce(program, deduction, tree.slot(pattern, 0), type, isLoose)

    case .Identifier:
        let place = placeOfParam(deduction, program, pattern)
        return place == NoValue or bind(program, deduction, place, Operand.typeName(type), isLoose)

    case .QualifiedType:
        let isConst = tree.node(pattern).flags & NodeFlag.TypeConst != 0
        return deduce(program, deduction, tree.slot(pattern, 0), types.withoutFlags(type, isConst ? .Const : .Maybe), isLoose)

    case .ValuePointerType:
        return kind != .Pointer and kind != .BlockPointer or deduce(program, deduction, tree.slot(pattern, 0), record.element)

    case .BlockPointerType:
        return kind != .Pointer and kind != .BlockPointer and kind != .Array or deduce(program, deduction, tree.slot(pattern, 0), record.element)

    case .SliceType:
        return kind == .String
               ? deduce(program, deduction, tree.slot(pattern, 0), Native.U8)
               : kind != .Slice and kind != .Array or deduce(program, deduction, tree.slot(pattern, 0), record.element)

    case .SimdType:
        return not isVector(program, type) or deduce(program, deduction, tree.slot(pattern, 0), type)

    case .ArrayType:
        var element = type
        for child in tree.childList(pattern, Slot.ArrayType.Dimensions)
        {
            if types.kindOf(element) != .Array
            {
                return true
            }

            let place = tree.kindOf(dimensionName(tree, child)) == .Identifier ? placeOfParam(deduction, program, dimensionName(tree, child)) : NoValue
            if place != NoValue and
               not bind(program, deduction, place, Operand.constant(Native.IntegerLiteral, types.get(element).count), false)
            {
                return false
            }

            element = types.get(element).element
        }

        return deduce(program, deduction, tree.child(pattern, Slot.ArrayType.Element), element)

    case .MemberAccessExpr:
        let name = tree.child(pattern, Slot.MemberAccessExpr.Name)
        if tree.kindOf(name) != .GenericArgListExpr
        {
            return true
        }

        deduction.outer = tree.child(pattern, Slot.MemberAccessExpr.Left)
        defer deduction.outer = 0
        return deduce(program, deduction, name, type, isLoose)

    case .GenericArgListExpr:
        return kind == .Record
               ? deduceRecord(program, deduction, pattern, type)
               : kind != .Struct or deduceStruct(program, deduction, pattern, type)

    case .AnonymousStructDecl:
        var names:    Array!{NameId}
        var patterns: Array!{NodeId}
        let content = tree.child(pattern, Slot.AnonymousStructDecl.Body)
        gatherFields(program, deduction.unit, tree.childList(content, Slot.AggregateBody.Children), ref names, ref patterns)
        return kind != .Record or deduceFields(program, deduction, type, ref names, ref patterns)

    case .LambdaType:
        if kind != .Function and kind != .Closure
        {
            return true
        }

        for child, i in tree.childList(pattern, Slot.LambdaType.Params)
        {
            let isParam = tree.kindOf(child) == .LambdaParam
            if i < record.count and
               not deduce(program, deduction, isParam ? tree.slot(child, 0) : child, types.paramOf(type, i))
            {
                return false
            }
        }

        let result = tree.child(pattern, Slot.LambdaType.ReturnType)
        return result == 0 or deduce(program, deduction, result, record.element)

    default:
        return true
    }
}

private func dimensionName(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var item = node
    while tree.kindOf(item) == .CompilerExpression or tree.kindOf(item) == .NamedType
    {
        item = tree.slot(item, 0)
    }

    return item
}

// Matches the arguments of a struct with those of `Name!{...}` in a pattern.
private func deduceStruct(program: *Program, deduction: *Deduction, pattern: NodeId, type: TypeId)->bool
{
    let number = instanceOfType(program, type)
    if number == 0
    {
        return true
    }

    let instance = program.instances[number - 1]
    let named    = patternStruct(program, deduction, pattern)
    deduction.outer = 0
    if named != program.generics[instance.generic].symbol
    {
        return true
    }

    let first = program.genericArgs.storage() + instance.firstArg
    let count = program.generics[instance.generic].paramCount
    return deduceArguments(program, deduction, pattern, Swag.makeSlice(cast([*] const Operand, first), cast(u64, count)))
}

// Returns the generic struct that `Name!{...}` names in a pattern, or zero.
private func patternStruct(program: *Program, deduction: *const Deduction, pattern: NodeId)->SymbolId
{
    var body  = Body.forConstants(program, deduction.unit, deduction.parent)
    let tried = beginAttempt(program)
    let what  = program.treeOf(deduction.unit).child(pattern, Slot.GenericArgListExpr.What)
    let place = deduction.outer != 0 ? evaluate(ref body, deduction.outer) : Operand{}
    let root  = deduction.outer == 0 ? evaluate(ref body, what) : place.isError() ? place : memberOf(ref body, place, what)
    endAttempt(program, tried)
    return genericStructOf(program, root)
}

// Matches a literal without a type with the fields of the generic struct of a pattern.
private func deduceRecord(program: *Program, deduction: *Deduction, pattern: NodeId, type: TypeId)->bool
{
    let symbol = patternStruct(program, deduction, pattern)
    if symbol == 0
    {
        return true
    }

    let index   = program.symbols[symbol].index
    var binding = openBinding(program, index)
    let decl    = deref ref program.generics[index]
    let tree    = program.treeOf(decl.unit)
    let content = membersOf(tree, decl.node)
    var inner   = Deduction{decl: index, unit: decl.unit, parent: decl.parent, binding: ref binding, source: 1}
    var names:    Array!{NameId}
    var patterns: Array!{NodeId}
    if content != 0
    {
        gatherFields(program, decl.unit, tree.childList(content, Slot.AggregateBody.Children), ref names, ref patterns)
    }

    return not deduceFields(program, ref inner, type, ref names, ref patterns) or
           deduceArguments(program, deduction, pattern, binding.values.toSlice())
}

// Matches the fields of a type without a name with patterns, by name or else by place.
private func deduceFields(program: *Program, deduction: *Deduction, type: TypeId, names: *const Array!{NameId}, patterns: *const Array!{NodeId})->bool
{
    let layout = deref program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        for name, j in deref names where field.name == 0 ? i == j : field.name == name
        {
            let place = patterns[j]
            if place != 0 and not deduce(program, deduction, place, field.type)
            {
                return false
            }
        }
    }

    return true
}

// Lists the fields of a struct declaration, each one with the node of its type or zero.
private func gatherFields(program: *Program, unit: u32, children: [..] const u32, names: *Array!{NameId}, patterns: *Array!{NodeId})
{
    let tree = program.treeOf(unit)
    for child in children
    {
        switch tree.kindOf(child)
        {
        case .SingleVarDecl where tree.node(child).flags & NodeFlag.VarConst == 0:
            names.add(program.nameOf(unit, tree.child(child, Slot.SingleVarDecl.Name)))
            patterns.add(tree.slot(child, 1))

        case .MultiVarDecl where tree.node(child).flags & NodeFlag.VarConst == 0:
            for token in tree.childList(child, Slot.MultiVarDecl.Names)
            {
                names.add(program.nameOf(unit, token))
                patterns.add(tree.slot(child, 1))
            }

        case .VarDeclList, .TopLevelBlock, .AggregateBody:
            gatherFields(program, unit, tree.listOf(child, 0), names, patterns)

        case .AccessModifier:
            gatherFields(program, unit, [tree.child(child, Slot.AccessModifier.What)], names, patterns)

        case .AttributeList:
            gatherFields(program, unit, [tree.child(child, Slot.AttributeList.Body)], names, patterns)

        default:
            break
        }
    }
}

// Matches the arguments written in a pattern with those of the struct it is for.
private func deduceArguments(program: *Program, deduction: *Deduction, pattern: NodeId, values: [..] const Operand)->bool
{
    let tree = program.treeOf(deduction.unit)
    for child, i in tree.childList(pattern, Slot.GenericArgListExpr.Arguments)
    {
        if i >= values.count
        {
            break
        }

        let value = values[i]
        if value.kind == .Nothing
        {
            continue
        }

        if value.kind == .Type
        {
            if not deduce(program, deduction, child, value.type)
            {
                return false
            }

            continue
        }

        let name  = dimensionName(tree, child)
        let place = tree.kindOf(name) == .Identifier ? placeOfParam(deduction, program, name) : NoValue
        if place != NoValue and not bind(program, deduction, place, value, false)
        {
            return false
        }
    }

    return true
}

// Gives a parameter its argument, or compares it with the one it has. Returns false on a conflict.
private func bind(program: *Program, deduction: *Deduction, place: u32, value: Operand, isLoose: bool)->bool
{
    let binding = deduction.binding
    let known   = binding.values[place]
    let isValue = program.genericParams[program.generics[deduction.decl].firstParam + place].isValue
    if isValue == (value.kind == .Type)
    {
        return true
    }

    if known.kind != .Nothing and binding.sources[place] == 0
    {
        // One that is written between braces is not discussed: the argument is converted.
        return true
    }

    if known.kind != .Nothing and
       program.genericParams[program.generics[deduction.decl].firstParam + place].type != 0 and
       not isValue
    {
        // The argument is converted, which tells what is wrong. The bound itself accepts every argument.
        return true
    }

    if known.kind == .Nothing or binding.loose[place] and not isLoose and isNumericPair(program, known.type, value.type)
    {
        binding.values[place]  = value
        binding.loose[place]   = isLoose
        binding.sources[place] = deduction.source
        binding.nodes[place]   = 0
        return true
    }

    if isValue
    {
        if known.bits == value.bits and known.count == value.count
        {
            return true
        }
    }
    else
    {
        if known.type == value.type or isLoose and not binding.loose[place] and isNumericPair(program, known.type, value.type)
        {
            return true
        }

        // A literal beside a vector fills its lanes.
        if isLoose and isVector(program, known.type)
        {
            return true
        }

        if binding.loose[place] and isVector(program, value.type)
        {
            binding.values[place]  = value
            binding.loose[place]   = false
            binding.sources[place] = deduction.source
            return true
        }

        let isNumeric = isNumericPair(program, known.type, value.type)
        if isNumeric and accepts(program, Operand.value(value.type, 0), known.type, {role: .Argument, isTrial: true})
        {
            return true
        }

        if isNumeric and
           isLoose and
           accepts(program, Operand.value(known.type, 0), value.type, {role: .Argument, isTrial: true})
        {
            binding.values[place]  = value
            binding.sources[place] = deduction.source
            return true
        }
    }

    deduction.param   = place
    deduction.left    = known
    deduction.right   = value
    deduction.isWrong = true
    return false
}

private func isNumericPair(program: *const Program, left, right: TypeId)->bool
{
    return TypeTable.isNumeric(program.types.kindOf(left)) and TypeTable.isNumeric(program.types.kindOf(right))
}

private func reportConflict(body: *Body, deduction: *const Deduction, request: *const GenericRequest)
{
    let program  = body.program
    let previous = deduction.binding.sources[deduction.param]
    let place    = program.generics[deduction.decl].firstParam + deduction.param
    let name     = program.names.get(program.genericParams[place].name)
    let before   = Format.toString("%", previous)
    let current  = Format.toString("%", deduction.source)
    if deduction.right.kind == .Type
    {
        body.report(.SemaErrGenericTypeDeductionConflict,
                    deduction.node,
                    {"value", name},
                    {"type", program.typeName(deduction.left.type)},
                    {"requested-type", program.typeName(deduction.right.type)},
                    {"index", current},
                    {"prev-index", before})
    }
    else
    {
        body.report(.SemaErrGenericValueDeductionConflict,
                    deduction.node,
                    {"value", name},
                    {"left", argumentText(program, deduction.left)},
                    {"right", argumentText(program, deduction.right)},
                    {"index", current},
                    {"prev-index", before})
    }

    if (program.quiet == 0 or program.keepsMessages()) and
       previous != 0 and
       request.nodes[previous - 1] != 0
    {
        var first, last = 0_u32
        program.extentOf(body.unit, request.nodes[previous - 1], ref first, ref last)
        program.note(body.unit, .SemaNoteGenericPreviousDeduction, first, last, {"value", name}, {"prev-index", before})
    }
}
