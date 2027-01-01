#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Reads the value of `--tag`, and returns why it is wrong, or nothing.
//
// It is `Name`, `Name = value` or `Name: type = value`.
func readTag(source: string, tag: *CompilerTag, id: *string)->String
    where ends tag
{
    let text   = Latin1.trim(source)
    let equal  = Utf8.indexOf(cast([..] const u8, text), '=')
    let left   = equal == Swag.U64.Max ? text : Latin1.trim(text[until equal])
    let value  = equal == Swag.U64.Max ? "true" : Latin1.trim(text[equal + 1 until text.count])
    let colon  = Utf8.indexOf(cast([..] const u8, left), ':')
    let name   = colon == Swag.U64.Max or equal == Swag.U64.Max ? left : Latin1.trim(left[until colon])
    let type   = colon == Swag.U64.Max or equal == Swag.U64.Max ? "" : Latin1.trim(left[colon + 1 until left.count])
    var reader = TagReader{text, name, type, deref tag, id}
    if not name.count
    {
        reader.refuse("cmd_err_tag_missing_name", "compiler tag '%' has no name")
    }
    else if not value.count
    {
        reader.refuse("cmd_err_tag_missing_value", "compiler tag '%' has no value")
    }
    else
    {
        reader.tag.name = String.from(name)
        let ownedValue = String.from(value)
        reader.read(ownedValue.toString())
    }

    let message = #move reader.message
    deref tag = reader.tag
    return message
}

private struct TagReader
{
    source:  string     // The whole tag
    name:    string
    type:    string     // Its type, or nothing
    tag:     CompilerTag
    #[Swag.View]
    id:      *string     // Receives the identifier of an error
    message: String
}

private impl TagReader
{
    mtd refuse(id, message: string)
    {
        deref .id = id
        .message = Format.toString(message, .source)
    }

    mtd refuseType(id, message: string)
    {
        deref .id = id
        .message = Format.toString(message, .source, .type.count ? .type : "s32")
    }

    mtd read(value: string)
    {
        let isFlag = value == "true" or value == "false"
        if .type == "bool" or not .type.count and isFlag
        {
            if not isFlag
            {
                .refuse("cmd_err_tag_bool_invalid", "boolean compiler tag '%' accepts only 'true' or 'false'")
                return
            }

            .tag.kind = .Bool
            .tag.bits = value == "true" ? 1 : 0
            return
        }

        if .name == "Swag.AllocatorSafety" or .name == "Swag.AllocatorDiagnostics"
        {
            .refuse("cmd_err_tag_capability_value", "allocator capability tag '%' needs a boolean value; use 'true' to add the tag or 'false' to remove it")
            return
        }

        switch .type
        {
        case "string":
            .tag.kind = .Text
            .tag.text = String.from(value)

        case "f32", "f64":
            .readFloat(value)

        case "":
            .readInteger(value, 32, true)

        case "int":
            .readInteger(value, 64, true)

        case "uint":
            .readInteger(value, 64, false)

        case "s8":
            .readInteger(value, 8, true)

        case "s16":
            .readInteger(value, 16, true)

        case "s32":
            .readInteger(value, 32, true)

        case "s64":
            .readInteger(value, 64, true)

        case "u8":
            .readInteger(value, 8, false)

        case "u16":
            .readInteger(value, 16, false)

        case "u32":
            .readInteger(value, 32, false)

        case "u64":
            .readInteger(value, 64, false)

        default:
            .refuseType("cmd_err_tag_type_unsupported", "compiler tag '%' uses unsupported type '%'")
        }
    }

    mtd readFloat(value: string)
    {
        let bytes = cast([..] const u8, value)
        var digits: String
        for c, i in bytes
        {
            // As in a source, a separator stands between two digits.
            if c == '_' and
               i != 0 and
               i + 1 < bytes.count and
               Latin1.isDigit(bytes[i - 1]) and
               Latin1.isDigit(bytes[i + 1])
            {
                continue
            }

            digits.append(c)
        }

        const Id      = "cmd_err_tag_float_invalid_literal"
        const Message = "compiler tag '%' contains a malformed floating-point literal"
        let parsed = catch StrConv.parseF64Invariant(digits)
        {
            .refuse(Id, Message)
            return
        }

        if parsed.eat != digits.length or parsed.ovf
        {
            .refuse(Id, Message)
            return
        }

        .tag.kind = .Float
        .tag.bits = cast #bit(u64, parsed.value)
    }

    mtd readInteger(value: string, bits: u32, isSigned: bool)
    {
        let isNegative = value[0] == '-'
        var digits     = isNegative or value[0] == '+' ? value[1 until value.count] : value
        var base       = 10_u64
        if digits.count > 2 and digits[0] == '0'
        {
            let mark = digits[1] | 0x20
            base   = mark == 'x' ? 16 : mark == 'b' ? 2 : 10
            digits = base == 10 ? digits : digits[2 until digits.count]
        }

        var number:   u64
        var hasDigit: bool
        for c, i in cast([..] const u8, digits)
        {
            // As in a source, a separator comes before a digit, and does not start a number in base ten.
            if c == '_' and i + 1 < digits.count and digits[i + 1] != '_' and (hasDigit or base != 10)
            {
                continue
            }

            let letter = c | 0x20
            let digit  = c >= '0' and c <= '9'
                         ? cast(u64, c - '0')
                         : letter >= 'a' and letter <= 'f' ? cast(u64, letter - 'a') + 10 : 16_u64
            if digit >= base
            {
                if not .type.count
                {
                    .refuseUntyped()
                }
                else if digit == 16
                {
                    .refuse("cmd_err_tag_int_invalid_literal", "compiler tag '%' contains a malformed integer literal")
                }
                else
                {
                    .refuse("cmd_err_tag_int_invalid_digit_base", "integer compiler tag '%' contains a digit outside its literal base")
                }

                return
            }

            if number > (Swag.U64.Max - digit) / base
            {
                .refuse("cmd_err_tag_int_too_large", "integer literal in compiler tag '%' is too large")
                return
            }

            number   = number * base + digit
            hasDigit = true
        }

        if not hasDigit
        {
            if .type.count
            {
                .refuse("cmd_err_tag_int_missing_digits", "integer compiler tag '%' has no digits")
            }
            else
            {
                .refuseUntyped()
            }

            return
        }

        if isNegative and not isSigned
        {
            .refuseType("cmd_err_tag_int_negative_unsigned", "unsigned compiler tag '%' of type '%' cannot hold a negative value")
            return
        }

        let highest = Swag.U64.Max >> (64 - bits + (isSigned ? 1 : 0))
        if number > highest + (isNegative ? 1 : 0)
        {
            .refuseType("cmd_err_tag_int_out_of_range", "integer compiler tag '%' does not fit type '%'")
            return
        }

        .tag.kind = isSigned ? .Integer : .Unsigned
        .tag.bits = isNegative ? ~number + #wrap 1 : number
    }

    mtd refuseUntyped()
    {
        .refuse("cmd_err_tag_untyped_value_invalid", "compiler tag '%' has no explicit type; its value needs to be 'true', 'false', or an s32 integer")
    }
}
