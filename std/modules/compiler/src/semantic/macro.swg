#global internal
#global namespace Semantic

using Core

// Tells where code is written, and so what its names refer to.
struct CodeSite
{
    expansion:  u32                 // Function that holds it, in [[Compiler.Semantic.Body.expansions]]
    view:       u32                 // Names around it
    resume:     u64                 // Number of names met so far
    parent:     SymbolId            // Innermost scope of declarations
    scopeStart: u64                 // First name of its block
    before:     NodeId              // Node that precedes it
    subjects:   Array!{Operand}     // Values that a leading dot refers to
}

// Holds the code given to a macro or to a mixin.
struct CodeValue
{
    node:      NodeId       // Block or expression
    condition: NodeId       // Condition that a loop puts before it, or zero
    binders:   u32          // List of the names the caller gives to its parameters, or zero
    isLoop:    bool         // Body of a `for`, which sees only the parameters it names
    signature: NodeId       // `#code` type of the parameter that holds it, in the source of its macro
    result:    TypeId       // Type of its value, or `Void`
    site:      CodeSite     // Where it is written
}

// Hides the names between two positions.
//
// What is written in one place and lowered in another sees its own names only.
struct NameView
{
    first:  u64     // First name declared since
    resume: u64     // Name after the last one seen before them
    parent: u32     // View of the names before
}

// Holds a macro or a mixin while a call to it is replaced by its code.
//
// The first one is the function itself, whose fields are written when something else is expanded.
struct Expansion
{
    function:     u32          // Function record
    unit:         u32          // Source that holds the code
    receiver:     TypeId       // Type whose `impl` holds it
    returnType:   TypeId       // Type of the result
    looseFloat:   TypeId       // Type of a choice between float literals
    returnedName: NameId       // Variable being declared that every `return` gives
    propagates:   bool         // Every failure goes to the caller
    instance:     u32          // Generic instance that holds the code
    number:       u32          // Tells `#uniq0` from the one of the other expansions
    caller:       u32          // Expansion that holds the call
    target:       u32          // Expansion that `return` leaves
    site:         CodeSite     // Where the call is
    isMixin:      bool         // Shares the names of the caller
    hasLeft:      bool         // A `return` was met
    exit:         u32          // Block after the code
    result:       Operand      // Where `return` writes the value
    firstParam:   u64          // Index of its first parameter among the names
    defers:       u64          // Number of `defer` statements active outside
    jumps:        u64          // Number of statements that can be left outside
    facts:        FactSet      // What is known at every `return`
}

// Holds what a function declared in another one can say about the names around it.
struct Capture
{
    unit:       u32          // Source of the declaration
    node:       NodeId       // Declaration
    container:  SymbolId     // Scope that holds it
    expansion:  u32          // Macro that holds the declaration, or zero
    number:     u32          // Number of its expansion
    view:       u32          // Names it could see
    locals:     Array!{Local}
    views:      Array!{NameView}
    expansions: Array!{Expansion}
    codes:      Array!{CodeValue}
    sites:      Array!{CodeSite}
}

// Remembers a call to a macro, for the errors in its code.
struct ExpansionCall
{
    function: u32        // The macro
    unit:     u32        // Source of the call
    node:     NodeId     // The call
    outer:    u32        // Number of the expansion that holds it
}

// Names a macro or a mixin, whose code can change the variables of its caller.
struct MixinName
{
    name:     NameId
    function: u32
    next:     u64 = Swag.U64.Max     // Place of the next one with this name, or `U64.Max`
}

// Adds a macro or a mixin after the others of its name.
func addMixin(program: *Program, name: NameId, function: u32)
    where ends program.mixins
{
    let place = program.mixins.count
    program.mixins.add({name, function})
    let first = program.firstMixins.tryFind(name)
    if first == null
    {
        program.firstMixins.add(name, cast(u32, place))
        return
    }

    var last = cast(u64, first.value)
    while program.mixins[last].next != Swag.U64.Max
    {
        last = program.mixins[last].next
    }

    program.mixins[last].next = place
}

// ------------------------------------------------------------------------------------------------
// Places

// Returns the place of the current code.
func siteOf(body: *const Body)->CodeSite
{
    return {expansion: body.expansion,
            view: body.view,
            resume: body.locals.count,
            parent: body.parent,
            scopeStart: body.scopeStart,
            before: body.before,
            subjects: body.subjects}
}

// Goes on with code written somewhere else.
func enterSite(body: *Body, site: *const CodeSite)
    where body.subjects keeps site
    where ends body.builder.marks.expansions
{
    enterExpansion(body, site.expansion)
    body.view       = site.view
    body.parent     = site.parent
    body.scopeStart = site.scopeStart
    body.before     = site.before
    body.subjects   = site.subjects
}

// Goes on with the code of another function.
func enterExpansion(body: *Body, index: u32)
    where ends body.builder.marks.expansions
{
    if index == body.expansion
    {
        return
    }

    let known = ref body.expansions[body.expansion]
    known.returnType   = body.returnType
    known.returnedName = body.returnedName
    let next = ref body.expansions[index]
    body.expansion         = index
    body.unit              = next.unit
    body.receiver          = next.receiver
    body.returnType        = next.returnType
    body.looseFloat        = next.looseFloat
    body.returnedName      = next.returnedName
    body.propagates        = next.propagates
    body.program.instance  = next.instance
    body.program.expansion = next.number
    body.builder.markExpansion(next.number)
}

