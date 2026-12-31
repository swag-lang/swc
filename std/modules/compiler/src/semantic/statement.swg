#global internal
#global namespace Semantic

using Core

// Checks a statement and writes its code.
func lowerStatement(body: *Body, node: NodeId)
{
    let mark          = body.defers.count
    let extent        = body.builder.extent
    let first         = body.builder.target.code.count
    let isDiscardable = body.isDiscardable
    body.builder.openScope(false)
    lowerAlone(body, node)
    finishTemporaries(body, mark)
    body.builder.closeScopes(extent, first, body.builder.isStrict and node != 0 ? positionOf(body.program, body.unit, node) : 0)

    // A call that fails runs the deferred statements, which say nothing about it.
    body.isDiscardable = isDiscardable
}

private func lowerAlone(body: *Body, node: NodeId)
{
    let tree = body.tree()
    if node == 0
    {
        return
    }

    body.locate(node)
    let kind = tree.kindOf(node)
    switch kind
    {
    case .ConstraintBlock:
        lowerBlock(body, tree.childList(node, Slot.ConstraintBlock.Children))

    case .EmbeddedBlock:
        lowerBlock(body, tree.childList(node, Slot.EmbeddedBlock.Children))

    case .SingleVarDecl, .MultiVarDecl, .VarDeclList:
        lowerVariables(body, node)

    case .VarDeclDestructuring:
        lowerPatternDeclaration(body, node)

    case .AssignStmt:
        lowerAssignment(body, node)

    case .IfStmt:
        lowerIf(body, node)

    case .IfVarDecl:
        let tree = body.tree()
        lowerBinding(body,
                     tree.child(node, Slot.IfVarDecl.Var),
                     tree.child(node, Slot.IfVarDecl.Where),
                     tree.child(node, Slot.IfVarDecl.Then),
                     tree.child(node, Slot.IfVarDecl.Else))

    case .WhileStmt:
        lowerWhile(body, node)

    case .WhileVarDecl:
        lowerWhileVariable(body, node)

    case .InfiniteLoopStmt:
        lowerForever(body, node)

    case .ForCStyleStmt:
        lowerForStyle(body, node)

    case .ForStmt, .ForeachStmt:
        lowerFor(body, node)

    case .SwitchStmt:
        lowerSwitch(body, node)

    case .BreakStmt, .ScopedBreakStmt, .ContinueStmt:
        lowerJump(body, node)

    case .FallThroughStmt:
        lowerFallThrough(body, node)

    case .UnreachableStmt:
        body.isAssumed = body.isAssumed or not body.has(.Unreachable)
        if not body.builder.isDead and body.has(.Unreachable)
        {
            // Without its guard, the code goes on with what comes after.
            body.isPast = body.isFollowed and not body.has(.Unreachable)
            if not body.isPast
            {
                body.builder.trap(.Unreachable)
            }
        }

    case .ReturnStmt:
        lowerReturn(body, node, tree.child(node, Slot.ReturnStmt.Value))

    case .DeferStmt:
        lowerDefer(body, node)

    case .ScopeStmt:
        lowerScope(body, node)

    case .WithStmt, .WithVarDecl:
        lowerWith(body, node)

    case .DiscardExpr:
        for child in tree.childList(node, Slot.DiscardExpr.Values)
        {
            body.isDiscarding = tree.kindOf(child) == .ErrorManagementExpr
            let value = evaluate(body, child)
            body.isDiscarding = false
            let isName = value.kind == .Type or value.kind == .Generic or value.kind == .Scope
            if not value.isValue() and value.kind != .Nothing and not isName
            {
                // A function that is only named was perhaps meant to be called.
                discard rejectNonValue(body, value, child)
            }
            else if body.builder.isStrict and (value.kind == .Place or value.kind == .Value)
            {
                body.builder.markUse(value.first, value.kind == .Place, value.bits)
            }
        }

    case .CompilerDiagnostic:
        checkCompilerDiagnostic(body, node)

    case .CompilerIf:
        lowerStaticIf(body, node)

    case .CompilerSwitch:
        lowerChosen(body, chooseSection(body, node))

    case .FunctionDecl, .StructDecl, .UnionDecl, .EnumDecl, .AliasDecl, .InterfaceDecl, .Impl:
        lowerDeclaration(body, node)

    case .AttributeList:
        lowerAttributed(body, node)

    case .UsingDecl:
        let program = body.program
        program.waitingUsings.add({body.unit, blockSymbol(body), node})
        applyUsings(program, true)

    case .IntrinsicInit:
        lowerInit(body, node)

    case .IntrinsicDrop:
        lowerHookCall(body, .Drop, node)

    case .IntrinsicPostCopy:
        lowerHookCall(body, .PostCopy, node)

    case .IntrinsicPostMove:
        lowerHookCall(body, .PostMove, node)

    case .FailExpr:
        lowerFail(body, node)

    case .ErrorManagementStmt:
        lowerGuarded(body, node)

    case .CompilerFunc:
        if body.operatorOf(node) != .CompilerRun
        {
            discard body.unsupported(node, "this statement")
            return
        }

        collectRun(body, node)

    case .ParallelForStmt:
        lowerParallelFor(body, node)

    case .CompilerCodeBlock:
        discard body.unsupported(node, "this statement")

    default:
        lowerExpression(body, node)
    }
}

