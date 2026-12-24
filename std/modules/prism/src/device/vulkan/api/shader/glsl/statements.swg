#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// A label of a `switch` and the value that leads to it.
struct SwitchCase
{
    value: u32
    label: Ref
}

// An `if` that waits for the end of its `else`.
struct IfLink
{
    mergeLabel: Ref = NoRef     // Without a value when there is no `else`.
    isLive:     bool
    isThenLive: bool
}

// The hints of `[[unroll]]` and its peers, as the control masks of SPIR-V.
private struct ControlHints
{
    selection: u32
    loop:      u32
    operands:  [9] u32     // By bit of `loop`, the operand of the hints that take one.
}

const NoToken = Swag.U32.Max

// The kinds of tokens that [[Body.findWritten]] steps over.
private const InertTokens = #run inertTokens()

private func inertTokens()->u64
{
    var result = 0_u64
    for kind in cast(u32, TokenKind.Keyword) to cast(u32, TokenKind.StringLiteral)
    {
        result |= 1_u64 << kind
    }

    for kind in cast(u32, TokenKind.Dot) to cast(u32, TokenKind.OrOr)
    {
        result |= 1_u64 << kind
    }

    return result & ~(1_u64 << cast(u32, TokenKind.Semicolon))
}

impl Body
{
    // Names.

    // Returns the declaration a name has here: the innermost local one, else the last global one
    // before the current token. The pointer lasts until the next declaration.
    mtd const find(name: NameId)->maybe *const Declaration
    {
        if name < .heads.count and .heads[name]
        {
            return ref .locals[.heads[name] - 1]
        }

        let globals = .unit.globals
        var place   = name < globals.heads.count ? globals.heads[name] : 0
        while place
        {
            let entry = ref globals.entries[place - 1]
            if entry.order <= .at
            {
                return entry
            }

            place = entry.next
        }

        return null
    }

    // Declares a local name in the innermost scope.
    mtd declareLocal(declaration: Declaration) fail
        where ends .heads
        where ends .locals
    {
        let name = declaration.name
        try .checkName(name, .line())
        .heads.growResize(name + 1)

        let previous = .heads[name]
        if previous > .scopeBegin
        {
            fail .nameError(.line(), name, "redefinition")
        }

        var entry = declaration
        entry.next = previous
        .locals.add(entry)
        .heads[name] = cast(u32, .locals.count)
    }

    // Opens a scope and returns what [[closeScope]] needs to restore the current one.
    mtd openScope()->u32
    {
        let outer = .scopeBegin
        .scopeBegin = cast(u32, .locals.count)
        return outer
    }

    mtd closeScope(outer: u32)
    {
        while .locals.count > .scopeBegin
        {
            let entry = .locals.backPtr()
            .heads[entry.name] = entry.next
            .locals.removeBack()
        }

        .scopeBegin = outer
    }

    // Functions.

    // Compiles the body of a function of [[Scope.functions]] to `code`, right after [[bind]].
    #[Swag.Propagate]
    mtd compileFunction(function: u32) fail
    {
        let symbol = ref .unit.globals.functions[function]
        .returnType = symbol.returnType
        .findWritten(symbol.bodyBegin + 1, symbol.bodyEnd)

        .block = .code.newId()
        .code.code.add(.Label, .block)
        .at = symbol.bodyBegin
        .markLine()
        .declareParameters(symbol)
        if symbol.function == .unit.module.entryFunction
        {
            .emitGlobalInitializers()
        }

        .at = symbol.bodyBegin + 1
        while .at < symbol.bodyEnd
        {
            .parseStatement()
        }

        if .returnType != TypeVoid and not .hasReturn
        {
            fail .nameError(.line(), symbol.name, "function does not return a value")
        }

        if not .dead
        {
            if .returnType == TypeVoid
            {
                .terminate(.Return, [])
            }
            else
            {
                .terminate(.ReturnValue, [.constants.undefined(.returnType)])
            }
        }

        .dropDeadCode()
        .closeScope(0)
        .code.defined = true
        if .preciseRoots.count
        {
            .markPrecise()
        }
    }