// Starts the code of a function that a caller holds, whose variables start at `first`. The names that it sees stay the same.
private func enterCode(body: *Body, index: u32, info: *const FunctionInfo, first: u64, parent: SymbolId)
    where ends body.builder.marks.expansions
    where ends body.subjects
{
    body.subjects.clear()
    let view = body.view
    enterExpansion(body, index)
    body.view           = view
    body.acceptsFailure = false
    body.isDiscarding   = false
    body.scopeStart     = first
    body.parent         = parent
    body.before         = info.before
}

// Makes the names declared from now on hide those met since there were `resume` of them.
func openView(body: *Body, resume: u64, parent: u32)
    where ends body.views
{
    body.views.add({body.locals.count, resume, parent})
    body.view = cast(u32, body.views.count)
}

// ------------------------------------------------------------------------------------------------
// Code

// Returns the type that a parameter of a type of function has after its name, or `node` when it has none.
func unnamedType(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var item = node
    while tree.kindOf(item) == .NamedType
    {
        item = tree.slot(item, 0)
    }

    return item
}

// Returns whether a parameter receives code, whose type is known in its own source.
func isCodeParam(program: *const Program, unit: u32, param: *const Parameter)->bool
{
    let tree = program.treeOf(unit)
    let item = unnamedType(tree, param.typeNode)
    return tree.kindOf(item) == .CodeType
}

// Returns whether a node can only be code.
func isCodeNode(tree: *const SyntaxTree, node: NodeId)->bool
{
    let kind = tree.kindOf(node)
    return kind == .CompilerCodeBlock or kind == .CompilerCodeExpr or kind == .EmbeddedBlock
}

// Returns whether a node names code received by the function around.
func namesCode(body: *Body, node: NodeId)->bool
{
    let local = localOfExpansion(body, node)
    return local != 0 and body.locals[local - 1].value.kind == .Code
}

// Returns the variable that a node names in the code of a macro or a mixin, or zero.
func localOfExpansion(body: *Body, node: NodeId)->u32
{
    return body.expansion != 0 and body.tree().kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0
}

// Keeps the argument of a parameter that receives code.
func captureCode(body: *Body, node: NodeId, param: *const Parameter)->Operand
{
    let tree   = body.tree()
    let result = body.typeOf(param.type).element
    var code: CodeValue
    if namesCode(body, node)
    {
        let known = useLocal(body, body.findLocal(body.nameOf(node)))
        code = body.codes[known.first]
    }
    else
    {
        startExpansions(body)
        code.node = node
        code.site = siteOf(body)
        let kind = tree.kindOf(node)
        if kind == .CompilerCodeBlock or kind == .CompilerCodeExpr
        {
            code.binders = tree.slot(node, 0)
            code.node    = tree.slot(node, 1)
        }

        if tree.kindOf(code.node) == .EmbeddedBlock and result != Native.Void
        {
            return body.unsupported(node, "a block given for a value")
        }
    }

    code.result    = result
    code.signature = param.typeNode
    body.codes.add(code)
    return {kind: .Code, type: param.type, first: cast(u32, body.codes.count - 1)}
}

// Gives the code that an operator passes the type that a parameter asks for.
func typeCode(body: *Body, code: Operand, param: *const Parameter)->Operand
{
    let known = ref body.codes[code.first]
    known.signature = param.typeNode
    known.result    = body.typeOf(param.type).element
    return {kind: .Code, type: param.type, first: code.first}
}

// Returns the names of the caller, or of the macro, for the parameters of a code.
private func paramsOfCode(body: *Body, code: *const CodeValue)->[..] const u32
{
    let tree = body.tree()
    let item = unnamedType(tree, code.signature)
    return tree.childList(item, Slot.CodeType.Params)
}

// Tells whether the code of a macro being written is in a loop of this macro.
private func isTurning(body: *const Body)->bool
{
    if body.expansion == 0
    {
        return false
    }

    for i in body.expansions[body.expansion].jumps until body.jumps.count where body.jumps[i].kind == .Loop
    {
        return true
    }

    return false
}

