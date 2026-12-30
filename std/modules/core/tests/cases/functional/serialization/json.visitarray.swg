#global private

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