// Returns whether an expression is all that a `#run` evaluates, whose result nobody can want.
private func isRunOnly(body: *const Body, node: NodeId)->bool
{
    if body.function == NoValue
    {
        return false
    }

    let info = body.program.function(body.function)
    return info.kind == .Run and body.program.treeOf(info.unit).slot(info.node, 0) == node
}

// Evaluates an expression for what it does.
private func lowerExpression(body: *Body, node: NodeId)
{
    let tree = body.tree()
    body.isDiscardable = false
    let start = body.builder.target.code.count
    let value = evaluate(body, node)
    if value.isError()
    {
        // What was wrong is known, and could also have failed.
        body.failures += 1
        return
    }

    if value.kind != .Nothing and not value.isValue()
    {
        discard rejectNonValue(body, value, node)
        return
    }

    let kind = tree.kindOf(node)
    if value.isValue() and (kind == .CallExpr or kind == .IntrinsicCallExpr or kind == .IntrinsicCall)
    {
        var callee = kind == .CallExpr ? tree.child(node, Slot.CallExpr.Callee) : node
        if tree.kindOf(callee) == .MemberAccessExpr
        {
            callee = tree.child(callee, Slot.MemberAccessExpr.Name)
        }

        let name      = body.textOf(callee)
        let intrinsic = IntrinsicKind.fromName(name)
        let isUpdate  = intrinsic >= .AtomicAdd and intrinsic <= .AtomicXor and intrinsic != .AtomicGet
        if kind == .CallExpr ? body.isDiscardable or isRunOnly(body, node) : isUpdate
        {
            return
        }

        // `#run f()` is run for what it does.
        let info = body.function != NoValue ? body.program.function(body.function) : null
        if info != null and info.kind == .Run and tree.slot(info.node, 0) == node
        {
            return
        }

        if not callsFailed(body, start)
        {
            discard body.rejectCall(.SemaErrReturnValueMustBeUsed, node, {"sym", name})
        }
    }
}

// Checks the statements of a block, which has its own names.
func lowerBlock(body: *Body, children: [..] const u32)
{
    let mark = openScope(body)
    lowerList(body, children)
    closeScope(body, mark)
}

func lowerList(body: *Body, children: [..] const u32)
{
    var isTaken = false
    let outer   = body.statements
    let isEarly = body.isBeforeMore
    defer body.statements = outer
    defer body.isBeforeMore = isEarly
    body.statements = children
    for child, i in children
    {
        if isTaken
        {
            // It was given to the call before it.
            isTaken = false
            continue
        }

        let wasDead = body.builder.isDead
        if i + 1 < children.count and followsCall(body, child, children[i + 1])
        {
            isTaken       = true
            body.trailing = children[i + 1]
        }

        body.isFollowed   = i + 1 < children.count
        body.isBeforeMore = isEarly or body.isFollowed
        body.isPast       = false
        let errors        = body.program.errors
        lowerStatement(body, child)
        if i != 0 and not wasDead and body.program.errors == errors
        {
            warnLostCall(body, children[i - 1], child)
        }

        if isTaken and body.trailing != 0
        {
            // An intrinsic takes no block.
            body.report(.SemaErrBlockAfterCallNotCode, body.trailing)
            markNames(body, body.trailing)
        }

        body.trailing = 0
        body.before   = child
        let isPast = body.isPast or body.builder.isDead and not wasDead
        body.isPast = false

        // The code given to a call is a part of it.
        let next = i + (isTaken ? 2 : 1)
        if isPast and next < children.count
        {
            warnUnreachable(body, child, children[next])
        }
    }
}

// Returns whether a node is code given to the call that the statement before it makes.
private func followsCall(body: *Body, statement, node: NodeId)->bool
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind != .CompilerCodeBlock and (kind != .EmbeddedBlock or tree.node(node).flags & NodeFlag.BlockTrailing == 0)
    {
        return false
    }

    var item = statement
    for
    {
        switch tree.kindOf(item)
        {
        case .CallExpr, .IntrinsicCallExpr:
            body.trailingCall = item
            return true

        case .ErrorManagementStmt, .ErrorManagementExpr:
            item = tree.slot(item, 0)

        case .DiscardExpr:
            let values = tree.listOf(item, 0)
            if values.count != 1
            {
                return false
            }

            item = values[0]

        default:
            return false
        }
    }

    return false
}

// Remembers what a block must restore at its end.
struct ScopeMark
{
    locals:     u64          // Number of names outside
    defers:     u64          // Number of `defer` statements outside
    subjects:   u64          // Number of `with` values outside
    scopeStart: u64          // First name of the block around
    parent:     SymbolId     // Scope of declarations around
    before:     NodeId       // Node that precedes the block
    extent:     u32          // Scope around, for the analysis of the views
    room:       u32          // Block around, for the same
    first:      u64          // Its first instruction, for the same
}

// Starts a block.
func openScope(body: *Body)->ScopeMark
    where ends body.builder.marks.scopes
{
    let mark = ScopeMark{
        locals: body.locals.count,
        defers: body.defers.count,
        subjects: body.subjects.count,
        scopeStart: body.scopeStart,
        parent: body.parent,
        before: body.before,
        extent: body.builder.extent,
        room: body.builder.room,
        first: body.builder.target.code.count}

    body.builder.openScope(true)

    // The names of the parameters stay in the block of the body, which cannot hide them.
    if body.locals.count != 0 and not body.locals.back().isParam
    {
        body.scopeStart = body.locals.count
    }

    return mark
}

