#global #[Swag.StrictSafety]

#test
{
    let encoded = Percent.encode(cast([..] const u8, "a b/é%"), "/")
    Swag.require(encoded == "a%20b/%C3%A9%25")
    let decoded = expect Percent.decode(encoded.toString())
    Swag.require(cast(string, decoded.toSlice()) == "a b/é%")
    requireError(try Percent.decode("a%2"), Errors.InvalidFormatError)
    requireError(try Percent.decode("a%zz"), Errors.InvalidFormatError)
    let kept = expect Percent.decode("100%.png%2", keepMalformed: true)
    Swag.require(cast(string, kept.toSlice()) == "100%.png%2")
}

#test
{
    Swag.require(Path.toFileUri("/home/a b/#1") == "file:///home/a%20b/%231")

    var result: String
    for row in [{uri: "file:///home/a%20b", path: "/home/a b"},
                {uri: "FILE://localhost/tmp/x", path: "/tmp/x"},
                {uri: "file:///C:/a.png", path: "C:/a.png"},
                {uri: "file://C:/a.png", path: "C:/a.png"}]
    {
        Swag.require(Path.fromFileUri(ref result, row.uri), row.uri)
        Swag.require(result == row.path, row.uri)
    }

    for uri in ["http://host/a", "file://host/share/a", "file:///a%00b", "file:///a%FF", "file:///100%", "file://", "file:relative"]
    {
        Swag.require(not Path.fromFileUri(ref result, uri), uri)
        Swag.require(result.isEmpty(), uri)
    }

    Swag.require(Path.fromFileUri(ref result, "file://host/share/a", allowHost: true))
    Swag.require(result == "//host/share/a")
    Swag.require(Path.fromFileUri(ref result, "file://./100%.png", lenient: true))
    Swag.require(result == "./100%.png")
}
