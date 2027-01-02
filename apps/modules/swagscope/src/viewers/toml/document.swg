#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.TomlTree

using Core

private const ByteLimit  = 1024 * 1024_u64
private const EntryLimit = 8192_u64
private const PathLimit  = 1024_u64
private const DepthLimit = 32_u64

// Aggregate values are inspected as a whole. Each range refers to the original UTF-8 bytes.
enum Kind
{
    Table
    Text
    Boolean
    Integer
    Float
    DateTime
    Array
    InlineTable
}

struct Entry
{
    path:       String
    kind:       Kind
    parent:     u64 = Swag.U64.Max
    element:    u64 = Swag.U64.Max // Position of a `[[...]]` table in its array.
    keyStart:   u64
    keyEnd:     u64
    valueStart: u64
    valueEnd:   u64
}

struct Document
{
    bytes:   Array!{u8}
    entries: Array!{Entry}
}

private struct PathRecord
{
    index:   u64 = Swag.U64.Max
    fromKey: bool
}

private struct Parser
{
    source:  string
    at:      u64
    section: u64 = Swag.U64.Max
    paths:   HashTable!{String, PathRecord}
    arrays:  HashTable!{String, u64}        // Element count of each array of tables, by resolved path.
    entries: Array!{Entry}
}

private func digit(value: u8)->bool   => value >= '0' and value <= '9'
private func bareKey(value: u8)->bool => digit(value) or
                                         value == '-' or
                                         value == '_' or
                                         (value >= 'a' and value <= 'z') or
                                         (value >= 'A' and value <= 'Z')

impl Document
{
    func load(fileName: string)->Document fail
    {
        var file = try File.openReadLive(fileName)
        let size = try file.size()
        if size > ByteLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_ByteLimit}
        }

        var result: #returntype
        result.bytes.resize(size)
        if size and not try file.readExactAt(0, result.bytes.toSlice())
        {
            fail Errors.InvalidFormatError{texts().ui_Incomplete}
        }

        if not Utf8.isValid(result.bytes.toSlice())
        {
            fail Errors.UnsupportedFormatError{texts().ui_Unsupported}
        }

        let source = result.spelling(0, size)
        var parser = Parser{source: source, at: Utf8.startsWith(source, "\uFEFF") ? 3 : 0}
        try parser.read()
        result.entries = #move parser.entries
        return result
    }

    mtd const spelling(start, end: u64)->string => cast(string, .bytes.toSlice()[start until end])

    mtd const value(index: u64)->string
    {
        let entry = ref .entries[index]
        return .spelling(entry.valueStart, entry.valueEnd)
    }
}

private impl Parser
{
    mtd const byte(ahead = 0_u64)->u8 => .at + ahead < .source.count ? cast(u8, .source[.at + ahead]) : 0

    mtd consume(value: u8)->bool
    {
        if .at == .source.count or .byte() != value
        {
            return false
        }

        .at += 1
        return true
    }

    mtd require(value: u8) fail
    {
        if not .consume(value)
        {
            fail Errors.InvalidFormatError{texts().ui_Unsupported}
        }
    }

    mtd space(newlines = false)
    {
        while .at < .source.count
        {
            let ink = .byte()
            if ink == ' ' or ink == '\t'
            {
                .at += 1
            }
            else if newlines and (ink == '\n' or (ink == '\r' and .byte(1) == '\n'))
            {
                .at += ink == '\r' ? 2 : 1
            }
            else if newlines and ink == '#'
            {
                .comment()
            }
            else
            {
                break
            }
        }
    }

    mtd comment()
    {
        while .at < .source.count and .byte() != '\r' and .byte() != '\n'
        {
            .at += 1
        }
    }

    mtd endLine() fail
    {
        .space()
        if .byte() == '#'
        {
            .comment()
        }

        if .at < .source.count
        {
            discard .consume('\r')
            try .require('\n')
        }
    }