// Ends a block: runs its `defer` statements and forgets its names.
func closeScope(body: *Body, mark: ScopeMark)
{
    runDefers(body, mark.defers, true)
    body.defers.resize(mark.defers)
    body.dropLocals(mark.locals)
    body.subjects.resize(mark.subjects)
    body.scopeStart   = mark.scopeStart
    body.parent       = mark.parent
    body.before       = mark.before
    body.builder.room = mark.room
    body.builder.closeScopes(mark.extent, mark.first)
}

// Checks what follows a list of attributes in a body.
private func lowerAttributed(body: *Body, node: NodeId)
{
    let tree = body.tree()
    var what = tree.child(node, Slot.AttributeList.Body)
    while tree.kindOf(what) == .AttributeList
    {
        what = tree.child(what, Slot.AttributeList.Body)
    }

    switch tree.kindOf(what)
    {
    case .FunctionDecl, .StructDecl, .UnionDecl, .EnumDecl, .AliasDecl, .InterfaceDecl, .Impl:
        lowerDeclaration(body, node)
        return

    default:
        break
    }

    let checks   = body.checks
    let warnings = body.warnings
    let isStrict = body.isStrictFloat
    let isLocal  = tree.kindOf(what) == .SingleVarDecl or
                   tree.kindOf(what) == .MultiVarDecl or
                   tree.kindOf(what) == .VarDeclDestructuring
    let target = isLocal ? AttributeTarget.Local : .Block
    let read   = readAttributes(body.program, body.unit, node, target, {checks: checks, warnings: warnings}, body.parent)
    body.checks   = read.checks
    body.warnings = read.warnings
    let unasked = body.builder.unasked
    let isProven = body.builder.isStrict and
                   body.function < body.program.functions.count and
                   provesTests(body.program, ref body.program.functions[body.function])
    if isProven
    {
        // The proof reads each test. Those that the configuration and the attributes do not ask for leave the program after it.
        let asked = readAttributes(body.program, body.unit, node, target, {checks: checks & ~unasked, warnings: warnings}, body.parent).checks
        if not (read.flags & .Trusted)
        {
            body.checks |= checks & ProvenChecks
        }

        body.builder.unasked = body.checks & ~asked
    }

    let isRounded = read.flags & .StrictFloat != .Zero and body.program.machine.isDevice
    if isRounded
    {
        body.isStrictFloat = true
    }
    else if read.flags & .StrictFloat
    {
        // The machine code follows one rule in a whole function.
        body.builder.target.isStrictFloat = true
        body.isStrictFloat = true
    }

    let first = body.builder.target.code.count
    let marks = body.builder.isStrict ? body.builder.marks.strict.count : 0
    let uses  = body.localUses
    let trust = body.isTrusted
    body.isTrusted = trust or read.flags & .Trusted != .Zero
    body.localUses = isLocal and body.builder.isStrict ? read.uses : 0
    lowerStatement(body, tree.child(node, Slot.AttributeList.Body))
    body.localUses = uses
    body.isTrusted = trust
    if isRounded
    {
        roundFloats(body.builder.target.code.toSlice()[first until body.builder.target.code.count])
    }

    if body.builder.isStrict and read.flags & .Trusted
    {
        body.builder.marks.strict.add(StrictMark{.Trusted, cast(u32, first), cast(u32, body.builder.target.code.count), cast(u32, marks), 0})
    }

    body.checks          = checks
    body.builder.unasked = unasked
    body.warnings        = warnings
    body.isStrictFloat = isStrict
}

// Declares a function, a type or an alias inside a body.
private func lowerDeclaration(body: *Body, node: NodeId)
{
    let program = body.program
    let tree    = body.tree()
    if tree.kindOf(node) == .AliasDecl
    {
        // Another name for a variable is not a declaration of the program.
        var target = tree.child(node, Slot.AliasDecl.Target)
        target = tree.kindOf(target) == .NamedType ? tree.slot(target, 0) : target
        let index = tree.kindOf(target) == .Identifier ? body.findLocal(body.nameOf(target)) : 0_u32
        if index != 0
        {
            let token = tree.child(node, Slot.AliasDecl.Name)
            let value = useLocal(body, index)
            let added = body.declareLocal(program.nameOf(body.unit, token), token, value)
            added.value.local = index
            added.isUsed      = true
            return
        }
    }

    let parent = blockSymbol(body)
    let first  = program.symbols.count
    var inner  = node
    while tree.kindOf(inner) == .AttributeList
    {
        inner = tree.child(inner, Slot.AttributeList.Body)
    }

    if tree.kindOf(inner) == .FunctionDecl
    {
        captureNames(body, inner, parent)
    }

    let flags = body.isStrictFloat ? AttributeFlags.StrictFloat : .Zero
    collectAll(program, body.unit, parent, [node], body.before, {attributes: {flags: flags, checks: body.checks & ~body.builder.unasked, warnings: body.warnings}})
    flushPostponed(program)
    for i in first until program.symbols.count
    {
        resolveSymbol(program, cast(u32, i))
        completeType(program, program.symbols[i].type)
    }
}

// Returns the scope that holds the declarations of the current block, made for the first one.
func blockSymbol(body: *Body)->SymbolId
{
    let program = body.program
    let holder  = ref program.symbols[body.parent]
    if holder.kind != .Block or
       holder.value.bits != body.scopeStart or
       holder.value.count != body.function
    {
        let mark = Operand{bits: body.scopeStart, count: body.function}
        body.parent = program.declare({kind: .Block, state: .Done, parent: body.parent, unit: body.unit, value: mark})
    }

    return body.parent
}

