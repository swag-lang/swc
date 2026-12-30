#global internal
#global namespace Doc

using Core

// Reads the text of the declarations of a file.
struct DeclReader
{
    table: *const ScopeTable
    file:  u32
    tree:  *const SyntaxTree
    unit:  *const SyntaxUnit
    text:  string

    // Generic parameters of the declaration that is read, which hide the declarations of the same name.
    generics: [..] const string = []
}

// Locates a name of a signature in the source.
private struct SourceReference
{
    offset: u32
    name:   string = ""     // The declaration, or nothing when only a compilation knows it
}

impl DeclReader
{
    func of(table: *const ScopeTable, file: u32)->DeclReader
    {
        let item = ref table.files[file]
        return {table, file, ref item.unit.tree, item.unit, item.source.text(), []}
    }

    // A damaged source has nodes without token, which are read as if they were at its end.
    mtd const startOf(token: TokenId)->u32
    {
        return token < .unit.tokens.items.count ? .unit.tokens.items[token].start : cast(u32, .text.count)
    }

    mtd const endOf(token: TokenId)->u32
    {
        return token < .unit.tokens.items.count ? .unit.tokens.items[token].start + .unit.tokens.lengthOf(token) : cast(u32, .text.count)
    }

    mtd const kindOf(token: TokenId)->TokenKind
    {
        return token < .unit.tokens.items.count ? .unit.tokens.items[token].kind : .EndOfFile
    }

    // Returns the first token of a declaration, whose node can be reported at its name.
    mtd const firstToken(node: NodeId)->TokenId
    {
        if .tree.kindOf(node) == .VarDeclList
        {
            let children = Semantic.childList(.tree, node, Slot.VarDeclList.Children)
            if children.count
            {
                return .firstToken(children[0])
            }
        }

        let token = .tree.node(node).token
        if token == NoToken or token == 0
        {
            return token
        }

        let previous = .kindOf(token - 1)
        switch .tree.kindOf(node)
        {
        case .FunctionDecl:     return previous == .KwdFunc or previous == .KwdMtd ? token - 1 : token
        case .StructDecl:       return previous == .KwdStruct ? token - 1 : token
        case .EnumDecl:         return previous == .KwdEnum ? token - 1 : token
        case .UnionDecl:        return previous == .KwdUnion ? token - 1 : token
        case .InterfaceDecl:    return previous == .KwdInterface ? token - 1 : token
        case .AliasDecl:        return previous == .KwdAlias ? token - 1 : token
        case .MemberAccessExpr: return .firstToken(Semantic.child(.tree, node, Slot.MemberAccessExpr.Left))
        default:                return token
        }
    }

    // Returns the last token recorded by a node or one of its children.
    mtd const lastToken(node: NodeId)->TokenId
    {
        let item   = .tree.node(node)
        var result = item.token == NoToken ? 0_u32 : item.token
        if item.kind == .ClauseDecl
        {
            // A clause stores its verb separately from its operand nodes.
            let word = .tree.slot(node, cast(u32, Slot.ClauseDecl.Word))
            if word != NoToken
            {
                let end = item.flags & NodeFlag.ClauseTls != 0 ? word + 1 : word
                result = Math.max(result, end)
            }
        }

        var children: Array!{NodeId}
        .tree.children(node, ref children)
        for child in children
        {
            result = Math.max(result, .lastToken(child))
        }

        return result
    }

    // Appends the lines of the comment before a declaration.
    mtd const appendLeadingComment(lines: *Array!{string}, node: NodeId)
        where ends lines
    {
        let token = .firstToken(node)
        if token != NoToken
        {
            Doc.appendLeadingComment(lines, .text, token ? .endOf(token - 1) : 0, .startOf(token))
        }
    }

    // Appends the lines of the comment that documents a declaration.
    mtd const appendComment(lines: *Array!{string}, decl: *const Decl)
        where ends lines
    {
        let isValue = decl.kind == .Constant or
                      decl.kind == .Alias or
                      decl.kind == .Field or
                      decl.kind == .EnumValue
        if isValue
        {
            appendTrailingComment(lines, .text, .endOf(.lastToken(decl.node)))
        }

        if lines.isEmpty()
        {
            .appendLeadingComment(lines, decl.root)
        }

        if lines.isEmpty() and decl.node != decl.root
        {
            .appendLeadingComment(lines, decl.node)
        }
    }

