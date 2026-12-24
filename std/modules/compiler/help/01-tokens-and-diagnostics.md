# Tokens and diagnostics

The front end works on values that its caller owns. A [[Compiler.SourceFile]] holds the text, and a
[[Compiler.SyntaxUnit]] holds what the compiler learned about it. Nothing prints, reads a setting of
the process, or outlives these two values.

```swag
using Core, Compiler

func countNames(path, text: string)->u64
{
    let source = SourceFile.fromText(path, text)
    var unit: SyntaxUnit
    unit.lex(ref source)

    var count = 0_u64
    for ref token in unit.tokens.items where token.kind == .Identifier
    {
        count += 1
    }

    return count
}
```

Use [[Compiler.SourceFile.fromFile]] to read a file. Keep the unit and lex the next source with it:
its storage is reused.

## Tokens point into the source

A [[Compiler.Token]] is eight bytes: an offset, a length, a kind and flags. It holds no text, so the
source must outlive the use of its spelling. Ask [[Compiler.TokenList.lengthOf]] for the length, which
also answers for a token of 65535 bytes or more.

```swag
let token = unit.tokens.items[index]
let text  = source.slice(token.start, unit.tokens.lengthOf(index))
```

Whitespace and comments leave no token. What the grammar needs from them is in the
[[Compiler.TokenFlags]] of the token that follows: `BlankBefore`, `EolBefore`. The bytes between two
tokens are the trivia itself, which is how a formatter finds the comments again.

The list always ends with one [[Compiler.TokenKind.EndOfFile]] token, whatever the text holds.

## Errors do not stop the lexer

Every message goes to `unit.diagnostics`. A [[Compiler.Diagnostic]] has an identifier to test, a byte
range to underline, and a complete English text.

```swag
for ref item in unit.diagnostics.items
{
    let at = source.locationOf(item.start)
    Console.printf("%:%:%: %\n", source.path, at.line, at.column, item.message)
}
```

The first call to [[Compiler.SourceFile.locationOf]] indexes the lines, so declare the source with
`var` when you report. Lines and columns count from one, and a column counts bytes.

A token reports its first error only, because the next ones are usually consequences.

## Sources excluded by `#global if`

A source that starts with a false `#global if` costs nothing: the lexer stops there and sets
`unit.tokens.skipped`. It decides only the conditions it can read alone, which are `true`, `false`,
and one comparison of `#os` or `#command`. Any other condition keeps the source.
[[Compiler.LexOptions]] gives the target and the command to compare with. Set `neverSkip` in a tool
that must read every source, such as a formatter.
