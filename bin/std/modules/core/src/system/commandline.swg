#global export
#global namespace CommandLine

using Core.Errors

// Overrides the command-line name of a reflected field, or hides the field.
//
// A hidden field is out of reach of the command line: no option designates it and
// [[Core.CommandLine.options]] does not list it.
attr ArgParams(nameAlias: maybe string = null, hidden: bool = false)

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

    if not Reflection.isInteger(concreteType) and not Reflection.isFloat(concreteType)
    {
        return false
    }

    if oneArg.count < 2
    {
        return false
    }

    if not Latin1.isDigit(oneArg[1])
    {
        if not Reflection.isFloat(concreteType)
        {
            return false
        }

        if oneArg[1] != '.'_u8 or oneArg.count < 3 or not Latin1.isDigit(oneArg[2])
        {
            return false
        }
    }

    return true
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
        name: String     // Option name without its dashes, with a '.' at each nested struct.
        type: typeinfo = #typeof(bool)     // Type of the value the option sets.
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

        if Reflection.attributeValue(field, ArgParams, "hidden", false)
        {
            return result
        }

        result.field = field
        result.index = index
        return result
    }

    return result
}

// Returns whether [[Core.CommandLine.parse]] can store an option value of type `type`.
func isOptionType(type: maybe typeinfo)->bool
{
    let element = Reflection.isDynamicArray(type) ? Reflection.dynamicArrayElementType(type) : type
    return element == #typeof(Core.String) or
           Reflection.isInteger(element) or
           Reflection.isFloat(element) or
           Reflection.isBool(element) or
           Reflection.isRune(element) or
           Reflection.isEnum(element)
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
            result.add({name: #move name, type: valueType})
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
{
    #[Swag.Mixin]
    func requireNextValue(typeField: typeinfo) fail
    {
        if argumentIndex + 1 == argumentCount
        {
            fail SyntaxError{Errors.mkString(Format.toString("missing value for option [[%]]", argument))}
        }

        let nextArg = tokens[argumentIndex + 1]
        if not nextArg.attachedValue and not isValue(nextArg.value, typeField, options)
        {
            fail SyntaxError{Errors.mkString(Format.toString("missing value for option [[%]]", argument))}
        }
    }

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

            fail SyntaxError{Errors.mkString(Format.toString("invalid option [[%]]", argument))}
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

            fail SyntaxError{Errors.mkString(Format.toString("unknown option [[%]]", argument))}
        }

        let typeField   = field.pointedType() orelse #typeof(u8)
        let destination = cast([*] u8, st) + fieldResult.offset

        // Bool: Result is true if the option does not have an associated value
        if Reflection.isBool(typeField) and
           (argumentIndex + 1 == argumentCount or isOption(tokens[argumentIndex + 1].value, options))
        {
            deref cast(*bool, destination) = true
        }
        // Parse scalar values through the same reflected storage contract.
        else if typeField == #typeof(Core.String) or
                Reflection.isInteger(typeField) or
                Reflection.isFloat(typeField) or
                Reflection.isBool(typeField) or
                Reflection.isRune(typeField) or
                Reflection.isEnum(typeField)
        {
            try requireNextValue(typeField)
            var value     = tokens[argumentIndex + 1].value
            var remaining = ""
            var errOutcome: Swag.Error
            if tokens[argumentIndex + 1].attachedValue and
               not value.count and
               typeField == #typeof(Core.String)
            {
                value = "\"\""
            }

            catch {
                if typeField == #typeof(Core.String) and (not value.count or value[0] != '"'_u8)
                {
                    deref cast(*String, destination) = String.from(value)
                }
                else
                {
                    remaining = try StrConv.parseValue(destination, typeField, value)
                }
            } into errOutcome

            let err = errOutcome.value()
            argumentIndex += 1

            if err != null or remaining.count
            {
                fail SyntaxError{Errors.mkString(Format.toString("invalid value for option [[%]]", argument))}
            }
        }
        // Dynamic array of values
        else if Reflection.isDynamicArray(typeField)
        {
            let elementType = Reflection.dynamicArrayElementType(typeField) orelse #typeof(u8)
            try requireNextValue(elementType)

            let isStringElement = elementType == Core.String

            // Quote and escape string elements so spaces and path separators remain literal.
            var collectedValues: String
            while argumentIndex + 1 != argumentCount
            {
                let nextArg = tokens[argumentIndex + 1]
                if not nextArg.attachedValue and not isValue(nextArg.value, elementType, options)
                {
                    break
                }

                let value = nextArg.value
                if isStringElement
                {
                    var escaped = String.from(Tokenize.eatQuotes(value))
                    escaped.replace('\\'_rune, "\\\\")
                    escaped.replace('"'_rune, "\\\"")
                    collectedValues.append("\"")
                    collectedValues.append(escaped.toString())
                }
                else
                {
                    collectedValues.append(value)
                }

                if isStringElement
                {
                    collectedValues.append("\"")
                }

                collectedValues.append(" ")
                argumentIndex += 1
            }

            if not collectedValues.isEmpty()
            {
                catch
                {
                    discard try StrConv.parseValue(destination, typeField, collectedValues.toString())
                }
                {
                    fail SyntaxError{Errors.mkString(Format.toString("invalid value for option [[%]]", argument))}
                }
            }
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