    // Returns the text of a declaration without its modifiers of access, its comments and its body.
    //
    // `references` locate the names whose declaration is known. `unknown` counts those that only a compilation knows.
    mtd const signatureOf(decl: *const Decl, references: *Array!{CodeReference}, unknown: *u64)->String
        where ends references
    {
        let first = .firstToken(decl.root)
        let last  = .endOfSignature(decl)
        var names: Array!{SourceReference}
        if first == NoToken or last <= first
        {
            return ""
        }

        .collectReferences(ref names, decl, decl.root, 0, .bodyOf(decl.node))
        names.sort(func(left, right)->s32 => left.offset < right.offset ? -1 : left.offset > right.offset ? 1 : 0)

        var writer = SignatureWriter{indent: .indentAt(.startOf(first))}
        var name   = 0_u64
        var token  = first
        var hides  = .hiddenUntil(decl.root, first)
        while token < last
        {
            if token < hides
            {
                token += 1
                continue
            }

            if token > first and token != hides
            {
                writer.addGap(cut(.text, .endOf(token - 1), .startOf(token)))
            }

            hides = Math.max(hides, .hiddenUntil(decl.root, token))
            if token < hides
            {
                continue
            }

            let start = .startOf(token)
            while name < names.count and names[name].offset < start
            {
                name += 1
            }

            writer.add(cut(.text, start, .endOf(token)), true)
            if name < names.count and names[name].offset == start
            {
                let length  = .endOf(token) - start
                let isKnown = names[name].name.count != 0
                deref unknown += isKnown ? 0 : 1
                if isKnown
                {
                    references.add({cast(u32, writer.text.length) - length, length, names[name].name})
                }
            }

            token += 1
        }

        return writer.finish()
    }

    // Returns the first token after a `public` at `token`, or zero.
    //
    // The page shows only public declarations, so the word says nothing there. On a member it does.
    mtd const hiddenUntil(root: NodeId, token: TokenId)->TokenId
    {
        var node = root
        for
        {
            switch .tree.kindOf(node)
            {
            case .AccessModifier:
                let what = Semantic.child(.tree, node, Slot.AccessModifier.What)
                if .tree.node(node).token == token and
                   .kindOf(token) == .KwdPublic and
                   .tree.node(node).flags & NodeFlag.AccessMember == 0 and
                   what
                {
                    return .firstToken(what)
                }

                node = what

            case .AttributeList:
                node = Semantic.child(.tree, node, Slot.AttributeList.Body)

            default:
                return 0
            }
        }
    }

    // Returns the token after the last one of a signature.
    mtd const endOfSignature(decl: *const Decl)->TokenId
    {
        let body  = .bodyOf(decl.node)
        let token = body ? .firstToken(body) : NoToken
        if token != NoToken
        {
            if .tree.kindOf(decl.node) != .FunctionDecl or .tree.node(decl.node).flags & NodeFlag.FuncShort == 0
            {
                return token
            }

            var arrow = token
            while arrow > decl.token
            {
                arrow -= 1
                if .kindOf(arrow) == .SymEqualGreater
                {
                    return arrow
                }
            }

            return token
        }

        return .endOfText(.firstToken(decl.root), .lastToken(decl.root)) + 1
    }

    // Returns the last token of a text whose last node is at `last`: the marks that close it have no node.
    mtd const endOfText(first, last: TokenId)->TokenId
    {
        let count = cast(u32, .unit.tokens.items.count)
        var stop  = last
        var depth = 0_u32
        if first >= count or last >= count
        {
            return last
        }

        if .kindOf(last) == .KwdFunc
        {
            // The type of a function without parameter has no child.
            var open = last + 1
            open += open < count and .kindOf(open) == .SymPipePipe ? 1 : 0
            stop = open < count and .kindOf(open) == .SymLeftParen ? open : last
        }

        for token in first until stop + 1
        {
            depth = depthAfter(.kindOf(token), depth)
        }

        while depth and stop + 1 < count and .kindOf(stop + 1) != .EndOfFile
        {
            stop  += 1
            depth = depthAfter(.kindOf(stop), depth)
        }

        return stop + 1 < count and .kindOf(stop + 1) == .KwdFail ? stop + 1 : stop
    }

    // Returns the text of a node, such as a type.
    mtd const textOf(node: NodeId)->string
    {
        let first = .firstToken(node)
        if first == NoToken
        {
            return ""
        }

        return trim(cut(.text, .startOf(first), .endOf(.endOfText(first, .lastToken(node)))))
    }

    // Returns the type that a variable declares, or zero.
    mtd const typeOf(node: NodeId)->NodeId
        where never writes
    {
        switch .tree.kindOf(node)
        {
        case .SingleVarDecl: return Semantic.child(.tree, node, Slot.SingleVarDecl.Type)
        case .MultiVarDecl:  return Semantic.child(.tree, node, Slot.MultiVarDecl.Type)
        default: return 0
        }
    }

