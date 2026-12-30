#global internal
#global namespace Semantic

using Core

// Handles the statements among declarations that wait for every name: `using`, conditions, implementation blocks and
// mixins.

// Handles the statements that waited for every name to be collected.
//
// A `using` adds names to a scope, an implementation block adds some to a type, and a condition can
// use any of them. Each of them can add more of the others.
func flushPostponed(program: *Program)
{
    // An instance that is asked for in the meantime adds its own statements to the others.
    if program.isFlushing or program.openStructs != 0 or program.postponed.isEmpty() and program.waitingUsings.isEmpty()
    {
        return
    }

    program.isFlushing = true
    var block, condition, checked = 0_u64
    var isLast = false
    for
    {
        applyUsings(program, isLast)
        while block < program.postponed.count and not isBlock(program, program.postponed[block])
        {
            block += 1
        }

        if block < program.postponed.count
        {
            block += 1

            // The statement can postpone others, which moves the list.
            let item = program.postponed[block - 1]
            collectImpl(program, item)
            continue
        }

        while condition < program.postponed.count and not isCondition(program, program.postponed[condition])
        {
            condition += 1
        }

        if condition < program.postponed.count
        {
            condition += 1
            applyPostponed(program, condition - 1)
            continue
        }

        if not isLast and not program.waitingUsings.isEmpty()
        {
            isLast = true
            continue
        }

        // What is only checked sees every declaration.
        while checked < program.postponed.count and
              (isBlock(program, program.postponed[checked]) or isCondition(program, program.postponed[checked]))
        {
            checked += 1
        }

        if checked == program.postponed.count
        {
            break
        }

        checked += 1
        applyPostponed(program, checked - 1)
    }

    program.postponed.clear()
    program.isFlushing = false
}

private func applyPostponed(program: *Program, index: u64)
{
    let item = program.postponed[index]
    if item.state == .Waiting and isCondition(program, item)
    {
        discard applyCondition(program, index)
    }
    else if item.state == .Waiting
    {
        program.postponed[index].state = .Running
        applyStatement(program, item)
        program.postponed[index].state = .Done
    }
}

// Tells what the conditions of a type say about the copy of its values.
enum CopyVerdict
{
    Told       // Its declarations are all known
    Allows     // It can be copied, if what is still being decided holds
    Denies     // It cannot be copied, but its declarations are not all known
}

// Applies a condition, and tells whether its outcome allows the copy of the type around.
//
// The outcome can depend on the condition itself, as for a list whose elements hold lists of the same type: it
// is copyable when nothing else prevents it. What was found with such a guess, for another condition than
// the outermost one, is not kept.
private func applyCondition(program: *Program, index: u64)->CopyVerdict
{
    let item = program.postponed[index]
    if item.state == .Done
    {
        return .Told
    }

    if item.state == .Running
    {
        for place, i in program.conditions where place == item.parent
        {
            program.assumed = Math.min(program.assumed, i)
            break
        }

        return .Allows
    }

    let outer   = enterDeclaration(program, item.parent)
    let assumed = program.assumed
    let isBusy  = program.infos.isBusy
    let place   = program.conditions.count
    defer leaveDeclaration(program, outer)
    program.assumed      = Swag.U64.Max
    program.infos.isBusy = false
    program.postponed[index].state = .Running
    program.conditions.add(item.parent)
    let branch = chooseBranch(program, item)
    program.conditions.removeBack()
    program.infos.isBusy = isBusy
    if program.assumed < place
    {
        program.postponed[index].state = .Waiting
        program.assumed = Math.min(program.assumed, assumed)
        return declaresCopy(program, item.unit, branch) ? .Allows : .Denies
    }

    program.assumed = assumed
    program.postponed[index].state = .Done
    if branch != 0
    {
        collect(program, item.unit, item.parent, branch, item.before, item.traits)
    }

    return .Told
}

// Returns whether the declarations that a condition selects hold the function that copies a value.
private func declaresCopy(program: *Program, unit: u32, branch: NodeId)->bool
{
    let tree = program.treeOf(unit)
    var nodes: Array!{u32}
    nodes.add(branch)
    while not nodes.isEmpty()
    {
        let node = nodes.popBack()
        if tree.kindOf(node) == .FunctionDecl
        {
            if program.tokenText(unit, tree.child(node, Slot.FunctionDecl.Name)) == "opPostCopy"
            {
                return true
            }
        }
        else if node != 0
        {
            tree.children(node, ref nodes)
        }
    }

    return false
}

// Declares what a condition tells a struct to hold, and tells what cannot be known yet.
//
// A condition can ask whether the struct that holds this one can be copied, before its fields are all known.
func applyConditions(program: *Program, owner: SymbolId)->CopyVerdict
{
    var result = CopyVerdict.Told
    var i      = 0_u64
    while i < program.postponed.count
    {
        let item = program.postponed[i]
        if item.parent == owner and item.state != .Done and isCondition(program, item)
        {
            let told = program.openStructs != 0 ? CopyVerdict.Allows : applyCondition(program, i)
            result = told == .Told or result == .Allows ? result : told
        }

        i += 1
    }

    return result
}

