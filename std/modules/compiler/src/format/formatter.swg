#global public
#global namespace Formatting

using Core

// Rewrites the layout of a source.
//
// It keeps its storage from one source to the next, so one formatter serves many files. It reads and
// writes no file.
//
// ```
// var formatter: Compiler.Formatting.Formatter
// let source  = Compiler.SourceFile.fromText("a.swg", "func f(){}")
// let options = Compiler.Formatting.Options{}
// let text    = formatter.format(ref source, ref options)
// ```
struct Formatter
{
    public unit: SyntaxUnit     // Syntax of the last source, with its diagnostics

    private
    {
        rewritten: SyntaxUnit     // Syntax of the text that the first pass gives, if it changes tokens
        model:     Model
        output:    Array!{u8}
    }
}

impl Formatter
{
    // Returns the formatted text of `source`, applying canonical spelling and modifier order.
    //
    // Returns null when other syntax errors prevent formatting. Those diagnostics are in [[Compiler.Formatting.Formatter.unit]]. The text
    // stays valid until the next call.
    mtd format(source: *const SourceFile, options: *const Options)->maybe string
    {
        var corrected: SourceFile
        var input = source
        .unit.parse(input, {allowReserved: true, neverSkip: true})
        if .unit.diagnostics.hasErrors()
        {
            var text: String
            if not .correctSpellings(input.text(), ref text)
            {
                return null
            }

            corrected = SourceFile.fromText(input.path.toString(), text.toString())
            input = ref corrected
            .unit.parse(input, {allowReserved: true, neverSkip: true})
            if .unit.diagnostics.hasErrors()
            {
                return null
            }
        }

        .model.build(input, ref .unit.tokens, options)
        classify(ref .model, ref .unit.tree)
        if uniformBodies(ref .model)
        {
            .formatRewritten(input, options)
        }
        else
        {
            .arrange(options.formatOffComment, options.formatOnComment)
        }

        return cast(string, .output.toSlice())
    }

    // Applies unambiguous syntax edits before laying out the corrected source.
    private mtd const correctSpellings(source: string, corrected: *String)->bool
    {
        var edits: Array!{DiagnosticEdit}
        for ref item in .unit.diagnostics.items where item.severity == .Error
        {
            if item.id != .LexErrLeadingZero and item.id != .LexErrNumberMarkerCase and
               item.id != .ParserErrStorageBeforeAccess and item.id != .ParserErrExplicitReceiver and
               item.id != .ParserErrStackedAttributes and item.id != .ParserErrAnonymousStructNeedsKeyword and
               item.id != .ParserErrUnconditionalWhile and item.id != .ParserErrForMissingBinding and
               item.id != .ParserErrReturnFunctionNeedsParentheses
            {
                return false
            }

            if item.edits.isEmpty()
            {
                return false
            }

            edits.add(item.edits.toSlice())
        }

        edits.sort(func||(a, b) => a.start <=> b.start)
        var first = 0_u64
        for ref edit in edits
        {
            corrected.append(source[first until edit.start])
            corrected.append(edit.text.toString())
            first = edit.start + edit.length
        }

        corrected.append(source[first until source.count])
        return true
    }

    // Formats the source after `uniformBodies` changed its tokens, which needs a new tree.
    private mtd formatRewritten(source: *const SourceFile, options: *const Options)
    {
        .model.render(ref .output)
        let rewritten = SourceFile.fromText("", cast(string, .output.toSlice()))
        .rewritten.parse(ref rewritten, {allowReserved: true, neverSkip: true})
        if .rewritten.diagnostics.hasErrors()
        {
            .model.build(source, ref .unit.tokens, options)
            classify(ref .model, ref .unit.tree)
        }
        else
        {
            .model.build(ref rewritten, ref .rewritten.tokens, options)
            classify(ref .model, ref .rewritten.tree)
        }

        .arrange(options.formatOffComment, options.formatOnComment)
    }

    // Runs the passes and writes the text. Each pass relies on what the previous ones did.
    private mtd arrange(off, on: string)
    {
        let model = ref .model
        arrangeUsings(model)
        arrangeStatements(model)
        arrangeAttributes(model)
        arrangeShortBlocks(model)
        arrangeCaseBodies(model)
        arrangeBraces(model)
        arrangeBlanks(model)
        arrangeSpaces(model)
        arrangeIndents(model)
        arrangeWraps(model)
        if model.options.caseValuesWrap != .Preserve
        {
            arrangeCaseBodies(model)
        }

        arrangeCaseBlanks(model)
        arrangeComments(model, off, on)
        arrangeColumns(model)
        model.render(ref .output)
    }
}