    // Declares the parameters. One that the body only reads is the value the caller passes.
    private mtd declareParameters(symbol: *const FunctionSymbol) fail
    {
        for i in symbol.count
        {
            let parameter = ref .unit.globals.parameters[symbol.first + i]
            let id        = .code.newId()
            .code.parameters.add(id)
            if not parameter.name
            {
                continue
            }

            with var entry: Declaration
            {
                .kind    = .Variable
                .storage = .Function
                .name    = parameter.name
                .type    = parameter.type
                .access  = parameter.access
                .id      = id
            }

            if parameter.mode == .ConstIn
            {
                entry.access |= .ReadOnly
            }

            if parameter.mode == .Out
            {
                .outParameters.add(id)
            }

            let isByValue = parameter.mode == .In or parameter.mode == .ConstIn
            if parameter.mode == .Pointer and .types.get(parameter.type).kind != .RayQuery
            {
                entry.storage = .UniformConstant
            }

            if isByValue and .needsVariable(parameter.name, parameter.type)
            {
                entry.id = .newVariable(parameter.type, parameter.name)
                .emitVoid(.Store, [entry.id, id])
            }
            else
            {
                entry.kind = isByValue ? .Constant : .Variable
                .code.names.add({id: id, name: parameter.name})
            }

            try .declareLocal(entry)
        }
    }

    // Returns whether a variable must live in memory: something writes it, or an index that is not
    // constant can reach its elements.
    private mtd const needsVariable(name: NameId, type: TypeId)->bool
    {
        let isWritten = .written[name >> 6] & (1_u64 << (name & 63)) != 0
        return isWritten or not .isRegister(type)
    }

    // Returns whether a value of `type` holds no array.
    private mtd const isRegister(type: TypeId)->bool
    {
        if isNumeric(type)
        {
            return true
        }

        let info = .types.get(type)
        if info.kind != .Struct
        {
            return false
        }

        for i in info.length
        {
            if not .isRegister(.types.member(type, i).type)
            {
                return false
            }
        }

        return true
    }

    // Marks in `written` the names the tokens `[begin, end)` may write or pass by address. The
    // others keep one value for life and need no variable.
    private mtd findWritten(begin, end: u32)
    {
        let words = (cast(u64, .unit.stream.names.entries.count) + 63) >> 6
        .written.clear()
        .written.resize(words)

        // `float a = 1, b = 2` declares at one depth: these `=` do not write.
        // A damaged source can close more than it opens, so the depth wraps.
        var depth = 0_u32
        var declarationDepth = NoToken
        for i in begin until end
        {
            let kind = .tokens[i].kind
            if (InertTokens >> cast(u32, kind)) & 1 != 0
            {
                continue
            }

            switch kind
            {
            case .Identifier:
                let previous = .tokens[i - 1].kind
                if .tokens[i + 1].kind == .LeftParen
                {
                    if .changesArguments(.tokens[i].value)
                    {
                        .markAll(i + 1)
                    }
                }
                else if previous == .TypeName or previous == .Identifier or previous == .RightBracket
                {
                    declarationDepth = depth
                }

            case .LeftParen, .LeftBracket, .LeftBrace:
                depth += #wrap 1

            case .RightParen, .RightBracket, .RightBrace:
                depth -= #wrap 1

            case .Semicolon:
                declarationDepth = NoToken

            case .PlusPlus, .MinusMinus:
                let previous = .tokens[i - 1].kind
                if previous == .Identifier or previous == .RightBracket or previous == .RightParen
                {
                    .markTarget(i - 1, false, false)
                }
                else
                {
                    .markNext(i + 1)
                }

            default:
                if kind >= .Equal and kind <= .OrEqual
                {
                    .markTarget(i - 1, kind == .Equal, depth == declarationDepth)
                }
            }
        }
    }

    #[Swag.Inline]
    private mtd mark(name: NameId) { .written[name >> 6] |= 1_u64 << (name & 63); }