// Writes the code given to the macro around, and returns its value when it has one.
func evaluateInject(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    discard expected
    let program = body.program
    let tree    = body.tree()
    let isShort = tree.kindOf(node) == .CompilerCallOne
    let what    = tree.slot(node, 0)
    let model   = Parameter{type: program.types.codeOf(Native.Void)}
    let target  = tree.kindOf(what) == .CompilerCodeBlock ? captureCode(body, what, ref model) : evaluate(body, what)
    if target.isError()
    {
        return target
    }

    if target.kind != .Code
    {
        // An argument stands for the expression it was given.
        let type = target.isValue() ? program.typeName(target.type) : String.from("void")
        return target.isValue() and target.flags & .Parameter
               ? target
               : body.reject(.SemaErrInjectRequiresCode, tree.slot(node, 0), {"type", type})
    }

    // The names it gives are declared here, with values that only this side sees.
    let code                    = body.codes[target.first]
    let site                    = siteOf(body)
    let isInLoop                = isTurning(body)
    let none:    [..] const u32 = []
    let names                   = isShort ? none : tree.childList(node, Slot.CompilerInject.BindingNames)
    let values                  = isShort ? none : tree.childList(node, Slot.CompilerInject.Bindings)
    let params                  = paramsOfCode(body, ref code)
    let source                  = program.treeOf(body.expansions[code.site.expansion].unit)
    var binders: [..] const u32 = []
    binders = code.binders != 0 ? source.list(code.binders) : binders
    if binders.count > params.count
    {
        let count = Format.toString("%", params.count)
        program.reportName(body.expansions[code.site.expansion].unit, .SemaErrTooManyAliases, binders[params.count], code.node, {"count", count}, {"value", Format.toString("%", binders.count)})
        return Operand.error()
    }

    var given: Array!{Operand}
    var slots: Array!{u64}
    for name, i in names
    {
        let id   = program.nameOf(body.unit, name)
        var slot = 0_u64
        while slot < params.count and program.nameOf(body.unit, tree.child(params[slot], Slot.CodeParam.Name)) != id
        {
            slot += 1
        }

        if slot == params.count
        {
            program.reportToken(body.unit, .SemaErrInjectBindingUnknown, name, {"sym", program.names.get(id)})
            given.add(Operand.error())
            slots.add(slot)
            continue
        }

        let typeNode = tree.child(params[slot], Slot.CodeParam.Type)
        let type     = typeNode == 0 ? Native.Invalid : resolveType(body, typeNode)
        let isWrong  = typeNode != 0 and type == Native.Invalid
        let value    = isWrong ? Operand.error() : settle(body, evaluateInitial(body, values[i], type, id), values[i])
        given.add(body.detach(value))
        slots.add(slot)
    }

    if slots.contains(params.count)
    {
        // The code would only miss what was meant.
        return Operand.error()
    }

    let sharesNames = body.expansions[body.expansion].isMixin and code.site.expansion == body.expansions[body.expansion].caller
    let mark        = openScope(body)
    let views       = body.views.count
    let first       = body.builder.target.code.count
    if not sharesNames
    {
        openView(body, code.site.resume, code.site.view)
    }

    let view = body.view
    body.scopeStart = body.locals.count
    for slot, i in slots where slot != params.count
    {
        let binder = slot < binders.count ? binders[slot] : 0_u32
        if binder == NoToken
        {
            continue
        }

        let flags = tree.node(params[slot]).flags & NodeFlag.CodeParamVar != 0 ? 0_u8 : NodeFlag.VarLet
        let count = body.locals.count
        let name  = binder != 0
                    ? program.nameOf(body.expansions[code.site.expansion].unit, binder)
                    : program.nameOf(body.unit, names[i])

        // A name that the caller chooses hides the one that the macro would lend.
        var isHidden = code.isLoop and binders.count != 0
        for other in binders where binder == 0 and other != NoToken
        {
            isHidden = isHidden or program.nameOf(body.expansions[code.site.expansion].unit, other) == name
        }

        if binder == 0 and isHidden
        {
            continue
        }

        let unit = binder != 0 ? body.expansions[code.site.expansion].unit : body.unit
        declareNamed(body, unit, name, binder != 0 ? binder : names[i], given[i], flags, Operand.nothing(), values[i])
        if binder == 0 and body.locals.count > count
        {
            body.locals.backPtr().isUsed = true
        }
        else if binder != 0 and body.locals.count > count
        {
            // The caller writes this name. A loop of the macro can have no use for it.
            body.locals.backPtr().isMixed = code.site.expansion != 0
            body.locals.backPtr().isUsed  = body.locals.backPtr().isUsed or isInLoop and not code.isLoop
        }
    }

    let words = isShort ? none : tree.childList(node, Slot.CompilerInject.Instructions)
    if words.count != 0
    {
        var scope_ = JumpScope{kind: .Replaced, onBreak: NoValue, onContinue: NoValue, defers: body.defers.count}
        for word, i in words
        {
            let statement = tree.childList(node, Slot.CompilerInject.Replacements)[i]
            if program.tokenKind(body.unit, word) == .KwdBreak
            {
                scope_.onBreak = statement
            }
            else
            {
                scope_.onContinue = statement
            }
        }

        scope_.site = cast(u32, body.sites.count)
        body.sites.add(site)
        body.jumps.add(scope_)
    }

    let start = body.locals.count
    enterSite(body, ref code.site)
    body.view       = view
    body.scopeStart = start
    var result = Operand.nothing()
    if code.condition != 0
    {
        let chosen = body.builder.addBlock()
        let after  = body.builder.addBlock()
        discard lowerCondition(body, code.condition, chosen, after)
        let facts = saveFacts(body)
        body.builder.begin(chosen)
        applyWhere(body, code.condition)
        lowerStatement(body, code.node)
        if body.builder.isDead
        {
            restoreFacts(body, ref facts)
        }
        else
        {
            mergeFacts(body, ref facts)
        }

        beginAfter(body.builder, after)
    }
    else if code.result == Native.Void
    {
        lowerStatement(body, code.node)
    }
    else
    {
        result = evaluateGiven(body, code.node, code.result)
        result = body.detach(convert(body, result, code.result, code.node))
    }

    if code.isLoop
    {
        markTurn(body, ref code, first)
    }

    if words.count != 0
    {
        body.jumps.removeBack()
    }

    closeScope(body, mark)
    enterSite(body, ref site)
    body.views.resize(views)
    return result
}

