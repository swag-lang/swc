#global export
#global namespace CommandLine

using Core.Errors

// Overrides the command-line name associated with a reflected field.
attr ArgParams(nameAlias: maybe string = null)

// Selects how [[Core.CommandLine.parse]] treats the tokens that designate no field.
struct ParseOptions
{
    public
    {
        capturePositionals: bool     // Collect the leading non-option tokens instead of failing on them.
        captureUnknown:     bool     // Collect the tokens that name no field, verbatim, instead of failing on them.
    }
}

// Mirrors the fields of `T` as `bool` values that record which options a parse set.
//
// Each field has the name of the corresponding field of `T`. After
// [[Core.CommandLine.parse]], a field is true when the command line assigned the matching
// option.
struct IsSet!{T}
{
    public
    {
        #ast
        {
            var builder: StrConv.StringBuilder
            let typeInfo = #typeof(T)
            for field in typeInfo.fields
            {
                builder.appendFormat("%: bool\n", field.name())
            }

            let generated = builder.moveToString()
            return generated.toString()
        }
    }
}

// Describes what [[Core.CommandLine.parse]] found besides the values it stored.
struct Result!{T}
{
    public
    {
        isSet:       IsSet!{T}          // Which fields of `T` the command line assigned.
        positionals: Array!{String}     // The leading non-option tokens, in order, when 'capturePositionals' is set.
        unknown:     Array!{String}     // The tokens that named no field, verbatim and in order, when 'captureUnknown' is set.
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
        field: maybe *const Swag.TypeField     // Designated field, or null when the option designates none.
        index: u64 = Swag.U64.Max     // Index of the field in its struct, or [[Swag.U64.Max]] when there is none.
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
// Names are matched like [[Core.CommandLine.isSameName]] does. The result has a null `field`
// when no field matches.
func getField(typeStruct: *const Swag.TypeInfoStruct, name: string)->FieldResult
{
    var result: #returntype

    for ref field, index in typeStruct.fields
    {
        if isSameName(field.name() orelse "", name)
        {
            result.field = field
            result.index = index
            return result
        }

        let aliasName = Reflection.attributeValue(field, ArgParams, "nameAlias", cast(maybe string, null))
        if aliasName != null and isSameName(aliasName orelse "", name)
        {
            result.field = field
            result.index = index
            return result
        }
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
        let destination = cast([*] u8, st) + field.offset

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

        // 'IsSet' holds one 'bool' per field of 'T', in field order.
        cast([*] bool, ref result.isSet)[fieldResult.index] = true
    }

    return result
}