    // Marks the variable whose selection, such as `a[i].xy`, ends at token `last`.
    private mtd markTarget(last: u32, isEqual, inDeclaration: bool)
    {
        var at = last
        while true
        {
            switch .tokens[at].kind
            {
            case .RightBracket:
                at = .openingOf(at) - 1

            case .Identifier:
                let previous = .tokens[at - 1].kind
                if previous == .Dot
                {
                    at -= 2
                    continue
                }

                let isDeclared = previous == .TypeName or
                                 previous == .Identifier or
                                 previous == .RightBracket or
                                 (previous == .Comma and inDeclaration)
                if not isEqual or not isDeclared
                {
                    .mark(.tokens[at].value)
                }

                return

            case .RightParen:
                .markAll(.openingOf(at))
                return

            default:
                return
            }
        }
    }

    // Marks the variable that follows `++`.
    private mtd markNext(first: u32)
    {
        var at = first
        while .tokens[at].kind == .LeftParen
        {
            at += 1
        }

        if .tokens[at].kind == .Identifier
        {
            .mark(.tokens[at].value)
        }
    }

    // Marks every name between the parenthesis at `opening` and its peer.
    private mtd markAll(opening: u32)
    {
        var depth = 0_u32
        var at    = opening
        while true
        {
            switch .tokens[at].kind
            {
            case .LeftParen:  depth += 1
            case .RightParen: depth -= 1
            case .Identifier: .mark(.tokens[at].value)
            case .EndOfFile:  return
            default:          break
            }

            if not depth
            {
                return
            }

            at += 1
        }
    }

    // Returns the token that the bracket or parenthesis at `closing` closes.
    private mtd const openingOf(closing: u32)->u32
    {
        var depth = 0_u32
        var at    = closing
        while at
        {
            switch .tokens[at].kind
            {
            case .RightParen, .RightBracket: depth += #wrap 1
            case .LeftParen, .LeftBracket:   depth -= #wrap 1
            default: break
            }

            if not depth
            {
                return at
            }

            at -= 1
        }

        return 1
    }

    // Returns whether a call of `name` can write its arguments.
    private mtd const changesArguments(name: NameId)->bool
    {
        let globals = .unit.globals
        var place   = name < globals.heads.count ? globals.heads[name] : 0
        while place
        {
            let entry = ref globals.entries[place - 1]
            if entry.kind == .Function
            {
                let symbol = ref globals.functions[entry.index]
                for i in symbol.count
                {
                    let mode = globals.parameters[symbol.first + i].mode
                    if mode == .Out or mode == .InOut
                    {
                        return true
                    }
                }
            }

            place = entry.next
        }

        let isBuiltin = name >= cast(u32, Word.F_radians) and name < cast(u32, Word.V_gl_VertexIndex)
        return isBuiltin and builtinPlaceArguments(name) != 0
    }

    // Statements.

    #[Swag.Propagate]
    private mtd parseStatement() fail
    {
        const Weight = 2_u32
        .enter(Weight)
        defer .depth -= Weight

        let atSwitchLevel = .inSwitch
        .inSwitch = false
        .indices.clear()

        var hints: ControlHints
        while .kind() == .LeftBracket and .kindAt(1) == .LeftBracket
        {
            .parseHints(ref hints)
        }

        switch .kind()
        {
        case .LeftBrace:
            let outer = .openScope()
            .parseBlock()
            .closeScope(outer)
            return

        case .Semicolon:
            .advance()
            return

        case .Keyword:
            .markLine()
            if .parseKeywordStatement(hints)
            {
                return
            }

        default:
            .markLine()
        }

        if .isDeclarationStart()
        {
            .parseLocalDeclaration(atSwitchLevel)
            return
        }

        discard .parseExpression()
        .expectToken(.Semicolon)
    }

    // Parses the statements between braces, in the current scope.
    #[Swag.Propagate]
    private mtd parseBlock() fail
    {
        .expectToken(.LeftBrace)
        while not .accept(.RightBrace)
        {
            .parseStatement()
        }
    }

    // Parses a statement that has a scope of its own, braces or not.
    #[Swag.Propagate]
    private mtd parseScoped() fail
    {
        let outer = .openScope()
        .parseStatement()
        .closeScope(outer)
    }

