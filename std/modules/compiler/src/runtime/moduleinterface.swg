#global public

using Core

// Returns the text of a source as the programs that use a library of its module see it.
//
// Each function that the library gives has no body there: `Swag.Foreign` names it in the library. The code that these
// programs copy or run themselves stays: generic, inline, constant functions and macros. What runs by itself, such as
// `#init` or `#test`, is left out.
//
// `index` is the place of the source in the sources of `program`, which [[Compiler.lowerSources]] made with
// [[Compiler.LoweringOptions.describesLinks]] and without error. `library` is the
// [[Compiler.ProgramOptions.interfaceName]] of the library.
func writeInterface(source: LoweringSource, index: u32, program: *const LoweredProgram, library: string)->String
{
    var writer = InterfaceWriter{file: source.file, syntax: source.syntax}
    for ref it in program.functions where it.source == index and not it.isKept
    {
        writer.removeBody(it.node, Format.toString("#[Swag.Foreign(\"%\", \"%\")] ", library, it.symbol.toString()))
    }

    let tree = ref source.syntax.tree
    writer.removeEntries(tree.root)
    return writer.write()
}

private struct TextChange
{
    start: u64
    end:   u64
    text:  String
}

private struct InterfaceWriter
{
    file:    *const SourceFile
    syntax:  *const SyntaxUnit
    changes: Array!{TextChange}
}

private impl InterfaceWriter
{
    mtd const startOf(token: TokenId)->u64 => .syntax.tokens.items[token].start
    mtd const endOf(token: TokenId)->u64   => .startOf(token) + .syntax.tokens.lengthOf(token)

    // Returns the last token of a node and of what it holds, without the delimiters that close it.
    mtd const lastToken(node: NodeId)->TokenId
    {
        let tree   = ref .syntax.tree
        var result = tree.node(node).token == NoToken ? 0_u32 : tree.node(node).token
        var inside: Array!{NodeId}
        tree.children(node, ref inside)
        for child in inside where child != 0
        {
            result = Math.max(result, .lastToken(child))
        }

        return result
    }

    // Returns the last token of the code that starts at `first` and goes at least to `last`, its delimiters included.
    //
    // A statement without a block of its own goes to the end of the line or to its `;`.
    mtd const closingToken(first, last: TokenId, isBlock: bool)->TokenId
    {
        let items = ref .syntax.tokens.items
        var depth = 0_s32
        var at    = first
        while true
        {
            switch items[at].kind
            {
            case .SymLeftCurly, .SymLeftParen, .SymLeftBracket, .SymAttrStart:
                depth += 1

            case .SymRightCurly, .SymRightParen, .SymRightBracket:
                depth -= 1

            default:
                break
            }

            if depth <= 0 and at >= last and (isBlock or .isStatementEnd(at))
            {
                return at
            }

            at += 1
        }
    }

    mtd const isStatementEnd(at: TokenId)->bool
    {
        let next = at + 1
        switch .syntax.tokens.items[next].kind
        {
        case .SymSemiColon, .SymRightCurly, .EndOfFile:
            return true

        default:
            let start = .endOf(at)
            return Slice.findLinear(cast([..] const u8, .file.slice(start, .startOf(next) - start)), '\n'_u8) != Swag.U64.Max
        }
    }

    // Replaces the body of a function by the attribute that tells where it is.
    mtd removeBody(node: NodeId, attribute: String)
    {
        let tree = ref .syntax.tree
        let body = tree.slot(node, cast(u32, Slot.FunctionDecl.Body))
        if body == 0
        {
            return
        }

        // The body starts after the last token of the signature.
        let isShort = tree.node(node).flags & NodeFlag.FuncShort != 0
        var first   = tree.slot(node, cast(u32, Slot.FunctionDecl.Name))
        for slot in [cast(u32, Slot.FunctionDecl.Params), cast(u32, Slot.FunctionDecl.ReturnType), cast(u32, Slot.FunctionDecl.Constraints)]
        {
            let part = tree.slot(node, slot)
            first = part != 0 ? Math.max(first, .lastToken(part)) : first
        }

        while .syntax.tokens.items[first].kind != (isShort ? TokenKind.SymEqualGreater : TokenKind.SymLeftCurly)
        {
            first += 1
        }

        let last  = .closingToken(first, .lastToken(body), not isShort)
        var start = tree.node(node).token
        while start != 0 and .syntax.tokens.items[start].kind != .KwdFunc and .syntax.tokens.items[start].kind != .KwdMtd
        {
            start -= 1
        }

        .changes.add(TextChange{.startOf(start), .startOf(start), attribute})
        // Without the `;`, a block that comes next would be the body.
        let isClosed = .syntax.tokens.items[last + 1].kind == .SymSemiColon
        .changes.add(TextChange{.endOf(first - 1), .endOf(last), isClosed ? "" : ";"})
    }

    // Removes what runs without being called.
    mtd removeEntries(node: NodeId)
    {
        let tree = ref .syntax.tree
        var inside: Array!{NodeId}
        tree.children(node, ref inside)
        for child in inside where child != 0
        {
            switch tree.kindOf(child)
            {
            case .CompilerFunc, .CompilerShortFunc:
                let first = tree.node(child).token
                .changes.add(TextChange{.startOf(first), .endOf(.closingToken(first, .lastToken(child), tree.kindOf(child) == .CompilerFunc)), ""})

            case .TopLevelBlock, .NamespaceDecl, .AccessModifier, .AttributeList, .CompilerIf, .CompilerSwitch, .CompilerSwitchCase:
                .removeEntries(child)

            default:
                break
            }
        }
    }

    mtd write()->String
    {
        .changes.sort(func(a, b) => a.start <=> b.start)
        let text = cast(string, .file.slice(0, .file.count()))
        var result: String
        var at = 0_u64
        for ref change in .changes where change.start >= at
        {
            result.append(text[at until change.start])
            result.append(change.text)
            at = change.end
        }

        result.append(text[at until text.count])
        return result
    }
}