// Declares a `#run` statement, which runs once, before the program and not where it is written.
private func collectRun(body: *Body, node: NodeId)
{
    let program = body.program
    for ref info in program.functions
    {
        if info.kind == .Run and
           info.node == node and
           info.unit == body.unit and
           body.function != NoValue
        {
            let owner = program.symbols[info.container]
            if owner.kind == .Block and owner.value.count == body.function
            {
                // The code around is written more than once, such as the body of a `defer`.
                return
            }
        }
    }

    let parent = blockSymbol(body)
    captureNames(body, node, parent)
    discard addFunction(program, {
        kind: .Run,
        signatureState: .Done,
        container: parent,
        unit: body.unit,
        node: node,
        before: firstNode(body.tree(), node) - 1,
        returnType: Native.Void,
        attributes: {checks: body.checks & ~body.builder.unasked, warnings: body.warnings}})
}

private func lowerStaticIf(body: *Body, node: NodeId)
{
    let tree   = body.tree()
    let chosen = evaluateStaticCondition(body, tree.child(node, Slot.CompilerIf.Condition))
    lowerChosen(body, tree.child(node, chosen ? Slot.CompilerIf.Then : Slot.CompilerIf.Else))
}

// Lowers the statements that a compile-time condition selects, if there are some.
private func lowerChosen(body: *Body, branch: NodeId)
{
    keepContracts(body)
    let tree = body.tree()
    if tree.kindOf(branch) == .EmbeddedBlock
    {
        // The names it declares belong to the block around.
        let start = body.sectionStart
        body.sectionStart = body.locals.count
        lowerList(body, tree.childList(branch, Slot.EmbeddedBlock.Children))
        for i in body.sectionStart until body.locals.count where body.locals[i].name != 0
        {
            for j in body.scopeStart until body.sectionStart where body.locals[j].name == body.locals[i].name
            {
                body.locals[i].isMany = true
            }
        }

        body.sectionStart = start
        return
    }

    lowerStatement(body, branch)
}

// ------------------------------------------------------------------------------------------------
// Conditions

private func lowerIf(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let condition = tree.child(node, Slot.IfStmt.Condition)
    if tree.kindOf(condition) == .BoolLiteral and body.textOf(condition) == "false"
    {
        lowerHidden(body, tree.child(node, Slot.IfStmt.Then))
        lowerStatement(body, tree.child(node, Slot.IfStmt.Else))
        return
    }

    let yes = body.builder.addBlock()
    let no  = body.builder.addBlock()
    body.keepsParts = true
    discard lowerCondition(body, condition, yes, no)
    let facts = saveFacts(body)
    body.builder.begin(yes)
    applyFacts(body, condition, true)
    lowerBranches(body, tree.child(node, Slot.IfStmt.Then), tree.child(node, Slot.IfStmt.Else), no, ref facts, condition)
}

// Lowers what `if false` never runs. The analysis of the views looks at this code like any other.
private func lowerHidden(body: *Body, node: NodeId)
{
    let builder = ref body.builder
    let hidden  = builder.addBlock()
    let after   = builder.addBlock()
    let facts   = saveFacts(body)
    let known   = builder.firstHidden
    builder.branch(builder.constant(.I8, 0), hidden, after)
    builder.begin(hidden)
    builder.firstHidden = after + 1
    lowerStatement(body, node)
    builder.jump(after)
    builder.firstHidden = known
    restoreFacts(body, ref facts)
    builder.begin(after)
}

// Lowers both branches of an `if`, the first one being already open.
//
// `facts` is what was known before the condition, whose failure proves the opposite of its success.
private func lowerBranches(body: *Body, thenNode, elseNode: NodeId, no: u32, facts: *const FactSet, condition: NodeId)
{
    let builder = ref body.builder
    let after   = builder.addBlock()
    lowerStatement(body, thenNode)
    let isThenDead = builder.isDead
    let thenFacts  = saveFacts(body)
    builder.jump(after)
    restoreFacts(body, facts)
    builder.begin(no)
    if condition != 0
    {
        applyFacts(body, condition, false)
    }

    // A condition that is known at compile time proves no more than another one.
    let isKnown = builder.isDead and elseNode == 0
    lowerStatement(body, elseNode)
    if builder.isDead and not (isKnown and not isThenDead)
    {
        restoreFacts(body, ref thenFacts)
    }
    else if not isThenDead
    {
        mergeFacts(body, ref thenFacts)
    }

    let isReached = not builder.isDead or builder.isReached(after)
    if isReached
    {
        builder.begin(after)
        return
    }

    // Nothing goes on after the statement.
    builder.begin(after)
    builder.isDead = true
}