    // Parses the body of a loop, which shares the scope of its header.
    #[Swag.Propagate]
    private mtd parseLoopBody() fail
    {
        if .kind() == .LeftBrace
        {
            .parseBlock()
        }
        else
        {
            .parseStatement()
        }
    }

    // Parses a statement that starts by a keyword. Returns false when it starts a declaration or an
    // expression instead.
    #[Swag.Propagate]
    private mtd parseKeywordStatement(hints: ControlHints)->bool fail
    {
        let line = .line()
        switch wordOf(.tokenValue())
        {
        case .K_if:
            .advance()
            .parseIfChain(hints)

        case .K_for:
            .advance()
            .parseFor(hints)

        case .K_while:
            .advance()
            .parseWhile(hints)

        case .K_do:
            .advance()
            .parseDo(hints)

        case .K_switch:
            .advance()
            .parseSwitch(hints)

        case .K_return:
            .advance()
            .parseReturn(line)

        case .K_break:
            .advance()
            .expectToken(.Semicolon)
            .jump(.jumps.breakLabel, ref .jumps.breaks, "break statement only allowed in switch and loops")

        case .K_continue:
            .advance()
            .expectToken(.Semicolon)
            .jump(.jumps.continueLabel, ref .jumps.continues, "continue statement only allowed in loops")

        case .K_discard, .K_terminateInvocation:
            .advance()
            .expectToken(.Semicolon)
            .requireFragment(line, "discard")
            .terminate(.TerminateInvocation, [])

        case .K_demote:
            .advance()
            .expectToken(.Semicolon)
            .requireFragment(line, "demote")
            .code.need(.DemoteToHelperInvocation)
            .emitVoid(.DemoteToHelperInvocation)

        case .K_precision:
            .advance()
            .parsePrecision()

        case .K_else, .K_case, .K_default:
            fail .unexpected()

        default:
            return false
        }

        return true
    }

    private mtd const requireFragment(line: u32, name: string) fail
    {
        if .unit.module.stage != .Fragment
        {
            fail .error(line, Format.toString("'%' : only allowed in fragment shaders", name))
        }
    }

    private mtd jump(label: Ref, isTaken: *bool, message: string) fail
    {
        if label == NoRef
        {
            fail .error(.line(), message)
        }

        if not .dead
        {
            deref isTaken = true
        }

        .branch(label)
    }

    #[Swag.Propagate]
    private mtd parseReturn(line: u32) fail
    {
        if .accept(.Semicolon)
        {
            if .returnType != TypeVoid
            {
                fail .error(line, "'return' : a function that returns a value must return one")
            }

            .terminate(.Return, [])
            return
        }

        if .returnType == TypeVoid
        {
            fail .error(line, "'return' : void function cannot return a value")
        }

        let value = .loaded(.convert(.parseExpression(), .returnType))
        .expectToken(.Semicolon)
        .hasReturn = true
        .terminate(.ReturnValue, [value.id])
    }

    // Parses `if` and what it guards, then `else`: what follows is for the caller.
    #[Swag.Propagate]
    private mtd parseIf(hints: ControlHints)->IfLink fail
    {
        .expectToken(.LeftParen)
        let condition = .parseCondition()
        .expectToken(.RightParen)

        let isLive     = not .dead
        let thenLabel  = .code.newId()
        let mergeLabel = .code.newId()
        .emitVoid(.SelectionMerge, [mergeLabel, hints.selection])
        .terminate(.BranchConditional, [condition, thenLabel, mergeLabel])

        // The label of `else` replaces the other one when there is an `else`.
        let otherLabel = .code.code.words.count - 1
        .openBlock(thenLabel, isLive, true)
        .parseScoped()
        let isThenLive = not .dead
        .branch(mergeLabel)

        if not .acceptKeyword(.K_else)
        {
            .openBlock(mergeLabel, isLive, true)
            return {}
        }

        let elseLabel = .code.newId()
        if isLive
        {
            .code.code.words[otherLabel] = elseLabel
        }

        .openBlock(elseLabel, isLive, true)
        return {mergeLabel, isLive, isThenLive}
    }