private func isCondition(program: *Program, item: Postponed)->bool
{
    let kind = program.treeOf(item.unit).kindOf(item.node)
    return kind == .CompilerIf or kind == .CompilerSwitch or kind == .File
}

// Applies the statements postponed from the place `first`, which only a library adds.
//
// A condition can declare what an implementation block uses, so it goes first. What is only checked goes last.
// A condition whose outcome depends on one that is being applied waits for the statements around.
func collectBlocks(program: *Program, first: u64)
{
    var tried: Array!{u64}
    for
    {
        var chosen = Swag.U64.Max
        var rank   = 3
        for i in first until program.postponed.count
        {
            let item = program.postponed[i]
            let next = isCondition(program, item) ? 0 : isBlock(program, item) ? 1 : 2
            if next < rank and item.state == .Waiting and (next != 0 or not tried.contains(i))
            {
                chosen = i
                rank   = next
            }
        }

        if chosen == Swag.U64.Max
        {
            break
        }

        if rank == 1
        {
            let item = program.postponed[chosen]
            program.postponed[chosen].state = .Done
            collectImpl(program, item)
            continue
        }

        if rank == 0
        {
            tried.add(chosen)
        }

        applyPostponed(program, chosen)
    }

    for i in reversed(program.postponed.count)
    {
        if i < first
        {
            break
        }

        if program.postponed[i].state == .Done
        {
            program.postponed.removeAt(i)
        }
    }
}

private func isBlock(program: *Program, item: Postponed)->bool
{
    let kind = program.treeOf(item.unit).kindOf(item.node)
    return kind == .Impl or kind == .CallExpr
}

// Adds the content of an implementation block to the scope of its type.
private func collectImpl(program: *Program, item: Postponed)
{
    let tree = program.treeOf(item.unit)
    if tree.kindOf(item.node) == .CallExpr
    {
        collectMixin(program, item)
        return
    }

    let last = tree.child(item.node, Slot.Impl.For)
    let name = last != 0 ? last : tree.child(item.node, Slot.Impl.Name)

    var body  = Body.forConstants(program, item.unit, item.parent)
    let found = evaluate(ref body, name)
    if found.kind == .Generic
    {
        addGenericImpl(program, found.first, item)
        return
    }

    if found.kind == .Scope
    {
        // An implementation of what is no interface says so first.
        let goal    = last == 0 ? Operand{} : evaluate(ref body, tree.child(item.node, Slot.Impl.Name))
        let isShape = goal.kind == .Type and program.types.kindOf(goal.type) == .Interface
        if last == 0 or isShape
        {
            program.report(item.unit, .SemaErrImplNotStruct, name, {"sym", program.names.get(program.symbols[found.first].name)}, {"a-sym-fam", "a namespace"})
            return
        }
    }

    if last != 0 and not isInterfaceNamed(ref body, tree.child(item.node, Slot.Impl.Name))
    {
        return
    }

    let type = resolveType(ref body, name)
    let kind = program.types.kindOf(type)
    if type == Native.Invalid
    {
        return
    }

    if kind != .Struct and (kind != .Enum or last != 0)
    {
        let family = kind == .Enum ? "an enum" : "not a struct or an enum"
        program.report(item.unit, .SemaErrImplNotStruct, name, {"sym", program.typeName(type)}, {"a-sym-fam", family})
        return
    }

    let owner = kind == .Struct ? program.types.structOf(type).symbol : program.types.enumOf(type).symbol
    if program.symbols[owner].unit == 0 and program.units[item.unit].isOwn and item.unit != 0
    {
        // Every program has its own form of the types that the code of the compiler uses.
        return
    }

    addImplementation(program, owner, item.unit)
    let place = last != 0 ? addInterfaceImpl(program, owner, item) : owner
    if place == 0
    {
        return
    }

    collectAll(program, item.unit, place, tree.childList(item.node, Slot.Impl.Children), item.before, item.traits)
}

