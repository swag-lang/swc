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
            // An escape with nothing after it.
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

// The end of the natural line that starts at `from`, before its line terminator.
private func lineEnd(bytes: [..] const u8, from: u64)->u64
{
    var end = from
    while end < bytes.count and bytes[end] != '\n' and bytes[end] != '\r'
    {
        end += 1
    }

    return end
}

private func nextLine(bytes: [..] const u8, end: u64)->u64
{
    if end == bytes.count
    {
        return end
    }

    return end + (bytes[end] == '\r' and end + 1 < bytes.count and bytes[end + 1] == '\n' ? 2 : 1)
}

// A line continues onto the next one when it ends with an odd number of backslashes.
private func continues(bytes: [..] const u8, start, end: u64)->bool
{
    var at = end
    while at > start and bytes[at - 1] == '\\'
    {
        at -= 1
    }

    return (end - at) % 2 == 1
}

impl Document
{
    // The outline accepts UTF-8 records, possibly continued over several lines, with unique
    // decoded keys. Offsets always keep the author's escaped spelling.
    mtd readProperties() fail
        where ends .entries
        where ends .properties
    {
        if Utf8.startsWith(.bytes.toSlice(), "\uFEFF")
        {
            fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
        }

        var keys:   HashSet!{String}
        var joined: Array!{u8}  // The logical line, without its continuations.
        var origin: Array!{u64} // The source offset of each of its bytes.
        var from = 0_u64
        while from < .bytes.count
        {
            let bytes = .bytes.toSlice()
            var at    = from
            var end   = lineEnd(bytes, from)
            from      = nextLine(bytes, end)
            while at < end and propertySpace(bytes[at])
            {
                at += 1
            }

            // A comment never continues.
            if at == end or bytes[at] == '#' or bytes[at] == '!'
            {
                continue
            }

            joined.clear()
            origin.clear()
            for
            {
                let more = continues(bytes, at, end)
                for index in at until end - (more ? 1 : 0)
                {
                    joined.add(bytes[index])
                    origin.add(index)
                }

                if not more or from == bytes.count
                {
                    break
                }

                at   = from
                end  = lineEnd(bytes, from)
                from = nextLine(bytes, end)
                while at < end and propertySpace(bytes[at])
                {
                    at += 1
                }
            }

            if joined.isEmpty()
            {
                continue
            }

            if .entries.count == RowLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropRowLimit}
            }

            for byte in joined where (byte < ' ' and not propertySpace(byte)) or byte == 0x7F
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
            }

            let line  = cast(string, joined.toSlice())
            var split = 0_u64
            while split < line.count and not propertySeparator(cast(u8, line[split]))
            {
                split += line[split] == '\\' ? 2 : 1
            }

            let nameCount = split
            while split < line.count and propertySpace(cast(u8, line[split]))
            {
                split += 1
            }

            if split < line.count and (line[split] == '=' or line[split] == ':')
            {
                split += 1
            }

            while split < line.count and propertySpace(cast(u8, line[split]))
            {
                split += 1
            }

            let name = try decodeProperty(line[until nameCount])
            if name.isEmpty() or keys.contains(name)
            {
                fail Errors.UnsupportedFormatError{texts().ui_PropUnsupported}
            }

            let value      = try decodeProperty(line[split to])
            let hasValue   = split < line.count
            let valueStart = hasValue ? origin[split] : end
            let valueEnd   = hasValue ? origin[line.count - 1] + 1 : end
            keys.add(name)
            .entries.add({nameStart: origin[0], nameEnd: origin[nameCount - 1] + 1, valueStart: valueStart, valueEnd: valueEnd})
            .properties.add({name, value})
        }
    }
}