    // Parses an `if` and the ones that follow its `else`: a long chain does not recurse.
    #[Swag.Propagate]
    private mtd parseIfChain(hints: ControlHints) fail
    {
        let first = .chains.count
        .chains.add(.parseIf(hints))
        while .chains.back().mergeLabel != NoRef and .acceptKeyword(.K_if)
        {
            .markLine()
            .chains.add(.parseIf({}))
        }

        if .chains.back().mergeLabel != NoRef
        {
            .parseScoped()
        }

        while .chains.count > first
        {
            let link = .chains.popBack()
            if link.mergeLabel != NoRef
            {
                let isElseLive = not .dead
                .branch(link.mergeLabel)
                .openBlock(link.mergeLabel, link.isLive, link.isThenLive or isElseLive)
            }
        }
    }

    // Parses the condition of a statement, which can declare a variable, and returns its value.
    #[Swag.Propagate]
    private mtd parseCondition()->Ref fail
    {
        let line = .line()
        if .isDeclarationStart()
        {
            discard .parseQualifiers()
            let type = .parseType()
            let name = .tokenValue()
            .expectToken(.Identifier)
            .expectToken(.Equal)
            let value = .parseInitializer(type)
            .declareVariable(name, type, value, cast(AccessFlags, 0), false)
            return .conditionOf(value, line)
        }

        return .conditionOf(.loaded(.parseExpression()), line)
    }

    private mtd const conditionOf(value: Operand, line: u32)->Ref fail
    {
        if value.type != TypeBool
        {
            fail .error(line, "boolean expression expected")
        }

        return value.id
    }

    // Loops. The header holds the merge instruction only; the condition is in a block of its own.

    #[Swag.Propagate]
    private mtd parseFor(hints: ControlHints) fail
    {
        let outer = .openScope()
        .expectToken(.LeftParen)
        if .isDeclarationStart()
        {
            .parseLocalDeclaration(false)
        }
        else if not .accept(.Semicolon)
        {
            discard .parseExpression()
            .expectToken(.Semicolon)
        }

        let outerJumps   = .jumps
        let isLive       = not .dead
        let head         = .openLoop(hints)
        let hasCondition = .kind() != .Semicolon
        let mergeLabel   = .jumps.breakLabel
        let bodyLabel    = .code.newId()
        if hasCondition
        {
            .openLoopTest(isLive)
            let condition = .parseCondition()
            .terminate(.BranchConditional, [condition, bodyLabel, mergeLabel])
        }
        else
        {
            .branch(bodyLabel)
        }

        .expectToken(.Semicolon)

        // The last expression runs after the body: come back to it.
        let stepAt = .at
        .skipToClosing()
        .openBlock(bodyLabel, isLive, true)
        .expectToken(.RightParen)
        .parseLoopBody()
        let endAt = .at

        let isContinued = .openContinue(isLive)
        if isLive and not isContinued
        {
            .branch(head)
        }

        .at = stepAt
        if .kind() != .RightParen
        {
            .markLine()
            discard .parseExpression()
        }

        if .kind() != .RightParen
        {
            fail .unexpected(.RightParen)
        }

        .at = endAt
        .branch(head)
        .openBlock(mergeLabel, isLive, hasCondition or .jumps.breaks)
        .jumps = outerJumps
        .closeScope(outer)
    }

    #[Swag.Propagate]
    private mtd parseWhile(hints: ControlHints) fail
    {
        let outer      = .openScope()
        let outerJumps = .jumps
        let isLive     = not .dead
        .expectToken(.LeftParen)
        let head = .openLoop(hints)
        .openLoopTest(isLive)
        let condition = .parseCondition()
        .expectToken(.RightParen)

        let bodyLabel  = .code.newId()
        let mergeLabel = .jumps.breakLabel
        .terminate(.BranchConditional, [condition, bodyLabel, mergeLabel])
        .openBlock(bodyLabel, isLive, true)
        .parseLoopBody()

        discard .openContinue(isLive)
        .branch(head)
        .openBlock(mergeLabel, isLive, true)
        .jumps = outerJumps
        .closeScope(outer)
    }