    private mtd const bodyOf(node: NodeId)->NodeId
    {
        switch .tree.kindOf(node)
        {
        case .FunctionDecl:  return Semantic.child(.tree, node, Slot.FunctionDecl.Body)
        case .StructDecl:    return Semantic.child(.tree, node, Slot.StructDecl.Body)
        case .UnionDecl:     return Semantic.child(.tree, node, Slot.UnionDecl.Body)
        case .InterfaceDecl: return Semantic.child(.tree, node, Slot.InterfaceDecl.Body)
        case .EnumDecl:      return Semantic.child(.tree, node, Slot.EnumDecl.Body)
        default:             return 0
        }
    }

    // Returns the blanks that start the line of a text.
    private mtd const indentAt(offset: u32)->string
    {
        var start = cast(u64, offset)
        while start > 0 and .text[start - 1] != '\n' and .text[start - 1] != '\r'
        {
            start -= 1
        }

        var stop = start
        while stop < offset and (.text[stop] == ' ' or .text[stop] == '\t')
        {
            stop += 1
        }

        return cut(.text, start, stop)
    }

    // Finds the names of `node` whose declaration is known. `expected` is the type of the value it writes, or zero.
    // `isCalled` says that `node` is what a call calls.
    private mtd const collectReferences(names: *Array!{SourceReference}, decl: *const Decl, node: NodeId, expected: DeclId, body: NodeId, isCalled = false)
    {
        if node == body
        {
            return
        }

        let kind = .tree.kindOf(node)
        var type = expected
        if kind == .Identifier
        {
            // The values of an enum need no mark where one is expected.
            let value = expected ? .table.findIn(expected, .table.textOf(.file, .tree.node(node).token)) : 0_u32
            let found = value and .table.decls[value].kind == .EnumValue ? value : .resolve(decl.parent, node)
            .addReference(names, node, node, found)
        }
        else if kind == .MemberAccessExpr
        {
            let name       = Semantic.child(.tree, node, Slot.MemberAccessExpr.Name)
            let isInstance = .tree.kindOf(name) == .GenericArgListExpr
            .addReference(names, node, isInstance ? .tree.slot(name, 0) : name, .resolve(decl.parent, node), isCalled)
            if isInstance
            {
                for argument in Semantic.childList(.tree, name, Slot.GenericArgListExpr.Arguments)
                {
                    .collectReferences(names, decl, argument, 0, body)
                }
            }

            .collectReferences(names, decl, Semantic.child(.tree, node, Slot.MemberAccessExpr.Left), 0, body)
            return
        }
        else if kind == .AutoMemberAccessExpr
        {
            let name = .tree.slot(node, 0)
            .addReference(names, node, name, expected ? .table.findIn(expected, .table.textOf(.file, .tree.node(name).token)) : 0, true)
            return
        }
        else
        {
            let written = .typeOf(node)
            type = written ? .elementOf(written, decl.parent) : keepsType(kind) ? expected : 0
            type = type == 0 and kind == .RelationalExpr ? .enumOfOperands(decl, node) : type
        }

        if kind == .Attribute
        {
            .collectAttribute(names, decl, .tree.slot(node, 0), body)
            return
        }

        var children: Array!{NodeId}
        .tree.children(node, ref children)
        for child in children
        {
            .collectReferences(names, decl, child, type, body, kind == .CallExpr and child == .tree.slot(node, cast(u32, Slot.CallExpr.Callee)))
        }
    }

    // Finds the names of an attribute, whose arguments can be values of the enums of its parameters.
    private mtd const collectAttribute(names: *Array!{SourceReference}, decl: *const Decl, node, body: NodeId)
    {
        if .tree.kindOf(node) != .CallExpr
        {
            .collectReferences(names, decl, node, 0, body)
            return
        }

        let callee = Semantic.child(.tree, node, Slot.CallExpr.Callee)
        let found  = .table.resolve(.file, decl.parent, callee)
        .collectReferences(names, decl, callee, 0, body)
        for argument, i in Semantic.childList(.tree, node, Slot.CallExpr.Arguments)
        {
            .collectReferences(names, decl, argument, .enumOfParameter(found, i, argument), body)
        }
    }

