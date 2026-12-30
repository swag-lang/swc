#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.IniTree

using Core

private const ByteLimit = 1024 * 1024_u64
const RowLimit = 8192_u64

enum Dialect
{
    Ini
    Properties
}

// Offsets name the original UTF-8 bytes, including continuation indentation and line endings.
struct Entry
{
    nameStart:  u64
    nameEnd:    u64
    valueStart: u64
    valueEnd:   u64
    section:    u64 = Swag.U64.Max
}

struct Property
{
    name:  String
    value: String
}

struct Document
{
    bytes:      Array!{u8}
    entries:    Array!{Entry}
    properties: Array!{Property}
    dialect:    Dialect
}

private func horizontal(value: u8)->bool => value == ' ' or value == '\t'

impl Document
{
    func load(fileName, identity: string, dialect: Dialect = .Ini)->Document fail
    {
        var file    = try File.openReadRegular(fileName)
        let version = try file.version()
        let size    = version.size()
        let changed = dialect == .Properties ? texts().ui_PropChanged : texts().ui_Changed
        if viewerFileIdentity(version) != identity
        {
            fail Errors.InvalidFormatError{changed}
        }

        if size > ByteLimit
        {
            fail Errors.UnsupportedFormatError{dialect == .Properties ? texts().ui_PropByteLimit : texts().ui_ByteLimit}
        }

        var result: #returntype
        result.dialect = dialect
        result.bytes.resize(size)
        if size and not try file.readExactAt(0, result.bytes.toSlice()) or not version.sameVersion(try file.version())
        {
            fail Errors.InvalidFormatError{changed}
        }

        if not Utf8.isValid(result.bytes.toSlice())
        {
            fail Errors.UnsupportedFormatError{dialect == .Properties ? texts().ui_PropUnsupported : texts().ui_Unsupported}
        }

        if dialect == .Properties
        {
            try result.readProperties()
        }
        else
        {
            try result.read()
        }

        return result
    }

    mtd const spelling(start, end: u64)->string => cast(string, .bytes.toSlice()[start until end])

    mtd const isKey(index: u64)->bool =>
        index < .entries.count and (.dialect == .Properties or .entries[index].section != Swag.U64.Max)

    mtd const name(index: u64)->string
    {
        if .dialect == .Properties
        {
            return .properties[index].name.toString()
        }

        let entry = ref .entries[index]
        return .spelling(entry.nameStart, entry.nameEnd)
    }

    mtd const value(index: u64)->string =>
        .dialect == .Properties ? .properties[index].value.toString() : .sourceValue(index)

    mtd const sourceValue(index: u64)->string
    {
        let entry = ref .entries[index]
        return .spelling(entry.valueStart, entry.valueEnd)
    }

    // The sectioned INI profile is case-sensitive. It keeps values literal and supports
    // indented continuations. A different dialect or ambiguous input leaves only the source.
    private mtd read() fail
    {
        var sections: HashTable!{string, bool}
        var keys:     HashTable!{string, bool}
        var section  = Swag.U64.Max
        var previous = Swag.U64.Max
        var indent   = 0_u64
        let source   = .spelling(0, .bytes.count)
        var from     = Utf8.startsWith(source, "\uFEFF") ? 3_u64 : 0
        while from < .bytes.count
        {
            var end = from
            while end < .bytes.count and .bytes[end] != '\n'
            {
                end += 1
            }

            let lineStart = from
            from = end + (end < .bytes.count ? 1 : 0)
            var at = lineStart
            if end > at and .bytes[end - 1] == '\r'
            {
                end -= 1
            }

            for ink in .bytes[at until end] where (ink < ' ' and ink != '\t') or ink == 0x7F
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            while at < end and horizontal(.bytes[at])
            {
                at += 1
            }

            while end > at and horizontal(.bytes[end - 1])
            {
                end -= 1
            }

            if at == end or .bytes[at] == '#' or .bytes[at] == ';'
            {
                continue
            }

            if previous != Swag.U64.Max and at - lineStart > indent
            {
                .entries[previous].valueEnd = end
                continue
            }

            if .entries.count == RowLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_RowLimit}
            }

            if .bytes[at] == '['
            {
                if end - at < 3 or .bytes[end - 1] != ']'
                {
                    fail Errors.InvalidFormatError{texts().ui_Unsupported}
                }

                let name = .spelling(at + 1, end - 1)
                if Utf8.contains(name, "[") or
                   Utf8.contains(name, "]") or
                   name == "DEFAULT" or
                   sections.tryFind(name)
                {
                    fail Errors.UnsupportedFormatError{texts().ui_Unsupported}
                }

                sections.add(name, true)
                keys.clear()
                section  = .entries.count
                previous = Swag.U64.Max
                .entries.add({nameStart: at + 1, nameEnd: end - 1})
                continue
            }

            let nameStart = at
            while at < end and .bytes[at] != '=' and .bytes[at] != ':'
            {
                at += 1
            }

            if at == end or at == nameStart or section == Swag.U64.Max
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            var nameEnd = at
            while nameEnd > nameStart and horizontal(.bytes[nameEnd - 1])
            {
                nameEnd -= 1
            }

            let name = .spelling(nameStart, nameEnd)
            if keys.tryFind(name)
            {
                fail Errors.InvalidFormatError{texts().ui_Unsupported}
            }

            keys.add(name, true)
            at += 1
            while at < end and horizontal(.bytes[at])
            {
                at += 1
            }

            indent   = nameStart - lineStart
            previous = .entries.count
            .entries.add({nameStart: nameStart, nameEnd: nameEnd, valueStart: at, valueEnd: end, section: section})
        }
    }
}