// Declares the variable of a condition, and goes to `no` when its value is null. Returns the variable
// with the type it is declared with.
func declareBinding(body: *Body, decl: NodeId, isGuarded: bool, no: u32)->Operand
{
    let tree    = body.tree()
    let builder = ref body.builder
    let init    = tree.child(decl, Slot.SingleVarDecl.Init)
    let first   = body.locals.count
    if tree.kindOf(init) == .IsTypeExpr
    {
        let found = lowerTypeTest(body, init, true)
        let token = tree.child(decl, Slot.SingleVarDecl.Name)
        if found.isValue() and found.type == Native.Bool
        {
            discard body.unsupported(init, "a binding of this test")
        }

        let isKept = body.kindOf(found.type) == .Pointer or body.kindOf(found.type) == .Interface
        var held   = isKept ? body.detach(found) : Operand.error()
        held.flags |= .Let
        discard body.declareLocal(body.program.nameOf(body.unit, token), token, held)
    }
    else
    {
        lowerVariables(body, decl)
    }

    if body.locals.count > first and tree.kindOf(init) != .IsTypeExpr
    {
        // The binding itself tells something, even when nothing reads it.
        body.locals.backPtr().isUsed = true
    }

    let local = body.locals.count > first ? body.locals.back().value : Operand.error()
    if local.isValue() and body.program.types.allowsNull(local.type)
    {
        let present = builder.addBlock()
        let test    = testNonZero(body, local)
        builder.branch(body.scalar(test), present, no)
        builder.begin(present)
        if tree.kindOf(init) == .IsTypeExpr
        {
            body.locals.backPtr().value.type = body.program.types.withoutFlags(local.type, .Maybe)
        }
        else
        {
            // The type stays the declared one.
            body.checked.add(addPath(body, 0, cast(u32, body.locals.count)))
        }
    }
    else if local.isValue() and not isGuarded
    {
        body.report(.SemaErrConditionalBindingRequiresWhere, decl, {"type", body.program.typeName(local.type)})
    }

    return local
}

// Declares a name for what it guards: `inner` when its value is not null and meets `constraint`, or zero for none, and
// `other` in the other case. With `isLoop`, this other case leaves the innermost loop.
func lowerBinding(body: *Body, decl, constraint, inner, other: NodeId, isLoop = false)
{
    let tree    = body.tree()
    let builder = ref body.builder
    let mark    = openScope(body)
    let yes     = builder.addBlock()
    let no      = builder.addBlock()
    let init    = tree.child(decl, Slot.SingleVarDecl.Init)
    if tree.kindOf(decl) != .SingleVarDecl or init == 0
    {
        discard body.unsupported(decl, "this conditional binding")
        builder.jump(no)
        builder.begin(yes)
        builder.begin(no)
        closeScope(body, mark)
        return
    }

    let before = saveFacts(body)
    let first  = body.locals.count
    let local  = declareBinding(body, decl, constraint != 0, no)
    var facts  = saveFacts(body)
    if body.locals.count > first
    {
        facts.remove(addPath(body, 0, cast(u32, body.locals.count)))
    }

    if constraint != 0
    {
        discard lowerCondition(body, constraint, yes, no)
    }
    else
    {
        builder.jump(yes)
    }

    // A `where` proves nothing to the code it guards.
    builder.begin(yes)

    let after = builder.addBlock()
    lowerStatement(body, inner)
    let isThenDead = builder.isDead
    let thenFacts  = saveFacts(body)
    builder.jump(after)
    if local.isValue()
    {
        // The value can be null in the other branch, which sees the name too.
        body.locals[first].value.type = local.type
        if tree.kindOf(init) == .IsTypeExpr
        {
            // The name of a pattern only exists where it matches.
            body.locals[first].name = 0
        }
    }

    restoreFacts(body, ref facts)
    forgetChanged(body, constraint)
    builder.begin(no)
    if local.isValue() and body.program.types.allowsNull(local.type)
    {
        forgetPath(body, addPath(body, 0, cast(u32, first + 1)))
    }

    lowerStatement(body, other)
    if isLoop
    {
        let loop = body.jumps.back()
        runDefers(body, loop.defers, false)
        builder.jump(loop.onBreak)
    }

    if builder.isDead
    {
        restoreFacts(body, ref thenFacts)
    }
    else if not isThenDead
    {
        mergeFacts(body, ref thenFacts)
    }

    // What the branches prove ends with the name.
    forgetProofs(body, ref before)

    beginAfter(builder, after)
    closeScope(body, mark)
}

// Begins the block after a statement, which is dead when nothing reaches it.
func beginAfter(builder: *FunctionBuilder, after: u32)
    where ends builder.guards
    where ends builder.marks.ranges
    where ends builder.target.code
{
    let isReached = not builder.isDead or builder.isReached(after)
    builder.begin(after)
    builder.isDead = not isReached
}

// ------------------------------------------------------------------------------------------------
// Leaving

private func insideSwitch(body: *const Body)->bool
{
    for i in body.jumpStart until body.jumps.count
    {
        if body.jumps[i].kind == .Switch
        {
            return true
        }
    }

    return false
}