// Runs the statement that stands for a `break` or a `continue` of the code given to a macro.
//
// `index` is the place of the replacement in the statements that can be left.
func lowerReplaced(body: *Body, index: u64, isContinue: bool)
{
    let target = body.jumps[index]
    let site   = siteOf(body)
    let start  = body.locals.count
    var inner: Array!{JumpScope}
    inner.add(body.jumps.toSlice()[index until body.jumps.count])
    body.jumps.resize(index)

    let wanted = body.sites[target.site]
    let views  = body.views.count
    openView(body, wanted.resume, wanted.view)
    let view = body.view
    enterSite(body, ref wanted)
    body.view       = view
    body.scopeStart = start
    lowerStatement(body, isContinue ? target.onContinue : target.onBreak)
    enterSite(body, ref site)
    body.views.resize(views)
    body.jumps.add(inner.toSlice())
}

// ------------------------------------------------------------------------------------------------
// Expansion

// Remembers the function around, which the code given to a macro goes back to.
func startExpansions(body: *Body)
    where ends body.expansions
{
    if not body.expansions.isEmpty()
    {
        return
    }

    body.expansions.add(Expansion{
        function: body.function,
        unit: body.unit,
        receiver: body.receiver,
        returnType: body.returnType,
        looseFloat: body.looseFloat,
        returnedName: body.returnedName,
        propagates: body.propagates,
        instance: body.program.instance,
        number: body.program.expansion})
}

// Replaces a call to a macro or to a mixin by its code. `values` holds one value per parameter.
func expand(body: *Body, index: u32, values: [..] const Operand, destination: Operand, node: NodeId)->Operand
{
    let program = body.program
    let info    = deref program.function(index)
    startExpansions(body)
    var outer = body.expansion
    for
    {
        if outer != 0 and
           body.expansions[outer].function == index and
           body.expansions[outer].number != 0
        {
            let what = Format.toString("the macro '%', which expands itself,", program.simpleName(info.symbol))
            return body.unsupported(node, what)
        }

        if outer == 0
        {
            break
        }

        outer = body.expansions[outer].caller
    }

    program.depth += DeclarationWeight
    defer program.depth -= DeclarationWeight
    if program.depth > DepthLimit
    {
        return body.unsupported(node, "a macro that expands so many others")
    }

    program.lastExpansion += 1
    program.expansionCalls.add({index, body.unit, node, program.expansion})
    let isMixin   = info.attributes.flags & .Mixin != .Zero
    let site      = siteOf(body)
    let current   = cast(u32, body.expansions.count)
    let isLeaving = info.attributes.flags & .CalleeReturn != .Zero
    let target    = isLeaving ? body.expansions[body.expansion].target : current
    let container = instanceOf(program, info.container)
    var added     = Expansion{
        function: index,
        unit: info.unit,
        receiver: info.receiver,
        returnType: isLeaving ? (target == body.expansion ? body.returnType : body.expansions[target].returnType) : info.returnType,
        looseFloat: info.isInferred ? Native.F64 : Native.Invalid,
        propagates: info.attributes.flags & .Propagate != .Zero,
        instance: container != 0 ? container : program.instance,
        number: program.lastExpansion,
        caller: body.expansion,
        target: target,
        site: site,
        isMixin: isMixin,
        firstParam: body.locals.count,
        defers: body.defers.count,
        jumps: body.jumps.count}
    body.expansions.add(added)

    let tree      = program.treeOf(info.unit)
    let content   = tree.child(info.node, Slot.FunctionDecl.Body)
    let hadErrors = program.errors
    let accepts   = body.acceptsFailure
    let drops     = body.isDiscarding
    let mark      = openScope(body)
    let views     = body.views.count
    let first     = body.locals.count
    if not isMixin
    {
        // One declared in a function sees the names of the function.
        let isInside = isInsideBlock(program, info.container)
        openView(body, isInside ? first : 0_u64, isInside ? body.view : 0_u32)
    }

    enterCode(body, current, ref info, first, isMixin ? site.parent : info.container)
    findAddressed(body, info.before, content)
    var given: Array!{Operand}
    for i in info.paramCount
    {
        // The code that a parameter has when the call gives none sees what the macro sees.
        let param     = deref ref program.params[info.firstParam + i]
        let isMissing = values[i].kind == .Nothing and body.kindOf(param.type) == .Code
        given.add(isMissing ? captureCode(body, param.init, ref param) : values[i])
    }

    for i in info.paramCount
    {
        bindParam(body, deref ref program.params[info.firstParam + i], given[i], isMixin)
    }

    body.scopeStart = isMixin ? mark.scopeStart : first
    let isShort = tree.node(info.node).flags & NodeFlag.FuncShort != 0
    let single  = isShort ? content : isLeaving ? 0_u32 : onlyResult(tree, content)
    var result  = Operand.nothing()
    var isOwned = false
    if single != 0 and not isLeaving
    {
        result = evaluateResult(body, info, single, destination, ref isOwned)
        if not isMixin
        {
            closeScope(body, mark)
        }
    }
    else
    {
        result = lowerExpansion(body, info, content, destination, mark, ref isOwned)
    }

    enterSite(body, ref site)
    body.views.resize(views)
    body.acceptsFailure = accepts
    body.isDiscarding   = drops
    if isMixin
    {
        // Its variables stay, but not its parameters.
        for i in info.paramCount
        {
            body.locals[first + i].name = 0
        }
    }

    if program.errors != hadErrors
    {
        return Operand.error()
    }

    return isOwned ? own(body, result) : result
}