    // Returns the enum of the generic parameter that one of the operands names, as in `op == .Add`, or zero.
    private mtd const enumOfOperands(decl: *const Decl, node: NodeId)->DeclId
    {
        for slot in [cast(u32, Slot.RelationalExpr.Left), cast(u32, Slot.RelationalExpr.Right)]
        {
            let operand = .tree.slot(node, slot)
            if .tree.kindOf(operand) != .Identifier
            {
                continue
            }

            let name = .table.textOf(.file, .tree.node(operand).token)
            var type = .enumOfGeneric(decl, name)
            var scan = decl.parent
            while type == 0 and scan
            {
                let owner = ref .table.decls[scan]
                let other = DeclReader.of(.table, owner.file)
                type = other.enumOfGeneric(owner, name)
                scan = owner.parent
            }

            if type
            {
                return type
            }
        }

        return 0
    }

    // Returns the enum of a generic parameter of a declaration, or zero.
    private mtd const enumOfGeneric(decl: *const Decl, name: string)->DeclId
    {
        for param in genericsOf(.table, decl) where .tree.kindOf(param) == .GenericParamValue and .table.textOf(.file, .tree.node(param).token) == name
        {
            let type = Semantic.child(.tree, param, Slot.GenericParamValue.Type)
            return type ? .elementOf(type, decl.parent) : 0
        }

        return 0
    }

    // Returns the enum of the parameter of an attribute that takes `argument`, or zero.
    private mtd const enumOfParameter(attribute: DeclId, index: u64, argument: NodeId)->DeclId
    {
        let decl = ref .table.decls[attribute]
        if attribute == 0 or decl.kind != .Attribute
        {
            return 0
        }

        let reader = DeclReader.of(.table, decl.file)
        let params = Semantic.child(reader.tree, decl.node, Slot.AttrDecl.Params)
        var last   = index
        var type   = 0_u32
        if params and .tree.kindOf(argument) == .NamedArgument
        {
            type = reader.typeOfNamed(params, .table.textOf(.file, .tree.node(argument).token))
        }
        else if params
        {
            type = reader.typeOfVariable(params, ref last)
        }

        return type ? reader.elementOf(type, decl.parent) : 0
    }

    // Returns the type of the parameter called `name` that `node` declares, or zero.
    private mtd const typeOfNamed(node: NodeId, name: string)->NodeId
    {
        let kind = .tree.kindOf(node)
        if kind == .FunctionParamList or kind == .VarDeclList
        {
            let list = kind == .VarDeclList ? cast(u32, Slot.VarDeclList.Children) : cast(u32, Slot.FunctionParamList.Children)
            for child in .tree.listOf(node, list)
            {
                let type = .typeOfNamed(child, name)
                if type
                {
                    return type
                }
            }
        }
        else if kind == .SingleVarDecl
        {
            return .table.textOf(.file, .tree.slot(node, cast(u32, Slot.SingleVarDecl.Name))) == name ? .typeOf(node) : 0
        }
        else if kind == .MultiVarDecl
        {
            for token in Semantic.childList(.tree, node, Slot.MultiVarDecl.Names) where .table.textOf(.file, token) == name
            {
                return .typeOf(node)
            }
        }

        return 0
    }

    // Returns the type of the variable of rank `index` that `node` declares, or zero with what remains of the rank.
    //
    // A variadic parameter takes every rank from its own.
    private mtd const typeOfVariable(node: NodeId, index: *u64)->NodeId
    {
        let kind = .tree.kindOf(node)
        if kind == .FunctionParamList or kind == .VarDeclList
        {
            let list = kind == .VarDeclList ? cast(u32, Slot.VarDeclList.Children) : cast(u32, Slot.FunctionParamList.Children)
            for child in .tree.listOf(node, list)
            {
                let type = .typeOfVariable(child, index)
                if type
                {
                    return type
                }
            }

            return 0
        }

        let count = kind == .MultiVarDecl ? Semantic.childList(.tree, node, Slot.MultiVarDecl.Names).count : 1
        if deref index < count or .tree.kindOf(.typeOf(node)) == .TypedVariadicType
        {
            return .typeOf(node)
        }

        deref index -= count
        return 0
    }

    // Returns the declaration that `node` stands for, or zero.
    private mtd const resolve(place: DeclId, node: NodeId)->DeclId
    {
        var first = node
        while .tree.kindOf(first) == .MemberAccessExpr
        {
            first = Semantic.child(.tree, first, Slot.MemberAccessExpr.Left)
        }

        first = .tree.kindOf(first) == .GenericArgListExpr ? .tree.slot(first, 0) : first
        for name in .generics where name == .table.textOf(.file, .tree.node(first).token)
        {
            return 0
        }

        return .table.resolve(.file, place, node)
    }