private func lowerJump(body: *Body, node: NodeId)
{
    let program = body.program
    let kind    = body.tree().kindOf(node)
    let word    = kind == .ContinueStmt ? "continue" : "break"
    var name    = 0_u32
    var i       = body.jumps.count
    if kind == .ScopedBreakStmt
    {
        name = program.nameOf(body.unit, body.tree().child(node, Slot.ScopedBreakStmt.Name))
    }

    while i > body.jumpStart
    {
        i -= 1
        let target = body.jumps[i]
        if target.kind == .Replaced and kind != .ScopedBreakStmt
        {
            if (kind == .ContinueStmt ? target.onContinue : target.onBreak) != NoValue
            {
                lowerReplaced(body, i, kind == .ContinueStmt)
                return
            }

            continue
        }

        let isMatched = kind == .ContinueStmt ? target.kind == .Loop : kind == .BreakStmt ? target.kind != .Named : target.kind == .Named and target.name == name
        if not isMatched
        {
            continue
        }

        if i == 0 and kind == .BreakStmt and target.kind == .Loop and isPartition(body)
        {
            body.report(.SemaErrBreakLeavesParallelFor, node)
            return
        }

        runDefers(body, target.defers, false, isJoined: target.kind == .Switch)
        if target.kind == .Switch
        {
            mergeSection(body, i)
        }

        if kind == .ContinueStmt
        {
            confirmProofs(body, i)
        }

        body.builder.jump(kind == .ContinueStmt ? target.onContinue : target.onBreak)
        return
    }

    if body.isDeferring and body.jumpStart != 0
    {
        body.report(.SemaErrControlFlowLeavesDefer, node, {"tok", word})
        return
    }

    let innermost = body.jumps.count > body.jumpStart ? body.jumps.back() : JumpScope{}
    let isInScope = body.jumps.count > body.jumpStart and innermost.kind == .Named
    if kind == .ScopedBreakStmt
    {
        let token = body.tree().child(node, Slot.ScopedBreakStmt.Name)
        program.reportToken(body.unit, .SemaErrUnknownScopeName, token, {"sym", program.names.get(name)})
    }
    else if isInScope and innermost.name != 0 and kind == .BreakStmt
    {
        body.report(.SemaErrBreakTargetsScope, node, {"sym", program.names.get(innermost.name)})
        noteScope(body, ref innermost)
    }
    else if isInScope
    {
        body.report(kind == .BreakStmt ? .SemaErrBreakTargetsScope : .SemaErrContinueInScope, node)
        noteScope(body, ref innermost)
    }
    else if kind == .BreakStmt
    {
        body.report(.SemaErrBreakOutsideBreakable, node)
    }
    else
    {
        body.report(insideSwitch(body) ? .SemaErrContinueNotInLoop : .SemaErrContinueOutsideBreakable, node)
    }
}

// Goes on in the next section of the innermost `switch`.
private func lowerFallThrough(body: *Body, node: NodeId)
{
    var i = body.jumps.count
    while i > body.jumpStart and body.jumps[i - 1].kind == .Named
    {
        i -= 1
    }

    if i == body.jumpStart or body.jumps[i - 1].kind == .Loop
    {
        body.report(.SemaErrFallthroughOutsideSwitchCase, node)
        return
    }

    let target = body.jumps[i - 1]
    if target.onNext == NoValue or body.isBeforeMore
    {
        body.report(.SemaErrFallthroughNotLastStmt, node)
        return
    }

    runDefers(body, target.defers, false)
    body.builder.jump(target.onNext)
}

// Returns `valueNode`, or nothing when it is zero.
func lowerReturn(body: *Body, node, valueNode: NodeId)
{
    let program = body.program
    let type    = body.returnType
    let builder = ref body.builder
    if body.expansion != 0 and body.expansions[body.expansion].target != 0
    {
        leaveExpansion(body, node, valueNode)
        return
    }

    if body.isDeferring
    {
        body.report(.SemaErrControlFlowLeavesDefer, node, {"tok", "return"})
        return
    }

    if isPartition(body)
    {
        body.report(.SemaErrReturnLeavesParallelFor, node)
        return
    }

    if body.isInferring
    {
        let value = valueNode == 0 ? Operand.nothing() : settle(body, evaluateValue(body, valueNode, type), valueNode)
        body.returnType = type == Native.Invalid ? value.type : type
        builder.isDead  = true
        return
    }

    if type == Native.Invalid and valueNode != 0
    {
        // The type of the result was refused.
        discard evaluateQuietly(body, valueNode)
        builder.isDead = true
        return
    }

    let info = deref program.function(body.function)
    let name = info.symbol != 0 ? program.simpleName(info.symbol) : ""
    if info.attributes.flags & .NoReturn and node != valueNode
    {
        body.report(.SemaErrNoreturnReturn, node, {"sym", name})
        builder.trap(.Unreachable)
        return
    }

    if valueNode == 0
    {
        if type != Native.Void and type != Native.Invalid
        {
            body.report(.SemaErrReturnMissingValue, node, {"requested-type", program.typeName(type)})
            let declared = resultNodeOf(program, info)
            if declared != 0
            {
                body.report(.SemaNoteFunctionReturnTypeDeclaredHere, declared, {"requested-type", program.typeName(type)})
            }
        }

        runDefers(body, 0, false)
        if not builder.isDead
        {
            builder.leave()
        }

        return
    }

    if type == Native.Void
    {
        let value = evaluate(body, valueNode)
        if value.isValue() and info.kind != .Normal
        {
            body.report(info.kind == .Run ? .SemaErrReturnValueInRunBlock : .SemaErrReturnValueInVoid, valueNode)
        }
        else if value.isValue() and info.isLambda
        {
            body.report(.SemaErrReturnValueInVoid, valueNode)
        }
        else if value.isValue()
        {
            body.report(.SemaErrReturnValueInVoid, valueNode, {"sym", name})
            program.reportToken(body.unit, .SemaNoteFunctionDeclaredHere, program.symbols[info.symbol].token, {"sym", name})
        }
        else if value.kind != .Nothing
        {
            discard rejectNonValue(body, value, valueNode)
        }

        runDefers(body, 0, false)
        if not builder.isDead
        {
            builder.leave()
        }

        return
    }

    if node != valueNode
    {
        returnContract(body, valueNode)
    }

    let inMemory = body.resultAddress != NoValue
    let target   = Operand.place(type, body.resultAddress)
    let hasParts = inMemory and hasResultTemporaries(body)
    let place    = hasParts ? body.addStorage(type) : target
    if inMemory and body.isAggregate(type)
    {
        body.destination       = place
        body.destination.flags = .Temporary | .Loose
    }

    let previous = openEnum(body, type)
    var value    = evaluateGiven(body, valueNode, type)
    body.bareEnum    = previous
    body.destination = {}
    body.locate(node)
    value = convert(body, value, type, valueNode, {role: .Return, callee: info.symbol != 0 and not info.isLambda ? program.symbols[info.symbol].name : 0_u32})
    if inMemory
    {
        // A variable leaves with the function rather than being copied, then ended.
        let leaving = leavingLocal(body, value)
        let ended   = leaving != 0 ? leaveWith(body, place, value, leaving) : Swag.U64.Max
        if leaving == 0
        {
            // A `defer` still reads the variable, which then holds its default value.
            let isOwner = value.local != 0 and value.kind == .Place and body.locals[value.local - 1].isOwner
            if isOwner and lifetimeOf(program, type) & .Unique
            {
                value.flags |= .Moved
            }

            discard give(body, place, value, valueNode)
        }

        runDefers(body, 0, false)
        if ended != Swag.U64.Max
        {
            body.defers[ended].isCancelled = false
        }

        if not builder.isDead
        {
            if hasParts and not value.isError()
            {
                discard give(body, target, own(body, place), valueNode)
            }

            body.locate(node)
            builder.leave()
        }

        return
    }

    if value.isError()
    {
        runDefers(body, 0, false)
        builder.isDead = true
        return
    }

    let result = body.scalar(body.defers.count == 0 ? value : body.detach(value))
    if builder.isStrict and result != NoValue
    {
        // It is read here, before what ends with the function.
        builder.markUse(result, false, 0)
    }

    runDefers(body, 0, false)
    if not builder.isDead
    {
        body.locate(node)
        builder.leave(result)
    }
}