// Tests what a function asks of its arguments. `values` holds one value per parameter, and `node` is the call.
//
// The conditions see what the function sees, and stop the program at the call.
func testConditions(body: *Body, index: u32, values: [..] const Operand, node: NodeId)
{
    let program = body.program
    let info    = deref program.function(index)
    let tree    = program.treeOf(info.unit)
    for child in tree.childList(info.node, Slot.FunctionDecl.Constraints) where tree.kindOf(child) == .ConstraintExpr
    {
        testCondition(body, index, tree.child(child, Slot.ConstraintExpr.Condition), values, node)
    }
}

private func testCondition(body: *Body, index: u32, condition: NodeId, values: [..] const Operand, node: NodeId)
{
    let program = body.program
    let info    = deref program.function(index)
    program.depth += DeclarationWeight
    defer program.depth -= DeclarationWeight
    if program.depth > DepthLimit
    {
        discard body.unsupported(node, "a condition that calls so many functions with their own")
        return
    }

    startExpansions(body)
    program.lastExpansion += 1
    program.expansionCalls.add({index, body.unit, node, program.expansion})
    let site      = siteOf(body)
    let current   = cast(u32, body.expansions.count)
    let container = instanceOf(program, info.container)
    let accepts   = body.acceptsFailure
    let drops     = body.isDiscarding
    let first     = body.locals.count
    let views     = body.views.count
    let start     = body.builder.target.code.count
    body.expansions.add(Expansion{
        function: index,
        unit: info.unit,
        receiver: info.receiver,
        returnType: Native.Bool,
        looseFloat: Native.Invalid,
        instance: container != 0 ? container : program.instance,
        number: program.lastExpansion,
        caller: body.expansion,
        target: current,
        site: site,
        firstParam: first,
        defers: body.defers.count,
        jumps: body.jumps.count})

    let mark     = openScope(body)
    let isInside = isInsideBlock(program, info.container)
    openView(body, isInside ? first : 0_u64, isInside ? body.view : 0_u32)
    enterCode(body, current, ref info, first, info.container)
    for i in info.paramCount
    {
        bindParam(body, deref ref program.params[info.firstParam + i], values[i], false)
    }

    let passed = body.builder.addBlock()
    let failed = body.builder.addBlock()
    discard lowerCondition(body, condition, passed, failed)
    closeScope(body, mark)
    enterSite(body, ref site)
    body.views.resize(views)
    body.acceptsFailure = accepts
    body.isDiscarding   = drops
    lowerRefusal(body, node, passed, failed, start, ConditionMark{function: index, node: condition, unit: info.unit})
}

// Declares a parameter, which stands for the argument itself when that one is a variable.
private func bindParam(body: *Body, param: Parameter, value: Operand, isMixin: bool)
{
    var held = value
    held.flags &= ~OperandFlags.Late
    if value.kind != .Code and value.isValue()
    {
        let flags = value.flags
        if flags & .Checked and body.program.types.allowsNull(value.type)
        {
            // What was proven holds for the value, not for what the variable becomes.
            held = body.detach(held)
        }

        let isShared = held.kind == .Place and not body.isAggregate(held.type) and not isMixin
        let isTaken  = body.taken.contains(param.name) and
                       not isMixin and
                       lifetimeOf(body.program, held.type) == .Zero
        if (held.kind == .Value or isShared) and body.addressed.contains(param.name) or isTaken
        {
            held = body.addStorage(value.type)
            body.store(held, value)
        }

        held.flags = param.isMove and held.kind == .Place ? .Mutable : flags & .Variable | .Parameter
        held.path  = 0
    }

    // It can have the name of a variable of the caller.
    let local = body.declareLocal(param.name, param.token, held)
    local.isParam    = not isMixin
    local.isExpanded = true
    local.isTestable = body.program.types.allowsNull(param.type)
    local.isDefault  = value.isKnown() and value.flags & .Late != .Zero
    local.isMixed    = false
    local.isUsed     = true
    if value.isValue() and value.flags & .Checked
    {
        body.checked.add(addPath(body, 0, cast(u32, body.locals.count)))
    }
}

// Returns the value of a body made of one `return`, or zero.
private func onlyResult(tree: *const SyntaxTree, content: NodeId)->NodeId
{
    if tree.kindOf(content) != .EmbeddedBlock
    {
        return 0
    }

    let list = tree.childList(content, Slot.EmbeddedBlock.Children)
    return list.count == 1 and tree.kindOf(list[0]) == .ReturnStmt ? tree.child(list[0], Slot.ReturnStmt.Value) : 0
}

// Evaluates an expansion made of one value, which stays constant when it is.
private func evaluateResult(body: *Body, info: FunctionInfo, node: NodeId, destination: Operand, isOwned: *bool)->Operand
{
    let program    = body.program
    let isInferred = info.isInferred and info.returnType == Native.Invalid
    if info.returnType == Native.Void and not isInferred
    {
        let nothing = evaluate(body, node)
        if nothing.isValue()
        {
            body.report(.SemaErrReturnValueInVoid, node, {"sym", program.simpleName(info.symbol)})
        }

        return Operand.nothing()
    }

    let previous = openEnum(body, isInferred ? 0 : info.returnType)
    var value    = evaluateGiven(body, node, isInferred ? 0 : info.returnType)
    body.bareEnum = previous
    value         = isInferred
                    ? settle(body, value, node)
                    : convert(body, value, info.returnType, node, {role: .Return, callee: program.symbols[info.symbol].name})
    if value.isError() or not value.isValue()
    {
        return value
    }

    if lifetimeOf(program, value.type) != .Zero
    {
        let place = placeOfResult(body, value.type, destination)
        discard give(body, place, value, node)
        deref isOwned = true
        return place
    }

    var result = value.isKnown() ? value : body.detach(value)
    result.flags &= .Temporary | .Suffixed
    result.local = 0
    result.path  = 0
    return result
}