    // Adds the declaration that `node` stands for, whose name is written at `name`.
    //
    // `needsType` says that it is a member of something whose type the tree does not tell.
    private mtd const addReference(names: *Array!{SourceReference}, node, name: NodeId, found: DeclId, needsType = false)
    {
        // `Swag` has its own color, and what follows it has the link.
        let isRuntime = found and .table.decls[found].parent == 0 and .table.nameOf(found) == "Swag"
        if .tree.kindOf(name) != .Identifier or isRuntime
        {
            return
        }

        let offset = .startOf(.tree.node(name).token)
        if found
        {
            if isShown(.table, found)
            {
                names.add({offset, .table.nameOf(found)})
            }

            return
        }

        var known:  string = ""
        var answer: Answer
        if .table.semantics and .table.files[.file].module == 0
        {
            answer = .table.semantics.findName(.file, node, ref known)
        }

        if answer == .Yes or answer == .Unknown and needsType
        {
            names.add({offset, known})
        }
    }

    // Returns the enum that the values of a type have, through its arrays, or zero.
    private mtd const elementOf(type: NodeId, place: DeclId)->DeclId
    {
        var node = type
        for
        {
            switch .tree.kindOf(node)
            {
            case .ArrayType: node = Semantic.child(.tree, node, Slot.ArrayType.Element)
            case .SliceType, .QualifiedType, .NamedType, .TypedVariadicType: node = .tree.slot(node, 0)
            case .Identifier, .MemberAccessExpr: return .table.scopeOf(.table.resolve(.file, place, node))
            default:         return 0
            }
        }
    }
}

// Returns whether the parts of a value have the type of the whole, once arrays are left out.
private func keepsType(kind: AstKind)->bool
{
    switch kind
    {
    case .ArrayLiteral, .ParenExpr, .BinaryExpr, .InitializerExpr, .NamedArgument: return true
    default: return false
    }
}

// Returns whether a declaration has a place in a page.
func isShown(table: *const ScopeTable, id: DeclId)->bool
{
    let kind = table.decls[id].kind
    return kind != .Field and kind != .Global and not table.isHidden(id)
}

private func depthAfter(kind: TokenKind, depth: u32)->u32
{
    switch kind
    {
    case .SymLeftParen, .SymLeftBracket, .SymLeftCurly, .SymAttrStart: return depth + 1
    case .SymRightParen, .SymRightBracket, .SymRightCurly: return depth ? depth - 1 : 0
    default: return depth
    }
}

// Writes the tokens of a declaration without its comments, its margin and the lines that they leave empty.
private struct SignatureWriter
{
    text:       String
    indent:     string     // Margin to remove from each line
    lineStart:  u64        // Where the last line starts in `text`
    margin:     u64        // Bytes of the margin already removed from it
    hasContent: bool       // It has more than blanks
    owesSpace:  bool       // A comment was removed here
}

private impl SignatureWriter
{
    // Adds what separates two tokens.
    mtd addGap(gap: string)
    {
        var at    = 0_u64
        var plain = 0_u64
        while at < gap.count
        {
            if isSpace(gap[at])
            {
                at += 1
                continue
            }

            .add(cut(gap, plain, at), false)
            at    = endOfComment(gap, at, gap.count)
            plain = at
            let count = .text.length
            if count > .lineStart and .text[count - 1] != ' ' and .text[count - 1] != '\t'
            {
                .owesSpace = true
            }
        }

        .add(cut(gap, plain), false)
    }

    mtd add(text: string, isToken: bool)
    {
        var at = 0_u64
        while at < text.count
        {
            let c       = text[at]
            let isBlank = c == ' ' or c == '\t'
            let isEnd   = c == '\n' or c == '\r'
            if .owesSpace and not isBlank and not isEnd
            {
                .text.append(" ")
            }

            .owesSpace = false
            if isEnd
            {
                .endLine(isToken)
                at += hasAt(text, at, "\r\n") ? 2 : 1
                continue
            }

            at += 1
            if not .hasContent
            {
                if isBlank and .margin < .indent.count and c == .indent[.margin]
                {
                    .margin += 1
                    continue
                }

                .margin     = .indent.count
                .hasContent = not isBlank
            }

            .text.append(c)
        }
    }

    mtd endLine(isKept: bool)
    {
        while .text.length > .lineStart and (.text[.text.length - 1] == ' ' or .text[.text.length - 1] == '\t')
        {
            .text.removeBack()
        }

        if isKept or .hasContent
        {
            .text.append("\n")
        }
        else
        {
            .text.removeBack(.text.length - .lineStart)
        }

        .lineStart  = .text.length
        .margin     = 0
        .hasContent = false
    }

    mtd finish()->String
    {
        .endLine(false)
        return trim(.text)
    }
}
