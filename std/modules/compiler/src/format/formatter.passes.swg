#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

impl Formatter
{
    // Formats the source described by the primary syntax unit.
    private mtd formatParsed(source: *const SourceFile, options: *const Options)
    {
        .model.build(source, ref .unit.tokens, options)
        classify(ref .model, ref .unit.tree)
        if uniformBodies(ref .model)
        {
            .formatRewritten(source, options)
        }
        else
        {
            .arrange(options.formatOffComment, options.formatOnComment)
        }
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
        // The markers can still show the previous output until the final render.
        var rewritten: SourceFile
        scope
        {
            var intermediate: Array!{u8}
            .model.render(ref intermediate)
            rewritten = SourceFile.fromText("", cast(string, intermediate.toSlice()))
        }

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