private func placeOfResult(body: *Body, type: TypeId, destination: Operand)->Operand
{
    let isGiven = destination.kind == .Place and destination.type == type and destination.flags & .Loose
    var result  = isGiven ? destination : body.addStorage(type)
    result.flags = .Temporary | .Loose
    if not isGiven
    {
        nameResult(body, result)
    }

    return result
}

// Writes the statements of an expansion, whose `return` goes after them.
private func lowerExpansion(body: *Body, info: FunctionInfo, content: NodeId, destination: Operand, mark: ScopeMark, isOwned: *bool)->Operand
{
    let program  = body.program
    let builder  = ref body.builder
    let current  = body.expansion
    let known    = ref body.expansions[current]
    let type     = known.target == current ? info.returnType : Native.Void
    let inMemory = type != Native.Void and returnsInMemory(program, type)
    var result   = Operand.nothing()
    if type != Native.Void and type != Native.Invalid
    {
        result = inMemory ? placeOfResult(body, type, destination) : newRegister(body, type)
    }

    let exit = builder.addBlock()
    known.exit   = exit
    known.result = result
    let isMixin = known.isMixin
    if isMixin
    {
        lowerList(body, body.tree().childList(content, Slot.EmbeddedBlock.Children))
    }
    else
    {
        lowerStatement(body, content)
    }

    if not builder.isDead and
       type != Native.Void and
       type != Native.Invalid and
       not body.isRefused and
       program.errors == body.startErrors
    {
        let place = body.tree().child(info.node, Slot.FunctionDecl.ReturnType)
        let name  = program.simpleName(info.symbol)
        body.report(.SemaErrMissingReturn, place != 0 ? place : info.node, {"sym", name}, {"requested-type", program.typeName(type)})
    }

    if not isMixin
    {
        closeScope(body, mark)
    }
    else if body.expansions[current].hasLeft and body.defers.count != body.expansions[current].defers
    {
        discard body.unsupported(content, "a 'return' in a mixin that declares a 'defer' or a value to end")
    }

    if body.expansions[current].hasLeft
    {
        if builder.isDead
        {
            body.checked = body.expansions[current].facts
        }
        else
        {
            mergeFacts(body, ref body.expansions[current].facts)
        }
    }

    beginAfter(builder, exit)
    if not inMemory
    {
        return result.kind == .Nothing ? result : Operand.value(result.type, result.first, result.second)
    }

    if body.isPair(type)
    {
        return body.detach(result)
    }

    deref isOwned = true
    return result
}

// Leaves an expansion with `valueNode`, or with nothing when it is zero.
func leaveExpansion(body: *Body, node, valueNode: NodeId)
{
    let program = body.program
    let target  = body.expansions[body.expansion].target
    let known   = deref ref body.expansions[target]
    let info    = deref program.function(known.function)
    let name    = program.simpleName(info.symbol)
    let type    = body.returnType
    var ended   = Swag.U64.Max
    if valueNode == 0
    {
        if type != Native.Void and type != Native.Invalid
        {
            body.report(.SemaErrReturnMissingValue, node, {"requested-type", program.typeName(type)})
        }
    }
    else if type == Native.Void
    {
        let value = evaluate(body, valueNode)
        if value.isValue()
        {
            body.report(.SemaErrReturnValueInVoid, valueNode, {"sym", name})
        }
        else if value.kind != .Nothing and not value.isError()
        {
            discard rejectNonValue(body, value, valueNode)
        }
    }
    else
    {
        let previous = openEnum(body, type)
        let given    = evaluateGiven(body, valueNode, type)
        body.bareEnum = previous
        let value = convert(body, given, type, valueNode, {role: .Return, callee: program.symbols[info.symbol].name})
        if not value.isError() and known.result.kind == .Place
        {
            let leaving = known.isMixin ? 0_u32 : leavingLocal(body, value)
            ended = leaving != 0 ? leaveWith(body, known.result, value, leaving) : Swag.U64.Max
            if leaving == 0
            {
                discard give(body, known.result, value, valueNode)
            }
        }
        else if not value.isError()
        {
            body.store(known.result, value)
        }
    }

    if not known.isMixin
    {
        runDefers(body, known.defers, false)
    }

    if ended != Swag.U64.Max
    {
        body.defers[ended].isCancelled = false
    }

    let left = ref body.expansions[target]
    if not body.builder.isDead
    {
        if left.hasLeft
        {
            left.facts.intersect(ref body.checked)
        }
        else
        {
            left.facts = body.checked
        }

        left.hasLeft = true
    }

    body.builder.jump(known.exit)
    body.builder.isDead = true
}

// Returns the generic parameter of the mixin being expanded that has a name, or zero.
//
// The other names of a mixin are first those of its caller.
func genericOfMixin(body: *Body, name: NameId)->SymbolId
{
    if body.expansion == 0 or not body.expansions[body.expansion].isMixin
    {
        return 0
    }

    let program = body.program
    let place   = program.function(body.expansions[body.expansion].function).container
    let symbol  = ref program.symbols[place]
    return symbol.kind == .Block and symbol.index != 0 ? findVisible(program, body.unit, place, name) : 0_u32
}