// A return from an initializer must let its already built fields end before overwriting them.
private func hasResultTemporaries(body: *const Body)->bool
{
    for ref item in body.defers where item.kind == .Temporary and not item.isCancelled and item.place.first == body.resultAddress
    {
        return true
    }

    return false
}

private func lowerDefer(body: *Body, node: NodeId)
{
    let tree = body.tree()
    const Exits = NodeModifier.Fail | NodeModifier.NoFail
    let modifiers = tree.node(node).modifiers
    if modifiers == Exits
    {
        body.report(.SemaErrDeferFailConflict, node)
        return
    }

    if modifiers & ~Exits != 0
    {
        discard body.unsupported(node, "this modifier")
        return
    }

    if guardsBorrows(body) and body.function != NoValue
    {
        discard body.program.latest.add(targetOf(body.program, body.function))
    }

    let inner = tree.child(node, Slot.DeferStmt.Body)
    if tree.kindOf(inner) == .DeferStmt
    {
        discard body.unsupported(inner, "a 'defer' inside of another")
        return
    }

    body.defers.add({
        body: inner,
        before: body.before,
        localCount: body.locals.count,
        parent: body.parent,
        modifiers: modifiers,
        expansion: body.expansion,
        view: body.view,
        warnings: body.warnings})
}

// Runs the `defer` statements met since there were `count` of them, the last one first.
//
// The statement stays registered: another way out of the block runs it again. At the end of the
// block, one that was never run is still checked.
//
// What they change is forgotten after them when the code goes on there: at the end of the scope, or with
// `isJoined`.
func runDefers(body: *Body, count: u64, isEnd: bool, isFailing = false, isJoined = false)
{
    var i = body.defers.count
    if i == count
    {
        return
    }

    // What runs here sees the names of its own position, and can leave nothing around it.
    var kept: Array!{Deferred}
    kept.add(body.defers.toSlice()[count until i])
    let locals       = body.locals.count
    let views        = body.views.count
    let site         = siteOf(body)
    let jumpStart    = body.jumpStart
    let wasDeferring = body.isDeferring
    let errorStart   = body.errorStart
    var facts        = saveFacts(body)
    let position     = body.builder.position
    body.isDeferring = true
    body.jumpStart   = body.jumps.count
    body.errorStart  = body.errors.count
    while i != count
    {
        i -= 1
        let item = kept[i - count]
        if item.kind != .Statement
        {
            if not item.isCancelled and item.kind == .Local
            {
                endLocal(body, item)
            }
            else if not item.isCancelled
            {
                endTemporary(body, ref item)
            }

            continue
        }

        let isLeftOut = item.modifiers == (isFailing ? NodeModifier.NoFail : NodeModifier.Fail)
        if (body.builder.isDead or isLeftOut) and (item.isLowered or not isEnd)
        {
            continue
        }

        // What was proven around the statement is not known in it.
        forgetProofs(body, null)
        if item.expansion != body.expansion
        {
            enterExpansion(body, item.expansion)
            body.subjects.clear()
        }

        let isMixin = item.expansion != 0 and body.expansions[item.expansion].isMixin
        var names: Array!{NameId}
        if isMixin
        {
            swapParamNames(body, ref names)
        }

        openView(body, item.localCount, item.view)
        body.scopeStart = locals
        body.parent     = item.parent
        body.defers.resize(i)
        if isEnd or isJoined
        {
            removeDeferred(body, ref facts, item.body)
        }

        // One that does not run is only checked.
        let mark     = body.builder.mark()
        let wasDead  = body.builder.isDead
        let warnings = body.warnings
        body.builder.isDead = wasDead or isLeftOut
        body.warnings       = item.warnings
        lowerStatement(body, item.body)
        body.warnings = warnings
        if isMixin
        {
            swapParamNames(body, ref names)
        }

        body.builder.isDead = body.builder.isDead or wasDead
        if isLeftOut and not wasDead
        {
            body.builder.rewind(mark)
        }

        kept[i - count].isLowered = true
    }

    body.defers.resize(count)
    body.defers.add(kept.toSlice())
    enterSite(body, ref site)
    body.views.resize(views)
    body.jumpStart        = jumpStart
    body.isDeferring      = wasDeferring
    body.errorStart       = errorStart
    body.builder.position = position
    restoreFacts(body, ref facts)
}