    #[Swag.Propagate]
    private mtd parseDo(hints: ControlHints) fail
    {
        let outerJumps = .jumps
        let isLive     = not .dead
        let head       = .openLoop(hints)
        let bodyLabel  = .code.newId()
        .branch(bodyLabel)
        .openBlock(bodyLabel, isLive, true)
        .parseScoped()

        // A `do` that never comes to its condition still needs a block that leads back.
        let isContinued = .openContinue(isLive)
        if isLive and not isContinued
        {
            .branch(head)
        }

        if not .acceptKeyword(.K_while)
        {
            fail .unexpected()
        }

        .expectToken(.LeftParen)
        .markLine()
        let condition = .conditionOf(.loaded(.parseExpression()), .line())
        .expectToken(.RightParen)
        .expectToken(.Semicolon)

        let mergeLabel = .jumps.breakLabel
        .terminate(.BranchConditional, [condition, head, mergeLabel])
        .openBlock(mergeLabel, isLive, isContinued or .jumps.breaks)
        .jumps = outerJumps
    }

    // Opens the header of a loop, whose jumps become the current ones, and returns its label.
    private mtd openLoop(hints: ControlHints)->Ref
    {
        let isLive = not .dead
        let head   = .code.newId()
        .branch(head)
        .openBlock(head, isLive, true)
        .jumps = {breakLabel: .code.newId(), continueLabel: .code.newId()}

        let first = .indices.count
        .indices.add([.jumps.breakLabel, .jumps.continueLabel, hints.loop])
        for operand, bit in hints.operands
        {
            if bit >= 3 and hints.loop & (1_u32 << cast(u32, bit)) != 0
            {
                .indices.add(operand)
            }
        }

        .emitVoid(.LoopMerge, .indicesFrom(first))
        .indices.resize(first)
        return head
    }

    private mtd openLoopTest(isLive: bool)
    {
        let label = .code.newId()
        .branch(label)
        .openBlock(label, isLive, true)
    }

    // Ends the body of a loop, opens the block `continue` goes to, and returns whether it does.
    private mtd openContinue(isLive: bool)->bool
    {
        let isContinued = isLive and (.jumps.continues or not .dead)
        .branch(.jumps.continueLabel)
        .openBlock(.jumps.continueLabel, isLive, true)
        return isContinued
    }

    // Moves to the parenthesis that closes the current one.
    private mtd skipToClosing()
    {
        var depth = 0_u32
        while true
        {
            switch .kind()
            {
            case .LeftParen:
                depth += 1

            case .RightParen:
                if not depth
                {
                    return
                }

                depth -= 1

            case .EndOfFile:
                return

            default:
                break
            }

            .advance()
        }
    }

    // Adds a case that leads to the current block. The cases of this switch begin at `firstCase`.
    #[Swag.Propagate]
    private mtd addCase(value: Ref, firstCase: u64, line: u32) fail
    {
        if not .constants.isKnown(value)
        {
            fail .error(line, "'case' : constant expression required")
        }

        let bits = .constants.get(value).low
        for i in firstCase until .cases.count
        {
            if .cases[i].value == bits
            {
                fail .error(line, "'case' : duplicated value")
            }
        }

        .cases.add({bits, .block})
    }

    // Writes the instruction of a switch at `switchAt`, before the code of its cases.
    private mtd writeSwitch(selector, defaultLabel: Ref, firstCase, switchAt: u64)
    {
        .dropDeadCode()
        let endAt = .code.code.words.count
        let count = .cases.count - firstCase
        let words = .code.code.begin(.Switch, 3 + count * 2)
        words[0] = selector
        words[1] = defaultLabel
        for i in count
        {
            words[2 + i * 2] = .cases[firstCase + i].value
            words[3 + i * 2] = .cases[firstCase + i].label
        }

        .deadCode = .code.code.words.count
        rotateWords(ref .code.code, switchAt, endAt)
    }