// Declares what a mixin called among declarations holds, as if it was written there.
private func collectMixin(program: *Program, item: Postponed)
{
    let tree  = program.treeOf(item.unit)
    var body  = Body.forConstants(program, item.unit, item.parent)
    let found = evaluate(ref body, tree.child(item.node, Slot.CallExpr.Callee))
    if found.isError()
    {
        return
    }

    let index = found.kind == .Functions ? program.symbols[found.first].index : 0_u32
    if found.kind != .Functions or
       not (program.function(index).attributes.flags & .Mixin) or
       program.function(index).generic != 0
    {
        discard body.unsupported(item.node, "this declaration")
        return
    }

    resolveSignature(program, index)
    let info   = deref program.function(index)
    let list   = tree.childList(item.node, Slot.CallExpr.Arguments)
    let source = program.treeOf(info.unit)
    var names: Array!{NameId}
    if list.count != info.paramCount
    {
        discard body.unsupported(item.node, "the default arguments of a mixin that declares")
        return
    }

    // What the mixin checks sees the arguments.
    var place = item.parent
    if list.count != 0
    {
        place = program.declare({kind: .Block, state: .Done, parent: item.parent, unit: info.unit, type: program.symbols[item.parent].type})
    }

    for node, i in list
    {
        let param = deref ref program.params[info.firstParam + i]
        if tree.kindOf(node) == .NamedArgument or program.types.kindOf(param.type) == .Code
        {
            discard body.unsupported(node, "this argument of a mixin that declares")
            return
        }

        var value = requireKnown(ref body, evaluateInitial(ref body, node, param.type, param.name), node)
        if value.isError()
        {
            return
        }

        value.flags |= .Constant
        names.add(param.name)
        discard program.declare({
            kind: .Constant,
            state: .Done,
            name: param.name,
            parent: place,
            unit: info.unit,
            token: param.token,
            type: value.type,
            value: value})
    }

    var previous = item.before
    for child in source.listOf(bodyOf(program, info), 0)
    {
        let isCheck = source.kindOf(child) == .CompilerDiagnostic
        if not isCheck and namesOne(program, info.unit, child, ref names)
        {
            discard body.unsupported(item.node, "a mixin that declares with its arguments")
            return
        }

        collect(program, info.unit, isCheck ? place : item.parent, child, previous, item.traits)
        previous = child
    }
}

// Tells whether some code uses one of these names.
private func namesOne(program: *Program, unit: u32, node: NodeId, names: *const Array!{NameId})->bool
{
    let tree = program.treeOf(unit)
    if names.isEmpty() or node == 0
    {
        return false
    }

    if tree.kindOf(node) == .Identifier
    {
        return names.contains(program.nameOf(unit, tree.node(node).token))
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where namesOne(program, unit, child, names)
    {
        return true
    }

    return false
}

// Returns what evaluates the constants of a postponed statement.
private func bodyOf(program: *Program, item: *const Postponed)->Body
{
    var result = Body.forConstants(program, item.unit, item.parent)
    result.checks   = item.traits.attributes.checks
    result.warnings = item.traits.attributes.warnings
    return result
}

// Applies a top-level `#static if` or `#assert`.
private func applyStatement(program: *Program, item: Postponed)
{
    let tree = program.treeOf(item.unit)
    var body = bodyOf(program, ref item)
    if tree.kindOf(item.node) == .CompilerDiagnostic
    {
        // The host has judged it already: the shaders of a program are lowered from all of its sources.
        if not program.machine.isDevice or program.isShaderText
        {
            checkCompilerDiagnostic(ref body, item.node)
        }
    }
    else
    {
        collect(program, item.unit, item.parent, item.node, item.before, item.traits)
    }
}

// Returns what a top-level `#static if` or `#static switch` selects, or zero.
private func chooseBranch(program: *Program, item: Postponed)->NodeId
{
    let tree = program.treeOf(item.unit)
    var body = bodyOf(program, ref item)
    if tree.kindOf(item.node) == .File
    {
        applyFile(ref body, item)
        return 0
    }

    program.choosing += 1
    defer program.choosing -= 1

    var branch = item.node
    while tree.kindOf(branch) == .CompilerIf or tree.kindOf(branch) == .CompilerSwitch
    {
        if tree.kindOf(branch) == .CompilerSwitch
        {
            branch = chooseSection(ref body, branch)
            continue
        }

        let chosen = evaluateStaticCondition(ref body, tree.child(branch, Slot.CompilerIf.Condition))
        branch = tree.child(branch, chosen ? Slot.CompilerIf.Then : Slot.CompilerIf.Else)
    }

    return branch
}

// Evaluates a condition that decides what is declared.
func evaluateDeclarationCondition(body: *Body, condition: NodeId)->bool
{
    body.program.choosing += 1
    defer body.program.choosing -= 1
    return evaluateStaticCondition(body, condition)
}

// Collects the declarations of a source that starts with conditions, when they are all true.
private func applyFile(body: *Body, item: Postponed)
{
    let tree = body.tree()
    let mode = cast(u32, cast(u8, GlobalMode.If))
    for child in tree.childList(item.node, Slot.File.Globals)
    {
        if tree.child(child, Slot.CompilerGlobal.Mode) == mode and
           not evaluateDeclarationCondition(body, tree.child(child, Slot.CompilerGlobal.What))
        {
            let unit = ref body.program.units[item.unit]
            unit.isSkipped = true
            if unit.messages == null
            {
                // Who reads the syntax after this program is told too. Several programs only read the one that they share.
                unit.syntax.tokens.skipped = true
            }

            return
        }
    }

    collectUsings(body.program, item.unit, item.parent, item.node, item.traits)
    let children = tree.childList(item.node, Slot.File.Children)
    collectAll(body.program, item.unit, item.parent, children, 0, item.traits)
}
