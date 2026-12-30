#global #[Swag.StrictSafety]
#global public

// Holds what the front end knows about one source: its tokens, its syntax and what is wrong with it.
struct SyntaxUnit
{
    public tokens:      TokenList          // Tokens of the source
    public tree:        SyntaxTree         // Syntax of the source, empty until [[Compiler.SyntaxUnit.parse]]
    public diagnostics: DiagnosticList     // Errors, notes and suggestions, in source order
}

impl SyntaxUnit
{
    // Lexes `source`, replacing the previous content.
    mtd lex(source: *const SourceFile, options: LexOptions = {})
        where ends .diagnostics.items
        where ends .tokens.items
    {
        .diagnostics.clear()
        tokenize(source, ref .tokens, ref .diagnostics, options)
    }

    // Lexes and parses `source`, replacing the previous content.
    //
    // A source that its leading `#global if` excludes gets an empty tree. A thread with 512 KiB of stack is enough for
    // any source, with the default options.
    mtd parse(source: *const SourceFile, options: LexOptions = {}, parseOptions: ParseOptions = {})
        where ends .diagnostics.items
        where ends .tokens.items
        where ends .tree.nodes
        where ends .tree.pool
    {
        .lex(source, options)
        .parseLexed(source, parseOptions)
    }

    // Parses the tokens that the last [[Compiler.SyntaxUnit.lex]] of `source` left, replacing the tree.
    //
    // A compiler that stops at the first layer with an error calls it only without a lexical one.
    mtd parseLexed(source: *const SourceFile, parseOptions: ParseOptions = {})
        where ends .tree.nodes
        where ends .tree.pool
    {
        .tree.clear()
        if not .tokens.skipped
        {
            parseTokens(source, ref .tokens, ref .tree, ref .diagnostics, parseOptions)
        }
    }
}