    mtd quoted(key: bool) fail
    {
        let quote = .byte()
        .at += 1
        if .byte() == quote and .byte(1) == quote
        {
            if key
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            .at += 2
            try .multiline(quote)
            return
        }

        while .at < .source.count
        {
            let ink = .byte()
            .at += 1
            if ink == quote
            {
                return
            }

            if ink == '\\' and quote == '"' and not key
            {
                try .escape()
            }
            else if (ink < 32 and ink != '\t') or ink == 127 or (key and (ink == '"' or ink == '\\'))
            {
                fail Errors.UnsupportedFormatError{texts().ui_Unsupported}
            }
        }

        fail Errors.InvalidFormatError{texts().ui_Unsupported}
    }

    // Scans the rest of a multiline string. One or two quotes are content, three close it, and
    // up to two more may precede the closing three.
    mtd multiline(quote: u8) fail
    {
        while .at < .source.count
        {
            let ink = .byte()
            if ink == quote
            {
                var run = 1_u64
                while .byte(run) == quote
                {
                    run += 1
                }

                if run > 5
                {
                    fail Errors.InvalidFormatError{texts().ui_Unsupported}
                }

                .at += run
                if run >= 3
                {
                    return
                }

                continue
            }

            .at += 1
            if ink == '\\' and quote == '"'
            {
                // A backslash that ends its line joins it to the next one.
                var ahead = 0_u64
                while .byte(ahead) == ' ' or .byte(ahead) == '\t'
                {
                    ahead += 1
                }

                if .byte(ahead) == '\n' or (.byte(ahead) == '\r' and .byte(ahead + 1) == '\n')
                {
                    .at += ahead
                }
                else
                {
                    try .escape()
                }
            }
            else if ink == '\r'
            {
                try .require('\n')
            }
            else if (ink < 32 and ink != '\t' and ink != '\n') or ink == 127
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }
        }

