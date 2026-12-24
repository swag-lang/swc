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
    // Returns the formatted text of `source`, or null when it does not parse.
    //
    // The reasons are then in the diagnostics of [[Compiler.Formatting.Formatter.unit]]. The text
    // stays valid until the next call.
    mtd format(source: *const SourceFile, options: *const Options)->maybe string
    {
        .unit.parse(source, {allowReserved: true, neverSkip: true})
        if .unit.diagnostics.hasErrors()
        {
            return null
        }

        .model.build(source, ref .unit.tokens, options)
        classify(ref .model, ref .unit.tree)
        if uniformBodies(ref .model)
        {
            .formatRewritten(source, options)
        }
        else
        {
            .arrange()
        }

        return Swag.makeString(.output.storage(), .output.count)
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
        removeRedundantSemicolons(model)
        arrangeComments(model)
        arrangeColumns(model)
        model.render(ref .output)
    }
}
