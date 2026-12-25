#global export
#global namespace CommandLine

using Core.Errors

// Overrides the command-line name of a reflected field, hides the field, or explains it.
//
// `help` says in one short sentence what the option takes and what it does. A presenter shows it
// next to the option, and an application may translate it as it does any text of an attribute.
// A hidden field is out of reach of the command line: no option designates it and
// [[Core.CommandLine.options]] does not list it.
attr ArgParams(nameAlias: maybe string = null, hidden: bool = false, help: string = "")

// Selects how [[Core.CommandLine.parse]] treats the tokens that designate no field.
struct ParseOptions
{
    public
    {
        capturePositionals: bool     // Collect the leading non-option tokens instead of failing on them.
        captureUnknown:     bool     // Collect the tokens that name no field, verbatim, instead of failing on them.
    }
}

// Describes what [[Core.CommandLine.parse]] found besides the values it stored.
struct Result!{T}
{
    public
    {
        positionals: Array!{String}     // The leading non-option tokens, in order, when 'capturePositionals' is set.
        unknown:     Array!{String}     // The tokens that named no field, verbatim and in order, when 'captureUnknown' is set.
    }

    destination: maybe *const T     // The parsed value, used only to locate a queried field.
    assigned:    [#typeof(T).fields.count] bool     // One flag per field of `T`, in field order.
}

impl Result
{
    // Returns whether the command line assigned the field of the parsed value that `field` points to.
    //
    // Pass the address of a field of the value given to [[Core.CommandLine.parse]], as in
    // `result.isSet(ref options.count)`. The field is checked by the compiler, so a misspelled
    // name fails to compile. An address inside a nested struct field reports that outer field,
    // which is set when any option reaching through it is assigned.
    mtd const isSet(field: *const void)->bool
    {
        let base   = cast([*] const u8, unwrap .destination)
        let offset = cast(u64, cast([*] const u8, field) - base)
        Swag.assert(offset < #sizeof(T), "field does not belong to the parsed value")

        // Fields are laid out in declaration order, so the owner is the last one starting at or before 'offset'.
        let fields = #typeof(T).fields
        var owner  = 0_u64
        for index in fields.count
        {
            if fields[index].offset > offset
            {
                break
            }

            owner = index
        }

        return .assigned[owner]
    }
}

// Returns argument tokens borrowing the strings in `arguments`.
//
// Keep the owned strings alive and unchanged while passing these tokens to [[Core.CommandLine.parse]].
func argumentViews(arguments: [..] const String)->Array!{string}
{
    var result: #returntype
    result.reserve(arguments.count)
    for argument in arguments
    {
        result.add(argument.toString())
    }

    return result
}

// Returns whether `oneArg` is an option, that is, whether it starts with '-'.
func isOption(oneArg: string, _: ParseOptions)->bool => oneArg.count != 0 and oneArg[0] == '-'

// Returns whether `oneArg` can be the value of a field of type `typeField` rather than an option.
//
// A token that is not an option is always a value. A token starting with '-' is a value only
// for a numeric field, when it spells a negative number.
func isValue(oneArg: string, typeField: typeinfo, options: ParseOptions)->bool
{
    if not isOption(oneArg, options)
    {
        return true
    }

    let concreteType = Reflection.resolveAliases(typeField)

    if Reflection.isInteger(concreteType)
    {
        return oneArg.count > 1 and Latin1.isDigit(oneArg[1])
    }

    if Reflection.isFloat(concreteType)
    {
        let digit = oneArg.count > 2 and oneArg[1] == '.' ? 2_u64 : 1
        return oneArg.count > digit and Latin1.isDigit(oneArg[digit])
    }

    return false
}

private struct SplitArgument
{
    value:         string
    raw:           string     // The token as given, before name/value splitting, so it can be reported or forwarded verbatim.
    attachedValue: bool
}

private func splitArgumentsEx(args: [..] const string, options: ParseOptions)->Array!{SplitArgument}
{
    var result: #returntype

    for rawArgument in args
    {
        let argument = Latin1.trim(rawArgument)
        if not argument.count
        {
            continue
        }

        if not isOption(argument, options)
        {
            result.add(SplitArgument{value: argument, raw: rawArgument})
            continue
        }

        let split = Tokenize.splitAny(argument, [':'_rune, '='_rune], 1, false)
        if split.count == 2
        {
            let name = Latin1.trim(split[0])
            result.add(SplitArgument{value: name, raw: rawArgument})
            let value = Latin1.trim(split[1])
            result.add(SplitArgument{value: value, raw: "", attachedValue: true})
        }
        else
        {
            result.add(SplitArgument{value: argument, raw: rawArgument})
        }
    }

    return result
}

// Returns `args` trimmed, without empty tokens, and with every `-option:value` or `-option=value` token split in two.
//
// The returned strings borrow from `args`.
func splitArguments(args: [..] const string, options: ParseOptions)->Array!{string}
{
    var result: #returntype
    for it in splitArgumentsEx(args, options)
    {
        if it.value.count
        {
            result.add(it.value)
        }
    }

    return result
}

// Splits a typed command line into its argument tokens.
//
// Spaces and tabs separate the tokens. A double quote opens a quoted run that ends at the next
// unescaped double quote, and a token can mix quoted and unquoted runs, as in `--path="My Files"`.
// Inside a quoted run, `\"` stands for a double quote and `\\` for one backslash; any other
// backslash is kept as written, so an unquoted or quoted Windows path needs no escaping. `""`
// gives an empty token. [[Core.CommandLine.join]] writes tokens back into a line this function
// splits into the same tokens.
//
// Fails with [[Core.Errors.SyntaxError]], positioned at the quote, when a quoted run is not closed.
//
// ```swag
// let tokens = assume CommandLine.tokenize(#raw """scope.open --path "C:\My Files\a.txt" """)
// Swag.assert(tokens.count == 3 and tokens[2] == #raw """C:\My Files\a.txt""")
// ```
func tokenize(line: string)->Array!{String} fail
{
    var result: #returntype
    var token:  String
    var inToken = false
    var quoted  = false
    var opening = 0_u64
    for var i = 0_u64; i < line.count; i += 1
    {
        let c = line[i]
        if quoted
        {
            if c == '"'
            {
                quoted = false
            }
            else if c == '\\' and i + 1 < line.count and (line[i + 1] == '"' or line[i + 1] == '\\')
            {
                i += 1
                token.append(line[i])
            }
            else
            {
                token.append(c)
            }

            continue
        }

        switch c
        {
        case ' ', '\t':
            if inToken
            {
                result.add(#move token)
                inToken = false
            }

        case '"':
            inToken = true
            quoted  = true
            opening = i

        default:
            inToken = true
            token.append(c)
        }
    }

    if quoted
    {
        fail SyntaxError{Errors.mkString("missing closing quote"), line: 1, col: opening + 1, seek: opening}
    }

    if inToken
    {
        result.add(#move token)
    }

    return result
}

// Writes `tokens` as one command line that [[Core.CommandLine.tokenize]] splits into the same tokens.
//
// Tokens are separated by one space. A token that is empty or holds a space, a tab or a double
// quote is quoted; every other token is written as it is.
func join(tokens: [..] const string)->String
{
    var result: #returntype
    for token, index in tokens
    {
        if index > 0
        {
            result.append(' '_u8)
        }

        var needsQuotes = token.count == 0
        for c in token where c == ' ' or c == '\t' or c == '"'
        {
            needsQuotes = true
            break
        }

        if not needsQuotes
        {
            result.append(token)
            continue
        }

        // A backslash that the closing quote, a quote or another backslash follows would be read
        // back as an escape; doubling it keeps it.
        result.append('"'_u8)
        for c, at in token
        {
            let next = at + 1 < token.count ? token[at + 1] : '"'_u8
            if c == '"' or (c == '\\' and (next == '"' or next == '\\'))
            {
                result.append('\\'_u8)
            }

            result.append(c)
        }

        result.append('"'_u8)
    }

    return result
}

// Locates the field of a struct that an option designates.
struct FieldResult
{
    public
    {
        field:  maybe *const Swag.TypeField     // Designated field, or null when the option designates none.
        index:  u64 = Swag.U64.Max     // Index in the outer struct of the field the option reaches through, or [[Swag.U64.Max]] when there is none.
        offset: u64     // Byte offset of the designated value from the start of the outer struct.
    }
}

// An option a struct offers on the command line, found by [[Core.CommandLine.options]].
struct Option
{
    public
    {
        name: String            // Option name without its dashes, with a '.' at each nested struct.
        type: typeinfo = #typeof(bool)     // Type of the value the option sets.
        help: string   = ""     // What the option takes and does, as [[Core.CommandLine.ArgParams]] declares it, or empty.
    }
}

// Returns whether the option name `name` designates the declared name `candidate`.
//
// The comparison ignores case and the '-' and '_' separators, so an option spelled
// 'build-cfg' designates a field declared 'buildCfg'.
func isSameName(candidate: string, name: string)->bool
{
    let countCandidate = candidate.count
    let countName      = name.count

    var atCandidate = 0_u64
    var atName      = 0_u64
    for
    {
        while atCandidate < countCandidate and (candidate[atCandidate] == '-'_u8 or candidate[atCandidate] == '_'_u8)
        {
            atCandidate += 1
        }

        while atName < countName and (name[atName] == '-'_u8 or name[atName] == '_'_u8)
        {
            atName += 1
        }

        if atCandidate == countCandidate or atName == countName
        {
            break
        }

        if Latin1.toLower(candidate[atCandidate]) != Latin1.toLower(name[atName])
        {
            return false
        }

        atCandidate += 1
        atName      += 1
    }

    return atCandidate == countCandidate and atName == countName
}

// Returns the field of `typeStruct` whose name or [[Core.CommandLine.ArgParams]] alias designates the option `name`.
//
// Names are matched like [[Core.CommandLine.isSameName]] does. A name reaches into a nested struct
// at each '.', so `render.fog` designates the field `fog` of the struct field `render`. The result
// has a null `field` when no field matches, or when a field on the way is hidden by
// [[Core.CommandLine.ArgParams]].
func getField(typeStruct: *const Swag.TypeInfoStruct, name: string)->FieldResult
    where result from typeStruct
{
    var result: #returntype
    var current = typeStruct
    var rest    = name
    for
    {
        let dot     = Slice.findLinear(rest, '.'_u8)
        let segment = dot == Swag.U64.Max ? rest : rest[until dot]
        let found   = getOwnField(current, segment)
        if not found.field
        {
            return {}
        }

        if result.index == Swag.U64.Max
        {
            result.index = found.index
        }

        result.offset += found.field.offset
        if dot == Swag.U64.Max
        {
            result.field = found.field
            return result
        }

        // Only a struct holds fields of its own; a string is a value.
        let inner = found.field.pointedType()
        if not Reflection.isStruct(inner) or inner == #typeof(Core.String)
        {
            return {}
        }

        current = assume cast(*const Swag.TypeInfoStruct, inner)
        rest    = rest[dot + 1 to]
    }

    return result
}

// Returns the field of `typeStruct` itself that `name` designates, unless it is hidden.
private func getOwnField(typeStruct: *const Swag.TypeInfoStruct, name: string)->FieldResult
{
    var result: #returntype
    for ref field, index in typeStruct.fields
    {
        let aliasName = Reflection.attributeValue(field, ArgParams, "nameAlias", cast(maybe string, null))
        if not isSameName(field.name() orelse "", name) and (aliasName == null or not isSameName(aliasName orelse "", name))
        {
            continue
        }

        if not Reflection.attributeValue(field, ArgParams, "hidden", false)
        {
            result.field = field
            result.index = index
        }

        return result
    }

    return result
}

// Returns whether [[Core.CommandLine.parse]] can store an option value of type `type`.
func isOptionType(type: maybe typeinfo)->bool
{
    return isScalarType(Reflection.isDynamicArray(type) ? Reflection.dynamicArrayElementType(type) : type)
}

private func isScalarType(type: maybe typeinfo)->bool
{
    return type == #typeof(Core.String) or
           Reflection.isInteger(type) or
           Reflection.isFloat(type) or
           Reflection.isBool(type) or
           Reflection.isRune(type) or
           Reflection.isEnum(type)
}

// Lists the options that `type` offers, in declaration order, the fields of a nested struct in
// the place of that struct.
//
// A field is listed under its name, or its [[Core.CommandLine.ArgParams]] alias, and left out when
// that attribute hides it or when [[Core.CommandLine.parse]] cannot store its type.
func options(type: typeinfo)->Array!{Option}
{
    var result: #returntype
    appendOptions(ref result, type, "")
    return result
}

private func appendOptions(result: *Array!{Option}, type: typeinfo, prefix: string)
{
    if not Reflection.isStruct(type)
    {
        return
    }

    let typeStruct = assume cast(*const Swag.TypeInfoStruct, type)
    for ref field in typeStruct.fields
    {
        if Reflection.attributeValue(field, ArgParams, "hidden", false)
        {
            continue
        }

        let aliasName = Reflection.attributeValue(field, ArgParams, "nameAlias", cast(maybe string, null))
        var name      = String.from(prefix)
        name.append(aliasName orelse field.name() orelse "")
        let valueType = field.pointedType() orelse #typeof(u8)
        if isOptionType(valueType)
        {
            result.add({name: #move name, type: valueType, help: Reflection.attributeValue(field, ArgParams, "help", "")})
        }
        else if Reflection.isStruct(valueType)
        {
            name.append('.'_u8)
            appendOptions(result, valueType, name)
        }
    }
}

// Writes what an option of type `type` takes.
//
// An enum takes its values separated by '|', a bool `true|false`, a text `text`; any other type
// is written by its name.
func valueHelp(type: typeinfo)->String
{
    var result: #returntype
    if Reflection.isBool(type)
    {
        result.append("true|false")
    }
    else if Reflection.isEnum(type)
    {
        let typeEnum = assume cast(*const Swag.TypeInfoEnum, type)
        for ref value, index in typeEnum.values
        {
            if index
            {
                result.append('|'_u8)
            }

            result.append(value.name orelse "")
        }
    }
    else if type == #typeof(Core.String)
    {
        result.append("text")
    }
    else
    {
        result.append(type.name)
    }

    return result
}

// Writes one line per option of `type`: `--name` followed by what it takes.
func optionHelp(type: typeinfo)->String
{
    var result: #returntype
    for option, index in options(type)
    {
        if index
        {
            result.append('\n'_u8)
        }

        result.append("--")
        result.append(option.name)
        result.append(' '_u8)
        result.append(valueHelp(option.type))
    }

    return result
}

private func optionError(message, option: string)->SyntaxError
{
    return {Errors.mkString(Format.toString("% [[%]]", message, option))}
}

// Fails unless `values`, the tokens after `option`, start with a value for a field of type `type`.
private func requireValue(values: [..] const SplitArgument, type: typeinfo, option: string, options: ParseOptions) fail
{
    if not values.count or (not values[0].attachedValue and not isValue(values[0].value, type, options))
    {
        fail optionError("missing value for option", option)
    }
}

// Stores `value` in a field of a scalar type and returns whether the whole text was valid.
private func storeScalar(destination: *void, type: typeinfo, value: string)->bool
{
    if type == #typeof(Core.String) and (not value.count or value[0] != '"')
    {
        deref cast(*String, destination) = String.from(value)
        return true
    }

    let remaining = catch StrConv.parseValue(destination, type, value) { return false }
    return remaining.count == 0
}

// Stores the values at the start of `values` in an array field, and returns how many there were,
// or zero when one of them is invalid.
private func storeArray(destination: *void, type: typeinfo, values: [..] const SplitArgument, options: ParseOptions)->u64
{
    let elementType = Reflection.dynamicArrayElementType(type) orelse #typeof(u8)
    var text:  String
    var count: u64
    for value in values
    {
        if not value.attachedValue and not isValue(value.value, elementType, options)
        {
            break
        }

        // Quote and escape string elements so spaces and path separators remain literal.
        if elementType == #typeof(Core.String)
        {
            var escaped = String.from(Tokenize.eatQuotes(value.value))
            escaped.replace('\\'_rune, "\\\\")
            escaped.replace('"'_rune, "\\\"")
            text.appendFormat("\"%\" ", escaped)
        }
        else
        {
            text.append(value.value)
            text.append(' '_u8)
        }

        count += 1
    }

    discard catch StrConv.parseValue(destination, type, text.toString()) { return 0 }
    return count
}

// Parses `args` into the fields of `st` and returns which fields were set.
//
// An option is written `-name`, `--name`, `-name value`, or `-name:value` (`=` works like
// `:`), and designates the field of `T` whose name or 'ArgParams' alias it matches, ignoring
// case and the '-'/'_' separators. What matches nothing fails the parse, unless the options
// ask for it to be captured: 'capturePositionals' collects the leading non-option tokens, and
// 'captureUnknown' collects every unrecognized token verbatim, which is how a caller forwards
// what it does not understand to another program.
// An explicit empty attached value such as `-name=` stays separate from the next argument.
// String fields receive the empty value; other field types validate it normally.
func parse!{T}(st: *T, args: [..] const string, options = ParseOptions{})->Result fail
    where ends st
{
    var result: #returntype
    result.destination = st

    let tokens = splitArgumentsEx(args, options)

    // Resolve each option before writing its value.
    let typeInfo      = #typeof(T)
    let argumentCount = tokens.count
    var seenOption    = false
    for var argumentIndex = 0_u64; argumentIndex < argumentCount; argumentIndex += 1_u64
    {
        var argument = tokens[argumentIndex].value
        if not isOption(argument, options)
        {
            if options.capturePositionals and not seenOption
            {
                result.positionals.add(String.from(argument))
                continue
            }

            if options.captureUnknown
            {
                result.unknown.add(String.from(tokens[argumentIndex].raw))
                continue
            }

            fail optionError("invalid option", argument)
        }

        seenOption = true

        // One leading dash or two spell the same option, so '--name' and '-name' both reach 'name'.
        argument = Tokenize.eatCount(argument, 1)
        if argument.count and argument[0] == '-'
        {
            argument = Tokenize.eatCount(argument, 1)
        }

        let fieldResult = getField(typeInfo, argument)
        let field       = fieldResult.field
        if not field
        {
            if options.captureUnknown
            {
                // The raw spelling already carries an attached value, so its split half is dropped.
                result.unknown.add(String.from(tokens[argumentIndex].raw))
                if argumentIndex + 1 < argumentCount and tokens[argumentIndex + 1].attachedValue
                {
                    argumentIndex += 1
                }

                continue
            }

            fail optionError("unknown option", argument)
        }

        let typeField   = field.pointedType() orelse #typeof(u8)
        let destination = cast([*] u8, st) + fieldResult.offset
        let values      = tokens.toSlice()[argumentIndex + 1 to]

        // A bool option without a value of its own is true.
        if Reflection.isBool(typeField) and (not values.count or isOption(values[0].value, options))
        {
            deref cast(*bool, destination) = true
        }
        else if isScalarType(typeField)
        {
            try requireValue(values, typeField, argument, options)
            if not storeScalar(destination, typeField, values[0].value)
            {
                fail optionError("invalid value for option", argument)
            }

            argumentIndex += 1
        }
        else if Reflection.isDynamicArray(typeField)
        {
            try requireValue(values, Reflection.dynamicArrayElementType(typeField) orelse #typeof(u8), argument, options)
            let count = storeArray(destination, typeField, values, options)
            if not count
            {
                fail optionError("invalid value for option", argument)
            }

            argumentIndex += count
        }
        else
        {
            let message = Format.toString("unsupported type [[%]] for option [[%]]", typeField.name, argument)
            fail UnsupportedFormatError{Errors.mkString(message)}
        }

        result.assigned[fieldResult.index] = true
    }

    return result
}