        fail Errors.InvalidFormatError{texts().ui_Unsupported}
    }

    mtd escape() fail
    {
        let kind = .byte()
        .at += 1
        if kind == '"' or
           kind == '\\' or
           kind == 'b' or
           kind == 't' or
           kind == 'n' or
           kind == 'f' or
           kind == 'r'
        {
            return
        }

        let count  = kind == 'u' ? 4 : kind == 'U' ? 8 : 0
        var scalar = 0_u32
        for _ in count
        {
            let ink    = .byte()
            let nibble = digit(ink) ? ink - '0' : ink >= 'a' and ink <= 'f' ? ink - 'a' + 10 :
                         ink >= 'A' and ink <= 'F' ? ink - 'A' + 10 : 16
            if nibble >= 16
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            scalar = (scalar << 4) | nibble
            .at    += 1
        }

        if not count or scalar > 0x10FFFF or (scalar >= 0xD800 and scalar <= 0xDFFF)
        {
            fail Errors.InvalidFormatError{texts().ui_Unsupported}
        }
    }

    // Produces a path whose delimiters cannot be mistaken for dots inside quoted keys.
    mtd key()->String fail
    {
        var result: #returntype
        for
        {
            let start = .at
            let quote = .byte() == '"' or .byte() == '\''
            if quote
            {
                try .quoted(key: true)
            }
            else
            {
                while bareKey(.byte())
                {
                    .at += 1
                }
            }

            if .at == start
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            let item = quote ? .source[start + 1 until .at - 1] : .source[start until .at]
            var bare = item.count != 0
            for ink in cast([..] const u8, item) where not bareKey(ink)
            {
                bare = false
                break
            }

            if bare
            {
                result += item
            }
            else
            {
                result += Format.toString("\"%\"", item)
            }

            if result.count > PathLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_EntryLimit}
            }

            let end = .at
            .space()
            if not .consume('.')
            {
                .at = end
                return result
            }

            result += '.'_u8
            .space()
        }
    }

    mtd digits()->u64 fail
    {
        var count = 0_u64
        while digit(.byte())
        {
            count += 1
            .at   += 1
            if .consume('_') and not digit(.byte())
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }
        }

        if not count
        {
            fail Errors.UnsupportedFormatError{texts().ui_Unsupported}
        }

        return count
    }

    mtd number()->Kind fail
    {
        let start = .at
        if .byte() == '+' or .byte() == '-'
        {
            .at += 1
        }

        let zero = .byte() == '0'
        if (try .digits()) > 1 and zero
        {
            fail Errors.InvalidFormatError{texts().ui_Unsupported}
        }

        var result = Kind.Integer
        if .consume('.')
        {
            discard try .digits()
            result = .Float
        }

        if .consume('e') or .consume('E')
        {
            if .byte() == '+' or .byte() == '-'
            {
                .at += 1
            }

            discard try .digits()
            result = .Float
        }

        if result == .Integer
        {
            let spelling  = .source[start until .at]
            let negative  = .source[start] == '-'
            let limit     = cast(u64, Swag.S64.Max) + (negative ? 1 : 0)
            var magnitude = 0_u64
            for ink in cast([..] const u8, spelling) where digit(ink)
            {
                let part = cast(u64, ink - '0')
                if magnitude > (limit - part) / 10
                {
                    fail Errors.UnsupportedFormatError{texts().ui_Unsupported}
                }

                magnitude = magnitude * 10 + part
            }
        }

        return result
    }

    // Reads exactly `count` digits and returns their value, which must be within `low` and `high`.
    mtd field(count, low, high: u64)->u64 fail
    {
        var result = 0_u64
        for _ in count
        {
            if not digit(.byte())
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            result = result * 10 + cast(u64, .byte() - '0')
            .at   += 1
        }

        if result < low or result > high
        {
            fail Errors.InvalidFormatError{texts().ui_Unsupported}
        }

        return result
    }

    // Reads `HH:MM:SS` with an optional fraction. A leap second is accepted.
    mtd time() fail
    {
        discard try .field(2, 0, 23)
        try .require(':')
        discard try .field(2, 0, 59)
        try .require(':')
        discard try .field(2, 0, 60)
        if .consume('.')
        {
            discard try .field(1, 0, 9)
            while digit(.byte())
            {
                .at += 1
            }
        }
    }

    // Reads a local date, a local date and time, or a date and time with its offset.
    mtd date() fail
    {
        let year  = try .field(4, 0, 9999)
        try .require('-')
        let month = try .field(2, 1, 12)
        try .require('-')
        let leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
        var days = 31_u64
        if month == 4 or month == 6 or month == 9 or month == 11
        {
            days = 30
        }
        else if month == 2
        {
            days = leap ? 29 : 28
        }

        discard try .field(2, 1, days)
        let separator = .byte()
        if separator != 'T' and
           separator != 't' and
           not (separator == ' ' and digit(.byte(1)) and digit(.byte(2)) and .byte(3) == ':')
        {
            return
        }

        .at += 1
        try .time()
        if .consume('Z') or .consume('z')
        {
            return
        }

        if .consume('+') or .consume('-')
        {
            discard try .field(2, 0, 23)
            try .require(':')
            discard try .field(2, 0, 59)
        }
    }

    mtd value(depth: u64)->Kind fail
    {
        if depth == DepthLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_EntryLimit}
        }

        let ink = .byte()
        if ink == '"' or ink == '\''
        {
            try .quoted(key: false)
            return .Text
        }

        if ink == '[' or ink == '{'
        {
            let array = ink == '['
            let close = array ? ']'_u8 : '}'_u8
            .at += 1
            .space(newlines: array)
            var keys: HashTable!{String, bool}
            while not .consume(close)
            {
                if not array
                {
                    let key = try .key()
                    if keys.tryFind(key)
                    {
                        fail Errors.InvalidFormatError{texts().ui_Unsupported}
                    }

                    keys.add(key, true)
                    .space()
                    try .require('=')
                    .space()
                }

                discard try .value(depth + 1)
                .space(newlines: array)
                if not .consume(',')
                {
                    try .require(close)
                    break
                }

                .space(newlines: array)
                if not array and .byte() == close
                {
                    fail Errors.InvalidFormatError{texts().ui_Unsupported}
                }
            }

            return array ? Kind.Array : Kind.InlineTable
        }

        let remaining = .source[.at to]
        if Utf8.startsWith(remaining, "true") or Utf8.startsWith(remaining, "false")
        {
            .at += ink == 't' ? 4 : 5
            return .Boolean
        }

        if digit(ink) and digit(.byte(1))
        {
            if .byte(2) == ':'
            {
                try .time()
                return .DateTime
            }

            if digit(.byte(2)) and digit(.byte(3)) and .byte(4) == '-'
            {
                try .date()
                return .DateTime
            }
        }

        return try .number()
    }

    // Places the latest element of each array of tables into a header path. The last key of the
    // path names the table itself: `[[...]]` appends an element to it, and `[...]` may not reopen it.
    mtd resolve(entry: *Entry, path: string, element: bool) fail
    {
        var result: String
        var quoted = false
        var start  = 0_u64
        for offset in path.count + 1
        {
            let ink = offset < path.count ? cast(u8, path[offset]) : cast(u8, '.')
            if ink == '"'
            {
                quoted = not quoted
            }

            if ink != '.' or quoted
            {
                continue
            }

            if start
            {
                result += '.'_u8
            }

            result += path[start until offset]
            start   = offset + 1
            if offset == path.count
            {
                break
            }

            if let record = .arrays.tryFind(result)
            {
                result += Format.toString("[%]", record.value - 1)
            }
        }

        if not element
        {
            if .arrays.tryFind(result)
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            entry.path = #move result
            return
        }

        var count = 0_u64
        if let record = .arrays.tryFind(result)
        {
            count        = record.value
            record.value = count + 1
        }
        else
        {
            // The array itself takes its name, so that nothing else can.
            if .paths.tryFind(result)
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            .paths.add(result, {})
            .arrays.add(result, 1)
        }

        entry.element = count
        entry.path    = Format.toString("%[%]", result, count)
    }

    mtd publish(entry: *Entry) fail
    {
        if .entries.count == EntryLimit or entry.path.count > PathLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_EntryLimit}
        }

        // The index distinguishes a named table from implicit prefixes and assigned values.
        let path   = entry.path.toString()
        let index  = .entries.count
        let table  = entry.kind == .Table
        var quoted = false
        for ink, offset in cast([..] const u8, path)
        {
            if ink == '"'
            {
                quoted = not quoted
            }
            else if ink == '.' and not quoted
            {
                let prefix = String.from(path[until offset])
                if .arrays.tryFind(prefix)
                {
                    fail Errors.InvalidFormatError{texts().ui_Unsupported}
                }

                if let record = .paths.tryFind(prefix)
                {
                    let parent = record.value.index
                    if parent != Swag.U64.Max
                    {
                        if .entries[parent].kind != .Table
                        {
                            fail Errors.InvalidFormatError{texts().ui_Unsupported}
                        }

                        if table
                        {
                            entry.parent = parent
                        }
                    }
                }
                else
                {
                    if .paths.count == EntryLimit
                    {
                        fail Errors.UnsupportedFormatError{texts().ui_EntryLimit}
                    }

                    .paths.add(prefix, {fromKey: not table})
                }
            }
        }

        if let record = .paths.tryFind(entry.path)
        {
            if record.value.index != Swag.U64.Max or record.value.fromKey or not table
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            record.value.index = index
        }
        else
        {
            if .paths.count == EntryLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_EntryLimit}
            }

            .paths.add(entry.path, {index: index})
        }

        .entries.add(#move deref entry)
    }

    mtd read() fail
    {
        .space(newlines: true)
        while .at < .source.count
        {
            let table = .consume('[')
            let element = table and .consume('[')

            .space()
            var entry: Entry
            entry.keyStart = .at
            let key = try .key()
            entry.keyEnd = .at
            .space()
            if table
            {
                try .require(']')
                if element
                {
                    try .require(']')
                }

                try .resolve(ref entry, key, element)
                .section = .entries.count
            }
            else
            {
                try .require('=')
                .space()
                entry.parent     = .section
                entry.path       = .section == Swag.U64.Max ? key : Format.toString("%.%", .entries[.section].path, key)
                entry.valueStart = .at
                entry.kind       = try .value(0)
                entry.valueEnd   = .at
            }

            try .endLine()
            try .publish(ref entry)
            .space(newlines: true)
        }
    }
}
