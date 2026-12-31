#global #[Swag.StrictSafety]
#global public

using Core

// Returns the text of a source as the programs that use a library of its module see it.
//
// Each function that the library gives has no body there: `Swag.Foreign` names it in the library. The code that these
// programs copy or run themselves stays: generic, inline, constant functions and macros. What runs by itself, such as
// `#init` or `#test`, is left out.
//
// The files that the source reads with `#include` come with it. `files` lists them, and `place` is the path of the source
// from the directory of the interface. A path that the source computes stays as it is.
//
// `index` is the place of the source in the sources of `program`, which [[Compiler.lowerSources]] made with
// [[Compiler.LoweringOptions.describesLinks]] and without error. `library` is the
// [[Compiler.ProgramOptions.interfaceName]] of the library, or nothing when there is none: all the code
// then stays.
func writeInterface(source: LoweringSource, index: u32, program: *const LoweredProgram, library: string, place = "", files: [..] const InterfaceFile = [])->String
{
    var writer = InterfaceWriter{file: source.file, syntax: source.syntax}
    writer.moveFiles(place, files)
    if not library.count
    {
        return writer.write()
    }

    for ref it in program.functions where it.source == index and not it.isKept
    {
        writer.removeBody(it.node, Format.toString("Swag.Foreign(\"%\", \"%\")", library, it.symbol.toString()))
    }

    let tree = ref source.syntax.tree
    writer.removeEntries(tree.root)
    return writer.write()
}

// Tells where a file that a source reads with `#include` is in an interface.
struct InterfaceFile
{
    public path:  String     // Path that `#include` reads, from the directory of the source when it is not absolute
    public place: String     // Path from the directory of the interface
}

// Directory of an interface that holds the files which are not beside its sources.
internal const IncludedDirectory = "included"

// Lists the files that a source names itself in `#include`, as in [[InterfaceFile.path]].
internal func includedPaths(source: *const LoweringSource)->Array!{String}
{
    var result: #returntype
    let writer = InterfaceWriter{file: source.file, syntax: source.syntax}
    for token in writer.includedTexts()
    {
        result.add(writer.includedPath(token))
    }

    return result
}

private struct TextChange
{
    start: u64
    end:   u64
    text:  String
}

private struct InterfaceWriter
{
    #[Swag.View]
    file:    *const SourceFile
    #[Swag.View]
    syntax:  *const SyntaxUnit
    changes: Array!{TextChange}
}

