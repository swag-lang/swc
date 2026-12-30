#global #[Swag.StrictSafety]

#test
{
    var result: String
    for row in [{reference: "a/b.png", base: "", path: "a/b.png"},
                {reference: ".\\a//b.png", base: "", path: "a/b.png"},
                {reference: "a/../b.png", base: "", path: "b.png"},
                {reference: "../images/c.png", base: "book/text", path: "book/images/c.png"},
                {reference: "..", base: "book", path: ""}]
    {
        Swag.require(Path.resolveContained(ref result, row.reference, row.base), row.reference)
        Swag.require(result == row.path, row.reference)
    }

    for row in [{reference: "../a", base: ""},
                {reference: "a/../../b", base: ""},
                {reference: "../../a", base: "book"},
                {reference: "/etc/passwd", base: "book"},
                {reference: "\\\\host\\share", base: ""},
                {reference: "C:/a", base: ""},
                {reference: "file:a", base: ""}]
    {
        Swag.require(not Path.resolveContained(ref result, row.reference, row.base), row.reference)
        Swag.require(result.isEmpty(), row.reference)
    }
}