// Returns whether a declaration is in the code of a function. The generic arguments of a function are in a block too.
private func isInsideBlock(program: *const Program, container: SymbolId)->bool
{
    var place = container
    while program.symbols[place].kind == .Block and program.symbols[place].index != 0
    {
        place = program.symbols[place].parent
    }

    return program.symbols[place].kind == .Block
}

// Evaluates a name that the code of an expansion does not find around its declaration.
//
// A macro then looks around the call, and a mixin around its own declaration.
func evaluateOutside(body: *Body, node: NodeId)->Operand
{
    if body.expansion == 0
    {
        return Operand.nothing()
    }

    let known  = ref body.expansions[body.expansion]
    let site   = known.site
    let parent = body.parent
    let view   = body.view
    let views  = body.views.count
    var result = Operand.nothing()
    if known.isMixin
    {
        body.parent = body.program.function(known.function).container
    }
    else
    {
        openView(body, site.resume, site.view)
        body.parent = site.parent
    }

    let name  = body.nameOf(node)
    let local = known.isMixin ? 0_u32 : body.findLocal(name)
    if local != 0
    {
        let value = useLocal(body, local)
        result = requireAssigned(body, local, 0, node) ? value : Operand.error()
    }
    else
    {
        let found = findName(body, name)
        if found.symbol != 0 or found.owner != Native.Invalid
        {
            result = foundOperand(body, found, node)
        }
    }

    body.parent = parent
    body.view   = view
    body.views.resize(views)
    return result
}

// Gives the parameters of the mixin being expanded the names that `names` holds, and keeps theirs in it.
//
// They only have one while its code is lowered, which a `defer` statement does again later.
func swapParamNames(body: *Body, names: *Array!{NameId})
    where ends names
{
    let known = ref body.expansions[body.expansion]
    let info  = body.program.function(known.function)
    for i in info.paramCount
    {
        if names.count == i
        {
            names.add(body.program.params[info.firstParam + i].name)
        }

        let local = ref body.locals[known.firstParam + i]
        let kept  = local.name
        local.name = names[i]
        names[i]   = kept
    }
}

// Returns whether the code being checked can call a macro or a mixin.
//
// The runtime only knows those of the program through the arguments of its generic functions.
private func isKnownMixin(body: *Body, function: u32)->bool
{
    let program = body.program
    let holder  = ref program.symbols[program.function(function).container]
    if holder.kind == .Block and not isInside(body, cast(u32, holder.value.count))
    {
        return false
    }

    return program.instance != 0 or
           not program.units[body.unit].isOwn or
           program.units[program.function(function).unit].isOwn
}

// Returns whether the code being checked is the one of a function, or of a function declared inside it.
//
// What a body declares has no name elsewhere. Counting it there would make the verdict on a function depend on the bodies checked before it.
private func isInside(body: *const Body, function: u32)->bool
{
    let program = body.program
    var item    = body.function
    while item != function
    {
        if item == NoValue
        {
            return false
        }

        let info      = deref program.function(item)
        let container = info.bindings != 0
                        ? program.generics[program.instances[info.bindings - 1].generic].parent
                        : info.container
        let holder    = ref program.symbols[container]
        if holder.kind != .Block
        {
            return false
        }

        item = cast(u32, holder.value.count)
    }

    return true
}

// Returns what a call names, without the generic arguments given to it.
func calleeOf(tree: *const SyntaxTree, call: NodeId)->NodeId
{
    let callee = tree.child(call, Slot.CallExpr.Callee)
    return tree.kindOf(callee) == .GenericArgListExpr ? tree.child(callee, Slot.GenericArgListExpr.What) : callee
}

// Returns the macros and the mixins that a node calls by name, one after the other from `start`.
func nextMixin(body: *Body, node: NodeId, start: u64)->u64
{
    let program = body.program
    let tree    = body.tree()
    if program.mixins.isEmpty() or tree.kindOf(node) != .CallExpr
    {
        return Swag.U64.Max
    }

    var callee = calleeOf(tree, node)

    switch tree.kindOf(callee)
    {
    case .MemberAccessExpr:     callee = tree.child(callee, Slot.MemberAccessExpr.Name)
    case .AutoMemberAccessExpr: callee = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
    default: break
    }

    let name  = tree.kindOf(callee) == .Identifier ? body.nameOf(callee) : 0_u32
    let known = name == 0 ? null : program.firstMixins.tryFind(name)
    var index = known == null ? Swag.U64.Max : cast(u64, known.value)
    while index != Swag.U64.Max and (index < start or not isKnownMixin(body, program.mixins[index].function))
    {
        index = program.mixins[index].next
    }

    return index
}

// ------------------------------------------------------------------------------------------------
// Functions declared inside another one