// Tells how many delimiters a token opens, less those that it closes.
private func depthOf(kind: TokenKind)->s32
{
    switch kind
    {
    case .SymLeftCurly, .SymLeftParen, .SymLeftBracket, .SymAttrStart: return 1
    case .SymRightCurly, .SymRightParen, .SymRightBracket: return -1
    default: return 0
    }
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
    // A statement without a block of its own goes to its separator or to the end of the line.
    mtd const closingToken(first, last: TokenId, isBlock: bool)->TokenId
    {
        let items = ref .syntax.tokens.items
        var depth = 0_s32
        var at    = first
        for
        {
            depth += depthOf(items[at].kind)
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
        case .SymComma, .SymSemiColon, .SymRightCurly, .EndOfFile:
            return true

        default:
            let start = .endOf(at)
            return Slice.findLinear(cast([..] const u8, .file.slice(start, .startOf(next) - start)), '\n'_u8) != Swag.U64.Max
        }
    }

    // Returns the token that starts the body of the function whose name is at `name`.
    //
    // It is the first one of its kind after `signed`, the last token that the tree gives to the signature, and outside
    // of the delimiters of the signature: a value such as `{}` starts like a body.
    mtd const bodyToken(name, signed: TokenId, kind: TokenKind)->TokenId
    {
        let items = ref .syntax.tokens.items
        var depth = 0_s32
        var at    = name
        while depth != 0 or at <= signed or items[at].kind != kind
        {
            depth += depthOf(items[at].kind)
            at    += 1
        }

        return at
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

        let isShort = tree.node(node).flags & NodeFlag.FuncShort != 0
        let name    = tree.slot(node, cast(u32, Slot.FunctionDecl.Name))
        var signed  = name
        for slot in [cast(u32, Slot.FunctionDecl.Params), cast(u32, Slot.FunctionDecl.ReturnType)]
        {
            let part = tree.slot(node, slot)
            signed = part != 0 ? Math.max(signed, .lastToken(part)) : signed
        }

        for constraint in tree.listOf(node, cast(u32, Slot.FunctionDecl.Constraints))
        {
            signed = Math.max(signed, .lastToken(constraint))
        }

        let first = .bodyToken(name, signed, isShort ? .SymEqualGreater : .SymLeftCurly)
        let last  = .closingToken(first, .lastToken(body), not isShort)
        var start = tree.node(node).token
        while start != 0 and
              .syntax.tokens.items[start].kind != .KwdFunc and
              .syntax.tokens.items[start].kind != .KwdMtd
        {
            start -= 1
        }

        let close = .attributeEndBefore(start)
        if close == NoToken
        {
            .changes.add(TextChange{.startOf(start), .startOf(start), String.join("#[", attribute, "] ")})
        }
        else
        {
            let previous = .syntax.tokens.items[close - 1].kind
            let prefix = previous == .SymAttrStart ? "" : (previous == .SymComma ? " " : ", ")
            .changes.add(TextChange{.startOf(close), .startOf(close), String.join(prefix, attribute)})
        }

        var end = last
        while .syntax.tokens.items[end + 1].kind == .SymSemiColon
        {
            end += 1
        }

        // A following block would become the function body unless a separator intervenes.
        let following = .syntax.tokens.items[end + 1].kind
        let separator = following == .SymLeftCurly ? "," : (.isStatementEnd(end) ? "" : "\n")
        .changes.add(TextChange{.endOf(first - 1), .endOf(end), separator})
    }

    // Finds the attribute list that belongs to the function, across a visibility modifier if present.
    mtd const attributeEndBefore(start: TokenId)->TokenId
    {
        let items = ref .syntax.tokens.items
        var at    = start
        while at > 0
        {
            let word = items[at - 1].kind
            if word != .KwdPublic and word != .KwdPrivate and word != .KwdInternal
            {
                break
            }

            at -= 1
        }

        if at == 0 or items[at - 1].kind != .SymRightBracket
        {
            return NoToken
        }

        let close = at - 1
        var depth = 1_u32
        at = close
        while at > 0
        {
            at -= 1
            let kind = items[at].kind
            if kind == .SymRightBracket
            {
                depth += 1
            }
            else if kind == .SymLeftBracket or kind == .SymAttrStart
            {
                depth -= 1
                if depth == 0
                {
                    if kind == .SymAttrStart and (at == 0 or items[at - 1].kind != .CompilerGlobal)
                    {
                        return close
                    }

                    break
                }
            }
        }

        return NoToken
    }

    // Lists the tokens of the texts that `#include` receives without a computation.
    mtd const includedTexts()->Array!{TokenId}
    {
        var result: #returntype
        let tree = ref .syntax.tree
        for ref node in tree.nodes where node.kind == .CompilerCallOne and .syntax.tokens.items[node.token].kind == .CompilerInclude
        {
            let argument = tree.node(node.a)
            if argument.kind == .StringLiteral and .syntax.tokens.items[argument.token].kind == .StringLine
            {
                result.add(argument.token)
            }
        }

        return result
    }

    // Returns the path that `#include` reads for a text.
    mtd const includedPath(token: TokenId)->String
    {
        let text = cast(string, .file.slice(.startOf(token) + 1, .syntax.tokens.lengthOf(token) - 2))
        return Path.isRooted(text) ? String.from(text) : Path.combine(Path.directoryName(.file.path.toString()), text)
    }

    // Changes the paths of the files that are not at the same distance of the source any more.
    mtd moveFiles(place: string, files: [..] const InterfaceFile)
    {
        var above: String
        for letter in cast([..] const u8, place) where Path.isDirectorySeparator(letter)
        {
            above.append("../")
        }

        for token in .includedTexts()
        {
            let path = .includedPath(token)
            for ref file in files where file.path == path and Utf8.startsWith(cast([..] const u8, file.place), IncludedDirectory)
            {
                .changes.add(TextChange{.startOf(token), .endOf(token), String.join("\"", above, file.place, "\"")})
                break
            }
        }
    }

    // Removes what runs without being called.
    mtd removeEntries(node: NodeId)
        where ends .changes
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
                var end   = .closingToken(first, .lastToken(child), tree.kindOf(child) == .CompilerFunc)
                while .syntax.tokens.items[end + 1].kind == .SymComma or .syntax.tokens.items[end + 1].kind == .SymSemiColon
                {
                    end += 1
                }
                .changes.add(TextChange{.startOf(first), .endOf(end), ""})

            case .TopLevelBlock, .NamespaceDecl, .AccessModifier, .AttributeList,
                 .CompilerIf, .CompilerSwitch, .CompilerSwitchCase:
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
        var at   = 0_u64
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