    // Parses `switch`. OpSwitch lists the labels before the code they lead to, so it is added last
    // and moved to its place.
    #[Swag.Propagate]
    private mtd parseSwitch(hints: ControlHints) fail
    {
        let line = .line()
        .expectToken(.LeftParen)
        let selector = .loaded(.parseExpression())
        .expectToken(.RightParen)
        if selector.type != TypeInt and selector.type != TypeUInt
        {
            fail .error(line, "'switch' : condition must be scalar integer expression")
        }

        let isLive     = not .dead
        let mergeLabel = .code.newId()
        let outerJumps = .jumps
        let firstCase  = .cases.count
        .emitVoid(.SelectionMerge, [mergeLabel, hints.selection])
        let switchAt = .code.code.words.count
        .markDead()
        .jumps.breakLabel = mergeLabel
        .jumps.breaks     = false

        let outer        = .openScope()
        var defaultLabel = NoRef
        var labelLine    = 0_u32            // The line of the last label while no statement follows it.
        var openedAt     = Swag.U64.Max     // Where the code of the last label begins.
        .expectToken(.LeftBrace)
        while not .accept(.RightBrace)
        {
            let isDefault = .isKeyword(.K_default)
            if not isDefault and not .isKeyword(.K_case)
            {
                if openedAt == Swag.U64.Max
                {
                    fail .error(.line(), "cannot have statements before first case/default label")
                }

                labelLine = 0
                .inSwitch = true
                .parseStatement()
                continue
            }

            let caseLine = .line()
            labelLine = caseLine
            .advance()
            let value = isDefault ? NoRef : .parseConstant(selector.type)
            .expectToken(.Colon)

            // Labels in a row lead to one block.
            if .dead or .code.code.words.count != openedAt
            {
                let label = .code.newId()
                .branch(label)
                .openBlock(label, isLive, true)
                .block   = label
                openedAt = isLive ? .code.code.words.count : 0
            }

            if isDefault
            {
                if defaultLabel != NoRef
                {
                    fail .error(caseLine, "'default' : duplicate label")
                }

                defaultLabel = .block
                continue
            }

            .addCase(value, firstCase, caseLine)
        }

        if labelLine
        {
            fail .error(labelLine, "'switch' : last case/default label not followed by statements")
        }

        .closeScope(outer)
        let isEndLive = not .dead
        .branch(mergeLabel)

        if isLive
        {
            .writeSwitch(selector.id, defaultLabel == NoRef ? mergeLabel : defaultLabel, firstCase, switchAt)
        }

        .openBlock(mergeLabel, isLive, isEndLive or .jumps.breaks or defaultLabel == NoRef)
        .cases.resize(firstCase)
        .jumps.breakLabel = outerJumps.breakLabel
        .jumps.breaks     = outerJumps.breaks
    }

    // Reads `[[unroll]]`, `[[dont_flatten, ...]]` and the other hints of GL_EXT_control_flow_attributes.
    #[Swag.Propagate]
    private mtd parseHints(hints: *ControlHints) fail
    {
        const LoopNames = [
            "unroll", "dont_unroll", "dependency_infinite", "dependency_length", "min_iterations",
            "max_iterations", "iteration_multiple", "peel_count", "partial_count"]

        .at += 2
        while .kind() != .RightBracket
        {
            let line = .line()
            let name = .unit.stream.names.text(.tokenValue())
            .expectToken(.Identifier)

            // An argument that a hint does not take, or of a wrong type, is ignored.
            var operand = 0_u32
            if .accept(.LeftParen)
            {
                let value = .loaded(.parseAssignment())
                if .constants.isKnown(value.id) and isInteger(scalarOf(value.type))
                {
                    operand = .constants.get(value.id).low
                }

                .expectToken(.RightParen)
            }

            switch name
            {
            case "flatten":
                hints.selection = 1

            case "branch", "dont_flatten":
                hints.selection = 2

            case "loop":
                hints.loop |= 2

            default:
                for known, bit in LoopNames where known == name
                {
                    hints.loop |= 1_u32 << cast(u32, bit)
                    hints.operands[bit] = operand
                    discard line
                }
            }

            discard .accept(.Comma)
        }

        .expectToken(.RightBracket)
        .expectToken(.RightBracket)
    }

    // Declarations.

