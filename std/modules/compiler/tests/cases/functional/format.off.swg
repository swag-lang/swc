#global #[Swag.StrictSafety]

// Line comment disables number formatting.
#test
{
    const Source = """
        #assert(0xabcd)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xabcd)

        """

    const Expected = """
        #assert(0xABCD)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xABCD)

        """

    requireFormat(Source, Expected, "hex-literal-case = upper")
}

// No on comment_ rest of file raw.
#test
{
    const Source = """
        #assert(0xabcd)
        // swc-format off
        #assert(0xabcd)
        #assert(0xabcd)

        """

    const Expected = """
        #assert(0xABCD)
        // swc-format off
        #assert(0xabcd)
        #assert(0xabcd)

        """

    requireFormat(Source, Expected, "hex-literal-case = upper")
}

// Multiple regions.
#test
{
    const Source = """
        #assert(0xabcd)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xabcd)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xabcd)

        """

    const Expected = """
        #assert(0xABCD)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xABCD)
        // swc-format off
        #assert(0xabcd)
        // swc-format on
        #assert(0xABCD)

        """

    requireFormat(Source, Expected, "hex-literal-case = upper")
}

// Block comment.
#test
{
    const Source = """
        #assert(0xabcd)
        /* swc-format off */
        #assert(0xabcd)
        /* swc-format on */
        #assert(0xabcd)

        """

    const Expected = """
        #assert(0xABCD)
        /* swc-format off */
        #assert(0xabcd)
        /* swc-format on */
        #assert(0xABCD)

        """

    requireFormat(Source, Expected, "hex-literal-case = upper")
}

// Custom markers.
#test
{
    const Source = """
        #assert(0xabcd)
        // fmt:off
        #assert(0xabcd)
        // fmt:on
        #assert(0xabcd)

        """

    const Expected = """
        #assert(0xABCD)
        // fmt:off
        #assert(0xabcd)
        // fmt:on
        #assert(0xABCD)

        """

    const Style = """
        hex-literal-case = upper
        format-off-comment = fmt:off
        format-on-comment = fmt:on

        """
    requireFormat(Source, Expected, Style)
}

// Comment reflow keeps the complete custom format markers.
#test
{
    const Source = """
        // formatter stop preserving the contents inside this region
        const X = 1
        // formatter resume with normal formatting after this region
        const Y = 2

        """
    const Style = """
        format-off-comment = formatter stop
        format-on-comment = formatter resume
        comment-reflow = reflow
        column-limit = 22

        """
    requireUnchanged(Source, Style)
}

// The \r\n immediately after "// swc-format off" is already in the disabled
// region (state flips after emitting the comment), so it passes through raw.
// The \r\n after "// swc-format on" is back in enabled mode and is rewritten.
#test
{
    const Source = "#assert(1)\r\n// swc-format off\r\n#assert(2)\r\n// swc-format on\r\n#assert(3)\r\n"

    const Expected = "#assert(1)\n// swc-format off\r\n#assert(2)\r\n// swc-format on\n#assert(3)\n"

    requireFormat(Source, Expected, "end-of-line-style = lf")
}
