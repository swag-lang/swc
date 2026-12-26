#global public
#global namespace Commands
#global #[Swag.StrictSafety]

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
            let help = CommandLine.valueHelp(value)
            info.values = choicesOf(help)
        }

        result.add(#move info)
    }

    return result
}

// Returns the texts that `help` separates by '|'.
private func choicesOf(help: string)->Array!{String}
{
    var result: #returntype
    for choice in Tokenize.split(help, '|'_u8)
    {
        result.add(String.from(choice))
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
internal func attachedValue(token: string, length: u64)->string
{
    let value = token[length + 1 to]
    return value.count and value[0] == ' ' ? value[1 to] : value
}

internal func argumentError(message, name: string)->SyntaxError
    where result from nothing
{
    return {Errors.mkString(Format.toString("% [[%]]", message, name))}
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