    // Returns whether the current statement declares something: `vec3 a`, but not `vec3(1)`.
    private mtd const isDeclarationStart()->bool
    {
        if .isQualifierStart()
        {
            return true
        }

        if not .isTypeStart()
        {
            return false
        }

        // `float[2](a, b)` is a constructor: what follows the type tells.
        var next = 1_u32
        while .kindAt(next) == .LeftBracket
        {
            while .kindAt(next) != .RightBracket and .kindAt(next) != .EndOfFile
            {
                next += 1
            }

            next += 1
        }

        return .kindAt(next) != .LeftParen
    }

    #[Swag.Propagate]
    private mtd parseLocalDeclaration(atSwitchLevel: bool) fail
    {
        let qualifiers = .parseQualifiers()
        if not qualifiers.isEmpty and qualifiers.storage != .None and qualifiers.storage != .Const
        {
            fail .error(qualifiers.line, "storage qualifier not allowed on a local variable")
        }

        let base = .parseType()
        if .accept(.Semicolon)
        {
            return
        }

        while true
        {
            let line = .line()
            let name = .tokenValue()
            .expectToken(.Identifier)
            var type = .parseArraySuffix(base)
            if type == TypeVoid
            {
                fail .nameError(line, name, "illegal use of type 'void'")
            }

            let isQuery = .types.get(type).kind == .RayQuery
            if not isNumeric(type) and not isQuery and .types.isOpaque(type)
            {
                fail .nameError(line,
                                name,
                                "sampler/image types can only be used in uniform variables or function parameters")
            }

            var value = .noValue(line)
            if .accept(.Equal)
            {
                if isQuery
                {
                    fail .nameError(line,
                                    name,
                                    "ray queries can only be initialized by using the rayQueryInitializeEXT intrinsic")
                }

                value = .parseInitializer(type)
            }
            else if qualifiers.isConst()
            {
                fail .nameError(line, name, "variables with qualifier 'const' must be initialized")
            }
            else if .types.get(type).kind == .RuntimeArray
            {
                type = .types.array(.types.get(type).element, .largestIndex(name) + 1)
            }

            type = value.kind == .Void ? type : value.type
            .declareVariable(name, type, value, qualifiers.access(), atSwitchLevel)
            if not .accept(.Comma)
            {
                break
            }
        }

        .expectToken(.Semicolon)
    }

    // Returns the greatest constant index the rest of the function gives to an array: the size of a
    // local array that states none follows from it.
    private mtd const largestIndex(name: NameId)->u32
    {
        var result = 0_u32
        var at     = .at
        while .tokens[at].kind != .EndOfFile
        {
            let isIndexed = .tokens[at].kind == .Identifier and
                            .tokens[at].value == name and
                            .tokens[at + 1].kind == .LeftBracket and
                            .tokens[at + 2].kind == .IntLiteral
            if isIndexed
            {
                result = Math.max(result, .tokens[at + 2].value)
            }

            at += 1
        }

        return result
    }

    // Declares a local variable that holds `value`, or nothing yet when it is void.
    //
    // At the level of a `switch`, a value would not reach the labels that follow: only a variable does.
    private mtd declareVariable(name: NameId,
                                type: TypeId,
                                value: Operand,
                                access: AccessFlags,
                                atSwitchLevel: bool) fail
    {
        with var entry: Declaration
        {
            .kind    = .Variable
            .storage = .Function
            .name    = name
            .type    = type
            .access  = access
        }

        // Only `const` names a constant. What comes from another variable is computed by the device,
        // whose rounding is not the one of folding.
        let isConstantValue = value.kind == .Value and isConstant(value.id)
        let isValue         = isConstantValue
                              ? (access & .ReadOnly) != 0
                              : value.kind == .Value and not atSwitchLevel and not .needsVariable(name, type)
        if isValue
        {
            entry.kind = .Constant
            entry.id   = value.id
            if access & .Precise and not isConstantValue
            {
                .preciseRoots.add(value.id)
            }

            try .declareLocal(entry)
            return
        }

        entry.id = .newVariable(type, name)
        if access & .Precise
        {
            .preciseRoots.add(entry.id)
        }

        if value.kind == .Value
        {
            .emitVoid(.Store, [entry.id, value.id])
        }

        try .declareLocal(entry)
    }
}
