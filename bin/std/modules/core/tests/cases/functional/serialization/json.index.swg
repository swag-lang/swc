#global private

// The index preserves duplicate property names and byte ranges of every value.
#test
{
    const Source = " {\"a\\/\":[1.20e-3,\"x\\u0041\",false,null],\"a\\/\":{}}\n"
    var reader: Serialization.Read.Json
    let nodes = expect reader.indexValues(Source, 7)
    Swag.require(nodes.count == 7)
    Swag.require(nodes[0].kind == .Object and nodes[0].parent == Swag.U64.Max)
    Swag.require(nodes[0].start == 1 and nodes[0].end == Source.count - 1)

    let first  = nodes[1]
    let second = nodes[6]
    Swag.require(first.kind == .Array and first.parent == 0 and first.ordinal == 0)
    Swag.require(second.kind == .Object and second.parent == 0 and second.ordinal == 1)
    Swag.require(Source[first.keyStart until first.keyEnd] == "\"a\\/\"")
    Swag.require(Source[first.keyStart until first.keyEnd] == Source[second.keyStart until second.keyEnd])
    Swag.require(Source[second.start until second.end] == "{}")

    for spelling, slot in ["1.20e-3", "\"x\\u0041\"", "false", "null"]
    {
        let value = nodes[2 + slot]
        Swag.require(value.parent == 1 and value.ordinal == slot and value.keyEnd == 0)
        Swag.require(Source[value.start until value.end] == spelling)
    }

    Swag.require(nodes[2].kind == .Number and nodes[3].kind == .String)
    Swag.require(nodes[4].kind == .Boolean and nodes[5].kind == .Null)
}

// The same parser rejects malformed leaf spellings and container boundaries.
#test
{
    var reader: Serialization.Read.Json
    for source in ["{\"a\":1,}", "[0,]", "[01]", "{\"a\" 1}", "\"\\uD800\"", "{} []"]
    {
        var error: Swag.Error
        discard catch reader.indexValues(source, 16) into error
        Swag.require(error.value() is Serialization.SyntaxError, source)
    }

    var error: Swag.Error
    discard catch reader.indexValues("[1,2]", 2) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Visiting a named sequence leaves the surrounding document out of the object index.
#test
{
    const Source = "{\"meta\":{\"items\":[false]},\"items\":[1,2,3],\"tail\":true}"
    var reader: Serialization.Read.Json
    var sum:    s64
    let present = expect reader.visitArray(Source, "items", func|result = ref sum|(element) fail
    {
        deref result += try element.readNative!{s64}()
        return true
    })
    Swag.require(present and sum == 6)

    const Incomplete = "{\"items\":[12,"
    var first: s64
    let stopped = expect reader.visitArray(Incomplete, "items", func|result = ref first|(element) fail
    {
        deref result = try element.readNative!{s64}()
        return false
    })
    Swag.require(stopped and first == 12)

    var failure: Swag.Error
    discard catch reader.visitArray("{\"items\":[1],\"items\":[2]}", "items", func(element) fail
    {
        discard try element.readNative!{s64}()
        return true
    }) into failure
    Swag.require(failure.value() is Errors.SyntaxError)
}