// Remembers the names around a function that a body declares.
func captureNames(body: *Body, node: NodeId, container: SymbolId)
{
    let program = body.program
    var known   = Capture{
        unit: body.unit,
        node: node,
        container: container,
        expansion: body.expansion,
        number: program.expansion,
        view: body.view}
    if body.locals.isEmpty()
    {
        return
    }

    startExpansions(body)

    // Using one of them is an error of its own, which the function tells when it is lowered.
    markNames(body, node)
    for local in body.locals where local.value.kind == .Code
    {
        let code = body.codes[local.value.first]
        let site = siteOf(body)
        enterSite(body, ref code.site)
        let views = body.views.count
        openView(body, code.site.resume, code.site.view)
        markNames(body, code.node)
        enterSite(body, ref site)
        body.views.resize(views)
    }

    known.locals     = body.locals
    known.views      = body.views
    known.expansions = body.expansions
    known.codes      = body.codes
    known.sites      = body.sites
    for ref local, i in known.locals
    {
        // A value that is known has no place in a function.
        let isKept = local.value.kind == .Code or local.value.isKnown() and local.value.flags & (OperandFlags.Constant | .Parameter)
        local.isOuter         = not isKept
        local.isOwner         = false
        local.isUsed          = true
        body.locals[i].isUsed = body.locals[i].isUsed or isKept
    }

    program.captures.add(#move known)
}

// Returns the place of the names around a function, or `Swag.U64.Max` when it sees none.
private func findCapture(program: *const Program, info: FunctionInfo)->u64
{
    if program.captures.isEmpty()
    {
        return Swag.U64.Max
    }

    let container = info.bindings != 0
                    ? program.generics[program.instances[info.bindings - 1].generic].parent
                    : info.container
    if program.symbols[container].kind != .Block
    {
        return Swag.U64.Max
    }

    for i in reversed(program.captures.count)
    {
        let known = ref program.captures[i]
        if known.node == info.node and known.unit == info.unit and known.container == container
        {
            return i
        }
    }

    return Swag.U64.Max
}

// Returns the number of the expansion that declares a function, or zero.
func expansionAround(program: *const Program, info: FunctionInfo)->u32
{
    let place = findCapture(program, info)
    return place == Swag.U64.Max ? 0 : program.captures[place].number
}

// Gives a function the names around its declaration.
func openCapture(body: *Body, info: FunctionInfo)
{
    let program = body.program
    let place   = findCapture(program, info)
    if place == Swag.U64.Max
    {
        return
    }

    let known = ref program.captures[place]
    body.locals     = known.locals
    body.captured   = known.locals.count
    body.scopeStart = body.captured
    body.views      = known.views
    body.view       = known.view
    body.expansions = known.expansions
    body.codes      = known.codes
    body.sites      = known.sites

    // The function takes the first place, and the one around it goes last.
    let last  = cast(u32, body.expansions.count)
    let first = body.expansions[0]
    body.expansions.add(first)
    for ref item, j in body.expansions
    {
        item.caller         = item.caller == 0 and j != last ? last : item.caller
        item.site.expansion = item.site.expansion == 0 ? last : item.site.expansion

        // Whatever leaves the code around can only leave this function.
        item.target     = 0
        item.returnType = info.returnType
    }

    body.expansions[last].caller = 0
    for ref code in body.codes
    {
        code.site.expansion = code.site.expansion == 0 ? last : code.site.expansion
    }

    for ref site in body.sites
    {
        site.expansion = site.expansion == 0 ? last : site.expansion
    }

    // An error in the code of a macro tells where the macro was called.
    program.expansion = known.number
    body.builder.markExpansion(known.number)
    body.expansions[0] = Expansion{
        function: body.function,
        unit: body.unit,
        receiver: body.receiver,
        returnType: body.returnType,
        looseFloat: body.looseFloat,
        propagates: body.propagates,
        instance: program.instance,
        number: known.number}
}

// Reports a function that uses a variable of the one that declares it.
func rejectOuter(body: *Body, index: u32, node: NodeId)->Operand
{
    let local   = ref body.locals[index - 1]
    let id      = local.isParam and local.isExpanded ? DiagnosticId.SemaErrLocalFunctionExpansionParameter : .SemaErrLocalFunctionOuterScopeVariable
    let name    = body.program.names.get(local.name)
    let isMacro = id == .SemaErrLocalFunctionExpansionParameter
    let info    = deref body.program.function(body.function)
    let token   = local.token
    let unit    = local.source
    if id == .SemaErrLocalFunctionOuterScopeVariable and not info.canCapture and not local.isCapture
    {
        // The next ones would be the same mistake.
        if body.hasOuter
        {
            return Operand.error()
        }

        body.hasOuter = body.program.quiet == 0
    }

    // The code that a macro was given can be in a function that the macro declares.
    let around = body.program.expansion
    body.program.expansion = around != 0 ? around : expansionAround(body.program, info)
    defer body.program.expansion = around
    body.report((info.canCapture or local.isCapture) and not isMacro ? .SemaErrClosureCaptureMissing : id, node, {"sym", name})
    if not isMacro and token != NoToken
    {
        if not info.canCapture
        {
            noteFunction(body, info)
        }

        body.program.reportToken(unit, .SemaNoteCaptureSourceDeclaredHere, token, {"sym", name})
    }

    return Operand.error()
}

// Adds to an error the calls to the macros whose code it is in.
func noteExpansions(program: *Program)
{
    var next = program.expansion
    for _ in 4
    {
        if next == 0
        {
            return
        }

        let call        = program.expansionCalls[next - 1]
        let info        = ref program.functions[call.function]
        let what        = info.attributes.flags & .Mixin ? "mixin" : "macro"
        let name        = program.simpleName(info.symbol)
        var first, last = 0_u32
        program.extentOf(call.unit, call.node, ref first, ref last)
        program.note(call.unit, .SemaNoteExpansionInvokedHere, first, last, {"what", what}, {"sym", name})
        next = call.outer
    }
}
