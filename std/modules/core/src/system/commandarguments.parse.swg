#global public
#global namespace Commands

using Core.Errors

// Moves the arguments of a command between their texts and the fields of a struct, where a type and an offset say. The rest
// of the arguments is strict code.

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
