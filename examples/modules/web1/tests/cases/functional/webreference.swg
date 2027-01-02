#global #[Swag.StrictSafety]

using Core

// Only web addresses come out of a page.
#test
{
    Swag.require(resolveWebReference("http://a.test/x/y.html", "z z.png") == "http://a.test/x/z%20z.png")
    Swag.require(resolveWebReference("http://a.test/", "file:///etc/passwd").isEmpty())
    Swag.require(resolveWebReference("http://a.test/", "javascript:alert(1)").isEmpty())
}
