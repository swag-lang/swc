#global public
#global namespace Commands

using Core.Errors

// Describes one argument of a command, for a presenter or an MCP client.
struct ArgumentInfo
{
    public
    {
        name:   String             // Name the value is given to, with a '.' at each nested struct.
        type:   String             // JSON type of the value: `string`, `integer`, `number` or `boolean`.
        list:   bool               // Whether the argument takes several values.
        values: Array!{String}     // The only values accepted, when the argument is a choice.
        help:   String             // What the argument takes and does, or empty.
    }
}

// Lists the arguments that `type`, the [[Core.Commands.Spec.argumentType]] of a command, declares,
// in declaration order, the fields of a nested struct in the place of that struct.
func describeArguments(type: maybe typeinfo)->Array!{ArgumentInfo}
{
    var result: #returntype
    if not type
    {
        return result
    }

    for option in CommandLine.options(type)
    {
        let element = Reflection.dynamicArrayElementType(option.type)
        let value   = element orelse option.type
        var info: ArgumentInfo
        info.name = option.name
        info.help = option.help
        info.list = element != null
        info.type = Reflection.isBool(value) ? "boolean" : (Reflection.isInteger(value) ? "integer" : (Reflection.isFloat(value) ? "number" : "string"))
        if Reflection.isEnum(value)
        {
            info.type = "string"
            for choice in Tokenize.split(CommandLine.valueHelp(value).toString(), '|'_u8)
            {
                info.values.add(String.from(choice))
            }
        }

        result.add(#move info)
    }

    return result
}

// Writes one line per argument that `type` declares: `name:` followed by what it takes.
func argumentHelp(type: typeinfo)->String
{
    var result: #returntype
    for option, index in CommandLine.options(type)
    {
        if index
        {
            result.append('\n'_u8)
        }

        result.append(option.name)
        result.append(": ")
        result.append(CommandLine.valueHelp(option.type))
    }

    return result
}

// Returns the length of the name that opens `token` before its first ':', or zero when the token
// does not start like `name:`.
//
// A name starts with a letter and holds letters, digits, '.', '_' and '-'. A drive letter, as in
// `C:\Files`, is no name.
func nameLength(token: string)->u64
{
    if token.count == 0 or not Latin1.isLetter(token[0])
    {
        return 0
    }

    var end = 1_u64
    while end < token.count and
          (Latin1.isLetterOrDigit(token[end]) or
           token[end] == '.' or
           token[end] == '_' or
           token[end] == '-')
    {
        end += 1
    }

    if end == token.count or token[end] != ':'
    {
        return 0
    }

    let isDrive = end == 1 and token.count > 2 and (token[2] == '\\' or token[2] == '/')
    return isDrive ? 0 : end
}

// Returns whether `token` gives a value to an argument that `type` declares, as in `track: 3`.
//
// A command that also takes a bare value, such as a path, tells one from the other this way: any
// text that does not start with the name of one of its arguments is a value. Without a type, the
// token needs only the form of a named argument, `name: value` or `name:`.
func isNamed(type: maybe typeinfo, token: string)->bool
{
    let length = nameLength(token)
    if length == 0
    {
        return false
    }

    if not Reflection.isStruct(type)
    {
        return length + 1 == token.count or token[length + 1] == ' '
    }

    return CommandLine.getField(assume cast(*const Swag.TypeInfoStruct, type), token[until length]).field != null
}

// Returns what `token` holds after the name of `length` bytes and its ':', without the space that
// separates them.
private func attachedValue(token: string, length: u64)->string
{
    let value = token[length + 1 to]
    return value.count and value[0] == ' ' ? value[1 to] : value
}

private func argumentError(message, name: string)->SyntaxError
{
    return {Errors.mkString(Format.toString("% [[%]]", message, name))}
}

// Stores the texts of a list argument in the array `destination` of type `type`.
private func storeList(destination: *void, type: typeinfo, values: [..] const string)->bool
{
    let isText = Reflection.dynamicArrayElementType(type) == #typeof(Core.String)
    var text: String
    for value in values
    {
        // Quote and escape text elements so spaces and path separators remain literal.
        if isText
        {
            var escaped = String.from(value)
            escaped.replace('\\'_rune, "\\\\")
            escaped.replace('"'_rune, "\\\"")
            text.appendFormat("\"%\" ", escaped)
        }
        else
        {
            text.append(value)
            text.append(' '_u8)
        }
    }

    discard catch StrConv.parseValue(destination, type, text.toString()) { return false }
    return true
}

// Parses the arguments of a command into the fields of `st` and returns which fields were set.
//
// An argument is written `name: value`, in one token as a program builds it, or in two as a typed
// line splits them: `name:` then its value, whatever that value is. It designates the field of `T`
// it names as [[Core.CommandLine.getField]] does, ignoring case and reaching a nested struct at
// each '.'. A text is stored as it is given. A list takes every token up to the next name, or the
// same name again for each value.
//
// Fails, with fields possibly already set, for a token that names no field, a missing value, or a
// value its field cannot hold.
func parse!{T}(st: *T, arguments: [..] const string)->CommandLine.Result!{T} fail
    where ends st
{
    var result: #returntype
    result.destination = st

    let type  = assume cast(*const Swag.TypeInfoStruct, #typeof(T))
    var index = 0_u64
    while index < arguments.count
    {
        let token  = arguments[index]
        let length = nameLength(token)
        if length == 0
        {
            fail argumentError("expected an argument written 'name: value', found", token)
        }

        let name  = token[until length]
        let found = CommandLine.getField(type, name)
        let field = found.field
        if not field
        {
            fail argumentError("unknown argument", name)
        }

        // The value is in the token, or is the next one.
        var value = attachedValue(token, length)
        index += 1
        if length + 1 == token.count
        {
            if index == arguments.count
            {
                fail argumentError("missing value for argument", name)
            }

            value = arguments[index]
            index += 1
        }

        let valueType   = field.pointedType() orelse #typeof(u8)
        let destination = cast([*] u8, st) + found.offset
        var stored      = true
        if valueType == #typeof(Core.String)
        {
            deref cast(*String, destination) = String.from(value)
        }
        else if Reflection.isDynamicArray(valueType)
        {
            var values: Array!{string}
            values.add(value)
            while index < arguments.count
            {
                let next = arguments[index]
                if not isNamed(type, next)
                {
                    values.add(next)
                    index += 1
                    continue
                }

                // The same name again adds to the list; another one ends it.
                let nextLength = nameLength(next)
                if CommandLine.getField(type, next[until nextLength]).offset != found.offset or nextLength + 1 == next.count
                {
                    break
                }

                values.add(attachedValue(next, nextLength))
                index += 1
            }

            stored = storeList(destination, valueType, values.toSlice())
        }
        else if CommandLine.isOptionType(valueType)
        {
            let remaining = catch StrConv.parseValue(destination, valueType, value) orelse "?"
            stored = remaining.count == 0
        }
        else
        {
            let message = Format.toString("unsupported type [[%]] for argument [[%]]", valueType.name, name)
            fail UnsupportedFormatError{Errors.mkString(message)}
        }

        if not stored
        {
            fail argumentError("invalid value for argument", name)
        }

        result.assigned[found.index] = true
    }

    return result
}

// Returns whether every field of the struct `values` has the name of a field of `type`.
#[Swag.ConstExpr]
private func declaresAll(type, values: typeinfo)->bool
{
    let given = assume cast(*const Swag.TypeInfoStruct, values)
    for ref field in given.fields
    {
        if not Reflection.findField(type, field.name())
        {
            return false
        }
    }

    return true
}

// Writes the number `value` with the fewest digits that read back as the same value, in the plain
// spelling [[Core.Commands.parse]] reads whatever the culture. `single` compares them as f32.
private func shortNumber(value: f64, single: bool)->String
{
    for precision in 6 to 9 where single
    {
        var short: ConcatBuffer
        StrConv.Dtoa.appendInvariant(ref short, value, 'g', precision, false)
        let text = short.moveToString()
        var read: f32
        let rest = catch StrConv.parseValue(ref read, #typeof(f32), text) orelse "?"
        if rest.count == 0 and read == cast(f32, value)
        {
            return text
        }
    }

    var exact: ConcatBuffer
    StrConv.Dtoa.appendInvariant(ref exact, value, 'g', -1, false)
    return exact.moveToString()
}

// Adds the argument `name` with the value of type `type` at `address` to `result`.
private func appendArgument(result: *Array!{String}, name: string, type: typeinfo, address: *const void)
{
    var text: String
    if Reflection.isEnum(type)
    {
        text = Reflection.enumName(type, address, fullyQualified: false)
    }
    else if type == #typeof(f32)
    {
        text = shortNumber(deref cast(*const f32, address), single: true)
    }
    else if type == #typeof(f64)
    {
        text = shortNumber(deref cast(*const f64, address), single: false)
    }
    else
    {
        text = Format.toString("%", Swag.makeAny(address, type))
    }

    result.add(Format.toString("%: %", name, text))
}

// Writes `values` as the argument tokens of a command whose arguments are the fields of `T`.
//
// Pass a struct literal that names the arguments to give, and only them: an argument left out stays
// unset for the command. A name `T` does not declare fails to compile.
//
// ```swag
// let arguments = Commands.arguments!{SelectOptions}({track: 3, reveal: true})
// view.sendCommandEvent(Select, arguments.toSlice())
// ```
func arguments!{T, V}(values: V)->Array!{String}
{
    #assert(declaresAll(#typeof(T), #typeof(V)))
    var result: #returntype
    let base = cast([*] const u8, ref values)
    for ref field in #typeof(V).fields
    {
        appendArgument(ref result, field.name() orelse "", unwrap field.pointedType(), base + field.offset)
    }

    return result
}

// Writes argument tokens as one line that [[Core.CommandLine.tokenize]] splits back into the same
// arguments, as in `path: "C:\My Files" track: 3`. Only a value is quoted, never its name.
func join(tokens: [..] const string)->String
{
    var result: #returntype
    for token, index in tokens
    {
        if index
        {
            result.append(' '_u8)
        }

        let length = nameLength(token)
        if length == 0 or (length + 1 < token.count and token[length + 1] != ' ')
        {
            result.append(CommandLine.join([token]))
            continue
        }

        result.append(token[until length + 1])
        if length + 1 < token.count
        {
            result.append(' '_u8)
            result.append(CommandLine.join([attachedValue(token, length)]))
        }
    }

    return result
}

// Returns the value `token` holds after its name, or null when it is no `name: value`. The value of
// a `name:` alone is in the next token.
func valueOf(token: string)->maybe string
{
    let length = nameLength(token)
    return length == 0 or length + 1 == token.count ? null : attachedValue(token, length)
}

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

// Writes argument tokens as the JSON object [[Core.Commands.argumentsFromJson]] reads. A number or a
// boolean that `type` declares is written bare, and every other value as a text. Returns an empty
// text when a token gives no name to its value, or for a name given twice, which an object cannot
// hold.
func argumentsToJson(tokens: [..] const string, type: maybe typeinfo = null)->String
{
    let options = type ? CommandLine.options(type) : Array!{CommandLine.Option}{}
    var result  = String.from("{")
    var index   = 0_u64
    while index < tokens.count
    {
        let length = nameLength(tokens[index])
        if length == 0
        {
            return {}
        }

        let name = tokens[index][until length]
        for earlier in tokens[until index] where CommandLine.isSameName(earlier[until nameLength(earlier)], name)
        {
            return {}
        }

        var value = valueOf(tokens[index])
        if not value and index + 1 < tokens.count
        {
            index += 1
            value = tokens[index]
        }

        result.append(result.count > 1 ? ",\"" : "\"")
        result.append(name)
        result.append("\":")
        var isBare = false
        for option in options where CommandLine.isSameName(name, option.name)
        {
            isBare = isBareJson(option.type, value orelse "")
        }

        if isBare
        {
            result.append(value orelse "")
        }
        else
        {
            result.append(jsonText(value orelse ""))
        }

        index += 1
    }

    result.append('}'_u8)
    return result
}

// Whether `value`, given to an argument of `type`, is a JSON number or boolean as it is spelled.
private func isBareJson(type: typeinfo, value: string)->bool
{
    if Reflection.isBool(type)
    {
        return value == "true" or value == "false"
    }

    if (not Reflection.isInteger(type) and not Reflection.isFloat(type)) or Reflection.isEnum(type)
    {
        return false
    }

    // JSON spells no sign but '-', no leading zero and no digit separator.
    let digits = Utf8.startsWith(value, "-") ? value[1 to] : value
    if digits.count == 0 or (digits.count > 1 and digits[0] == '0' and digits[1] != '.')
    {
        return false
    }

    var points = 0
    for c, at in digits
    {
        if c == '.' and at and at + 1 < digits.count
        {
            points += 1
        }
        else if not Latin1.isDigit(c)
        {
            return false
        }
    }

    return points < 2
}

// Writes `value` as a JSON text.
private func jsonText(value: string)->String
{
    var result = String.from("\"")
    for c in value
    {
        switch c
        {
        case '"':  result.append("\\\"")
        case '\\': result.append("\\\\")
        case '\n': result.append("\\n")
        case '\r': result.append("\\r")
        case '\t': result.append("\\t")
        default:   result.append(c)
        }
    }

    result.append('"'_u8)
    return result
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
