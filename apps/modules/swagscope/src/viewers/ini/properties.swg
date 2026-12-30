#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.IniTree

using Core

private func propertySpace(byte: u8)->bool => byte == ' ' or byte == '\t' or byte == 0x0C

// java.util.Properties accepts an equals sign, a colon, or the first unescaped space.
private func propertySeparator(byte: u8)->bool => byte == '=' or byte == ':' or propertySpace(byte)

private func propertyCodeUnit(source: string, start: u64)->u32 fail
{
    if source.count - start < 4
    {
        fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
    }

    let hex = catch StrConv.parseX64(source[start until start + 4])
    {
        fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
    }

    if hex.eat != 4
    {
        fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
    }

    return cast(u32, hex.value)
}

// Applies the Java Properties escape rules to one key or value. An unpaired
// UTF-16 surrogate cannot be represented in the UTF-8 outline.
private func decodeProperty(source: string)->String fail
{
    var result: #returntype
    var at = 0_u64
    while at < source.count
    {
        let start = at
        while at < source.count and source[at] != '\\'
        {
            at += 1
        }

        result.append(source[start until at])
        if at == source.count
        {
            break
        }

        at += 1
        if at == source.count
        {
            // A continuation has no complete value on this physical line.
            fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
        }

        let escaped = source[at]
        at += 1
        switch escaped
        {
        case 't':
            result.append('\t'_u8)

        case 'n':
            result.append('\n'_u8)

        case 'r':
            result.append('\r'_u8)

        case 'f':
            result.append(0x0C_u8)

        case 'u':
            var unit = try propertyCodeUnit(source, at)
            at += 4
            if unit >= 0xD800 and unit <= 0xDBFF
            {
                if source.count - at < 6 or source[at] != '\\' or source[at + 1] != 'u'
                {
                    fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
                }

                let low = try propertyCodeUnit(source, at + 2)
                if low < 0xDC00 or low > 0xDFFF
                {
                    fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
                }

                at   += 6
                unit = 0x10000 + (unit - 0xD800) * 0x400 + low - 0xDC00
            }
            else if unit >= 0xDC00 and unit <= 0xDFFF
            {
                fail Errors.InvalidFormatError{texts().ui_PropUnsupported}
            }

            result.append(cast(rune, unit))

        default:

            // Java discards the backslash before every other character.
            result.append(escaped)
        }
    }

    return result
}

impl Document
{
    // The outline accepts a single physical UTF-8 line per record and unique
    // decoded keys. Offsets always keep the author's escaped spelling.
    mtd readProperties() fail
        where ends .entries
        where ends .properties
    {
        if Utf8.startsWith(.bytes.toSlice(), "\uFEFF")
        {
            fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
        }

        var keys: HashSet!{String}
        var from = 0_u64
        while from < .bytes.count
        {
            var at  = from
            var end = from
            while end < .bytes.count and .bytes[end] != '\n' and .bytes[end] != '\r'
            {
                end += 1
            }

            from = end
            if from < .bytes.count
            {
                from += .bytes[from] == '\r' and from + 1 < .bytes.count and .bytes[from + 1] == '\n' ? 2 : 1
            }

            while at < end and propertySpace(.bytes[at])
            {
                at += 1
            }

            if at == end or .bytes[at] == '#' or .bytes[at] == '!'
            {
                continue
            }

            if .entries.count == RowLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropRowLimit}
            }

            for byte in .bytes[at until end] where (byte < ' ' and not propertySpace(byte)) or byte == 0x7F
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
            }

            let nameStart = at
            while at < end and not propertySeparator(.bytes[at])
            {
                if .bytes[at] == '\\'
                {
                    if at + 1 == end
                    {
                        fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
                    }

                    at += 1
                }

                at += 1
            }

            let nameEnd = at
            while at < end and propertySpace(.bytes[at])
            {
                at += 1
            }

            if at < end and (.bytes[at] == '=' or .bytes[at] == ':')
            {
                at += 1
            }

            while at < end and propertySpace(.bytes[at])
            {
                at += 1
            }

            let name = try decodeProperty(.spelling(nameStart, nameEnd))
            if name.isEmpty() or keys.contains(name)
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
            }

            let value = try decodeProperty(.spelling(at, end))
            keys.add(name)
            .entries.add({nameStart: nameStart, nameEnd: nameEnd, valueStart: at, valueEnd: end})
            .properties.add({name, value})
        }
    }
}
