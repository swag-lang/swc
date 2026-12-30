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
        .unit.parse(source, {allowReserved: true, neverSkip: true})
        if .unit.diagnostics.hasErrors()
        {
            var text: String
            if not .correctSpellings(source.text(), ref text)
            {
                return null
            }

            let corrected = SourceFile.fromText(source.path.toString(), text.toString())
            .unit.parse(ref corrected, {allowReserved: true, neverSkip: true})
            if .unit.diagnostics.hasErrors()
            {
                return null
            }

            .formatParsed(ref corrected, options)
        }
        else
        {
            .formatParsed(source, options)
        }

        return cast(string, .output.toSlice())
    }
}
