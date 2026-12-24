// Own line.
#test
{
    const Source = "#[Swag.Inline] func foo() {}\n"

    const Expected = """#[Swag.Inline]
                        func foo() {}
                        """

    requireFormat(Source, Expected, "attribute-placement = own-line")
}

// Parameter stays inline.
#test
{
    const Source = "func foo(a: s32, #[Swag.Named] b: s32) {}\n"

    requireUnchanged(Source, "attribute-placement = own-line")
}

// Inline.
#test
{
    const Source = """#[Swag.Inline]
                      func foo() {}
                      """

    const Expected = "#[Swag.Inline] func foo() {}\n"

    requireFormat(Source, Expected, "attribute-placement = inline")
}

// Break after attribute.
#test
{
    const Source = "#[Swag.Inline] func foo() {}\n"

    const Expected = """#[Swag.Inline]
                        func foo() {}
                        """

    requireFormat(Source, Expected, "break-after-attribute = true")
}

// Grouped.
#test
{
    const Source = """#[Swag.Inline]
                      #[Swag.ConstExpr]
                      func foo() {}
                      """

    const Expected = """#[Swag.Inline, Swag.ConstExpr]
                        func foo() {}
                        """

    requireFormat(Source, Expected, "attribute-placement = grouped")
}

// Sort arguments.
#test
{
    const Source = """#[Swag.Overload, Swag.ConstExpr]
                      func foo() {}
                      func foo(x: s32) {}
                      """

    const Expected = """#[Swag.ConstExpr, Swag.Overload]
                        func foo() {}
                        func foo(x: s32) {}
                        """

    requireFormat(Source, Expected, "sort-attribute-arguments = true")
}

// Sort arguments with different piece counts.
#test
{
    const Source = """#[Long.Namespace.Attribute, A]
                      func foo() {}
                      """

    const Expected = """#[A, Long.Namespace.Attribute]
                        func foo() {}
                        """

    requireFormat(Source, Expected, "sort-attribute-arguments = true")
}

// Space after attribute comma.
#test
{
    const Source = """#[Swag.ConstExpr,Swag.Inline]
                      func foo() {}
                      """

    const Expected = """#[Swag.ConstExpr, Swag.Inline]
                        func foo() {}
                        """

    requireFormat(Source, Expected, "space-after-attribute-comma = true")
}
