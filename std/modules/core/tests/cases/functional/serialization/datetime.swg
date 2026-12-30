#global private

// A date reads back from its text, the one that no one has set too, and nothing after it is lost in silence.
#test
{
    func readJson(text: string)->Time.DateTime fail
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let value = try decoder.readAll!{Time.DateTime}(text)
        defer Memory.delete(value)
        return deref value
    }

    func writeJson(value: Time.DateTime)->String fail
    {
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        var output:  ConcatBuffer
        try encoder.writeAll(ref output, value)
        return output.moveToString()
    }

    for value in [Time.DateTime{}, {2024, 2, 29, 1, 2, 3, 456}, {9999, 12, 31, 23, 59, 59, 999}]
    {
        let text = expect writeJson(value)
        Swag.require((expect readJson(text)) == value)
    }

    Swag.require((expect readJson("\"2024-02-29T01:02:03\"")) == Time.DateTime{2024, 2, 29, 1, 2, 3, 0})
    for text in ["\"2024-02-29 noon\"", "\"2024-02-29T01:02:03+02:00\"", "\"2024-02-30\"", "\"0000-00-01\""]
    {
        requireError(try readJson(text), Errors.SyntaxError)
    }
}