// Removes from `facts` what a statement that runs at the end of a scope can change, from the place it is
// written at.
private func removeDeferred(body: *Body, facts: *FactSet, node: NodeId)
{
    for var path = facts.after(0); path != 0; path = facts.after(path)
    {
        if isValueMark(body.paths[path - 1].name)
        {
            continue
        }

        let place = placeOf(body, path)
        if changesPlace(body, node, ref place)
        {
            facts.remove(path)
        }
    }
}

private func lowerScope(body: *Body, node: NodeId)
{
    let tree  = body.tree()
    let token = tree.child(node, Slot.ScopeStmt.Name)
    let after = body.builder.addBlock()
    let facts = saveFacts(body)
    body.jumps.add(JumpScope{
        kind: .Named,
        name: token == NoToken ? 0_u32 : body.program.nameOf(body.unit, token),
        onBreak: after,
        defers: body.defers.count,
        node: node})

    let inner = tree.child(node, Slot.ScopeStmt.Body)
    lowerStatement(body, inner)
    body.jumps.removeBack()

    // What the block proves is not known after it.
    forgetProofs(body, ref facts)
    if body.builder.isReached(after)
    {
        restoreFacts(body, ref facts)
        forgetChanged(body, inner)
    }
    else
    {
        forgetNewProofs(body, ref facts)
    }

    beginAfter(ref body.builder, after)
}

// Gives the subject of a `with`, which the block uses as one that is there. It is checked once, before.
private func expectSubject(body: *Body, subject: Operand, node: NodeId)->Operand
{
    var held = body.detach(subject)
    if not (subject.flags & .Checked) and body.has(.Null)
    {
        body.locate(node)
        body.builder.trapWhen(body.scalar(invert(body, testNonZero(body, held))), .NullAddress)
    }

    held.path  = subject.path
    held.local = subject.local
    held.type  = body.program.types.withoutFlags(subject.type, .Maybe)
    return held
}

private func lowerWith(body: *Body, node: NodeId)
{
    let tree       = body.tree()
    var what       = tree.slot(node, 0)
    let inner      = tree.slot(node, 1)
    let isDeclared = tree.kindOf(node) == .WithVarDecl
    var subject: Operand
    if isDeclared
    {
        // The name stays visible after the block.
        lowerVariables(body, what)
        let local = body.locals.backPtr()
        local.isUsed  = true
        subject       = local.value
        subject.local = 0
        if subject.kind == .Data and body.isAggregate(subject.type)
        {
            // The block can still set the fields of the value.
            let place = body.addStorage(subject.type)
            body.store(place, subject)
            subject           = place
            subject.flags     = .Mutable
            local.value       = place
            local.value.flags = .Let
        }

        subject.flags |= subject.kind == .Place ? .Mutable : .Zero
        subject.path  = addPath(body, 0, cast(u32, body.locals.count))
    }

    let mark = openScope(body)
    if not isDeclared
    {
        if tree.kindOf(what) == .AssignStmt
        {
            // The subject is the place it has just written.
            lowerAssignment(body, what)
            what = tree.child(what, Slot.AssignStmt.Left)
        }

        subject = evaluate(body, what)
        if subject.kind == .Scope
        {
            let name = body.program.simpleName(subject.first)
            subject = body.reject(.SemaErrWithScopeSubject, what, {"sym", name})
        }
        else if subject.kind == .Type
        {
            subject = body.reject(.SemaErrWithScopeSubject, what, {"sym", body.program.typeName(subject.type)})
        }
        else if not subject.isError() and not subject.isValue()
        {
            subject = rejectNonValue(body, subject, what)
        }

        let isAddress = subject.isValue() and TypeTable.isAddress(body.kindOf(subject.type))
        let isMade    = tree.kindOf(insideParens(tree, what)) == .CallExpr
        if subject.isValue() and
           (isMade or not isAddress) and
           body.kindOf(subject.type) != .Enum and
           (isMade or subject.kind != .Place and (subject.kind != .Data or not (subject.flags & .Let)) or subject.flags & .Temporary)
        {
            subject = body.reject(.SemaErrWithNeedsAPlace, what)
        }

        // The place is chosen once, whatever the block changes.
        if isAddress
        {
            subject = body.detach(subject)
        }

        subject.path = subject.isError() ? 0 : pathOf(body, what)
    }

    if not subject.isError()
    {
        if body.typeOf(subject.type).flags & .Maybe and TypeTable.isAddress(body.kindOf(subject.type))
        {
            subject = expectSubject(body, subject, what)
        }

        // The members of an enum need no dot either.
        let opened = body.openEnums.count
        if body.kindOf(subject.type) == .Enum
        {
            completeType(body.program, subject.type)
            body.openEnums.add(subject.type)
        }

        // What the block proves about fields is not known after it.
        let facts = saveFacts(body)
        body.subjects.add(subject)
        lowerStatement(body, inner)
        forgetNewProofs(body, ref facts, true)
        body.openEnums.resize(opened)
    }

    closeScope(body, mark)
}
