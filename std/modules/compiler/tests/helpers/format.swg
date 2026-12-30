#global #[Swag.StrictSafety]
#global internal

using Core

// Requires `source` to become `expected`, which must be stable.
//
// `style` holds the lines of an option file, on top of the options that preserve everything.
func requireFormat(source, expected, style: string, loc = #callerlocation)
{
    var options = Formatting.Options.of(.Preserve)
    expect options.load(style)
    var formatter: Formatting.Formatter
    requireText(ref formatter, source, expected, ref options, loc)
    requireText(ref formatter, expected, expected, ref options, loc)
}

// Requires `source` to stay as it is.
func requireUnchanged(source, style: string, loc = #callerlocation)
{
    requireFormat(source, source, style, loc)
}

private func requireText(formatter: *Formatting.Formatter, source, expected: string, options: *const Formatting.Options, loc: Swag.SourceCodeLocation)
{
    let file   = SourceFile.fromText("format.swg", source)
    let result = formatter.format(ref file, options) orelse ""
    if result != expected
    {
        Swag.require(false, Format.toString("expected:\n%\nactual:\n%", expected, result), loc)
    }
}
