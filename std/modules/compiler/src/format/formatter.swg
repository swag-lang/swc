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
    // Returns the formatted text of `source`, correcting noncanonical number spellings.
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
            if not .correctNumbers(input.text(), ref text)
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
            .arrange()
        }

        return Swag.makeString(.output.storage(), .output.count)
    }

    // Applies the lexer's numeric edits in source order before formatting a source with those spellings.
    private mtd const correctNumbers(source: string, corrected: *String)->bool
    {
        var first = 0_u64
        for ref item in .unit.diagnostics.items where item.severity == .Error
        {
            if item.id != .LexErrLeadingZero and item.id != .LexErrNumberMarkerCase
            {
                return false
            }

            for ref edit in item.edits
            {
                corrected.append(source[first until edit.start])
                corrected.append(edit.text.toString())
                first = edit.start + edit.length
            }
        }

        corrected.append(source[first until source.count])
        return true
    }

    // Formats the source after `uniformBodies` changed its tokens, which needs a new tree.
    private mtd formatRewritten(source: *const SourceFile, options: *const Options)
    {
        .model.render(ref .output)
        let rewritten = SourceFile.fromText("", Swag.makeString(.output.storage(), .output.count))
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

        .arrange()
    }

    // Runs the passes and writes the text. Each pass relies on what the previous ones did.
    private mtd arrange()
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
        arrangeComments(model)
        arrangeColumns(model)
        model.render(ref .output)
    }
}
