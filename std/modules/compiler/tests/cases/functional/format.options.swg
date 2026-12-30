#global #[Swag.StrictSafety]

private func requireConfigError(text: string, line: u32, message: string, loc = #callerlocation)
{
    var options = Formatting.Options{}
    catch options.load(text) as e
    {
        if e is Formatting.ConfigError as error
        {
            Swag.require(error.line == line and error.message == message, "", loc)
            return
        }
    }

    Swag.require(false, "expected a configuration error", loc)
}

// Each kind of value, with comments, quotes, blanks and either line ending.
#test
{
    var options = Formatting.Options.of(.Preserve)
    expect options.load("""
        # A comment
        indent-width=2  # another
          brace-style = allman\r
        space-after-comma = on
        space-before-comma = 0
        column-limit = "80"

        format-off-comment = 'no # format'

        """)
    Swag.require(options.indentWidth == 2 and options.braceStyle == .Allman and options.columnLimit == 80)
    Swag.require(options.spaceAfterComma == .Yes and options.spaceBeforeComma == .No)
    Swag.require(options.formatOffComment == "no # format")
    Swag.require(options.indentStyle == .Preserve)
}

// A style replaces every option, and the other lines apply on top of it wherever it stands.
#test
{
    var options = Formatting.Options.of(.Preserve)
    options.tabWidth = 8
    expect options.load("indent-width = 2\nstyle = swag")
    Swag.require(options.indentWidth == 2 and options.tabWidth == 4 and options.braceStyle == .Allman)
    expect options.load("style = preserve")
    Swag.require(options.indentWidth == 4 and options.braceStyle == .Preserve)
}

// The errors have the line of the entry.
#test
{
    requireConfigError("\n\nindent-width", 3, "expected 'name = value'")
    requireConfigError("= 4", 1, "missing option name")
    requireConfigError("indentWidth = 4", 1, "unknown option")
    requireConfigError("# a\nindent-size = 4", 2, "unknown option")
    requireConfigError("indent-width = four", 1, "expected a number")
    requireConfigError("indent-width = 4x", 1, "expected a number")
    requireConfigError("indent-width = 99999999999", 1, "expected a number")
    requireConfigError("brace-style = kr", 1, "this option does not accept this value")
    requireConfigError("logical-operator-break-position = none", 1, "this option does not accept this value")
    requireConfigError("space-after-comma = maybe", 1, "this option does not accept this value")
    requireConfigError("format-on-comment = 'on", 1, "unterminated quoted value")
}

// Each complete style stays readable as a configuration without a style line.
#test
{
    for style in [Formatting.Style.Preserve, Formatting.Style.Swag]
    {
        let expected = Formatting.Options.of(style).toText()
        var options  = Formatting.Options.of(style == .Preserve ? .Swag : .Preserve)
        expect options.load(expected.toString())
        Swag.require(options.toText() == expected)
    }
}
