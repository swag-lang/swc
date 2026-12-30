#global export
#global namespace CommandLine

using Core.Errors

// Lists the options of a struct, and writes the values of a command line into its fields, where a type and an offset say.
// The rest of [[Core.CommandLine]] is strict code.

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

    let remaining = catch StrConv.parseValue(destination, type, text.toString()) { return 0 }
    return remaining.count ? 0 : count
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
        if Reflection.isBool(typeField) and
           (not values.count or (not values[0].attachedValue and isOption(values[0].value, options)))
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
