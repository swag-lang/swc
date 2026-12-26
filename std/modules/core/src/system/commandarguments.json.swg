#global public
#global namespace Commands

using Core.Errors

// Writes the properties of the JSON object `object` as argument tokens, in the order they come.
//
// A text gives its content, a number or a boolean its spelling, an array one token per element, and
// a nested object its own properties, named through it with a '.'. A null leaves the argument out.
// Fails when `object` is not a valid JSON object, or for an array or object inside an array.
func argumentsFromJson(object: string)->Array!{String} fail
{
    var result: #returntype
    try appendJsonObject(ref result, "", object)
    return result
}

private func appendJsonObject(result: *Array!{String}, prefix, object: string) fail
{
    var reader: Serialization.Read.Json
    try reader.startRead(object)
    discard try reader.beginStruct(null, null)
    var names: Array!{String}
    for property in reader.objectProperties(reader.objects.backPtr())
    {
        names.add(String.from(property.name))
    }

    for property in names
    {
        let source = Latin1.trim(try reader.objectPropertySource(property.toString()) orelse "")
        var name   = String.from(prefix)
        name.append(property.toString())
        if source.count and source[0] == '{'
        {
            name.append('.'_u8)
            try appendJsonObject(result, name, source)
        }
        else if source.count and source[0] == '['
        {
            var items: Serialization.Read.Json
            discard try items.visitArray(source, "", func|result, ref name|(item)->bool fail
            {
                try appendJsonValue(result, name, item)
                return true
            })
        }
        else
        {
            var item: Serialization.Read.Json
            try item.startRead(source)
            try appendJsonValue(result, name, ref item)
        }
    }
}

// Reads one text, number, boolean or null from `reader`.
private func appendJsonValue(result: *Array!{String}, name: string, reader: *Serialization.Read.Json) fail
{
    var value: String
    let first = reader.peekByte()
    if first == '"'
    {
        try reader.readString(ref value)
    }
    else if first == '{' or first == '['
    {
        fail argumentError("a list takes texts, numbers or booleans for argument", name)
    }
    else
    {
        let rest  = reader.remainingBytes()
        let start = reader.stream.position()
        try reader.skipValue(1)
        value.append(cast(string, rest[until reader.stream.position() - start]))
        if value == "null"
        {
            return
        }
    }

    result.add(Format.toString("%: %", name, value))
}
