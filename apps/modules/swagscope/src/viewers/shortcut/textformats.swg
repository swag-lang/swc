#global internal
#global namespace Viewers.Shortcut

using Core

private const TextLimit   = 1024 * 1024_u64
private const EntryLimit  = 4 * 1024_u64
private const ActionLimit = 32_u64

// One `key=value` line and the section it stands in.
private struct Entry
{
    section: String
    key:     String
    value:   String
}

// Reads a whole textual shortcut: Unicode when its bytes are, Western European otherwise.
private func readText(bytes: [..] const u8)->String fail
{
    if bytes.count > TextLimit
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    let encoding = Text.detectEncoding(bytes)
    let start    = Text.hasBom(bytes, encoding) ? Text.bomLength(encoding) : 0
    return Text.decode(bytes[start to], encoding)
}

private func readEntries(source: string)->Array!{Entry}
{
    var result:  #returntype
    var section: String
    var at = 0_u64
    while at < source.count and result.count < EntryLimit
    {
        let line = Binary.mailLine(source, at)
        let text = Latin1.trim(line.text)
        at = line.next
        if not text.count or text[0] == '#' or text[0] == ';'
        {
            continue
        }

        if text[0] == '['
        {
            let end = Utf8.indexOf(text, ']'_rune)
            section = text[1 until Math.min(end, text.count)]
            continue
        }

        let equals = Utf8.indexOf(text, '='_rune)
        if equals and equals < text.count
        {
            result.add({section, Latin1.trim(text[until equals]), Latin1.trim(text[equals + 1 to])})
        }
    }

    return result
}

private func entryValue(entries: *const Array!{Entry}, section, key: string)->string
{
    for ref entry in entries
    {
        if Utf8.compare(entry.section, section, .Latin1NoCase) == 0 and Utf8.compare(entry.key, key, .Latin1NoCase) == 0
        {
            return entry.value
        }
    }

    return ""
}

private func numberValue(text: string)->u32 => catch StrConv.toU32(text) orelse 0

// Resolves the escapes a desktop entry spells its values with.
private func desktopText(source: string)->String
{
    var result: #returntype
    var index = 0_u64
    while index < source.count
    {
        let byte = source[index]
        index += 1
        if byte != '\\' or index == source.count
        {
            result += byte
            continue
        }

        let escaped = source[index]
        index += 1
        switch escaped
        {
        case 's': result += ' '_u8
        case 'n': result += '\n'_u8
        case 't': result += '\t'_u8
        case 'r': result += '\r'_u8
        default:  result += escaped
        }
    }

    return result
}

// Returns the program a desktop command starts, without its quotes and its arguments.
private func desktopProgram(command: string)->string
{
    let quoted = command.count and command[0] == '"'
    let rest   = quoted ? command[1 to] : command
    let end    = Utf8.indexOf(rest, quoted ? '"'_rune : ' '_rune)
    return rest[until Math.min(end, rest.count)]
}

// Turns a `file:` address into the path it names, and leaves any other address as written.
func addressPath(address: string)->String
{
    const Scheme = "file:"
    if not Utf8.startsWith(address, Scheme, .Latin1NoCase)
    {
        return {}
    }

    // After an empty or local authority the path starts at its slash; another host is a share.
    var rest = address[Scheme.count to]
    var host = ""
    if Utf8.startsWith(rest, "//")
    {
        rest = rest[2 to]
        let slash = Math.min(Utf8.indexOf(rest, '/'_rune), rest.count)
        host = rest[until slash]
        rest = rest[slash to]
    }

    var bytes: Array!{u8}
    var index = 0_u64
    while index < rest.count
    {
        if rest[index] == '%' and
           rest.count - index > 2 and
           Latin1.isHexDigit(rest[index + 1]) and
           Latin1.isHexDigit(rest[index + 2])
        {
            bytes.add(hexDigit(rest[index + 1]) * 16 + hexDigit(rest[index + 2]))
            index += 3
            continue
        }

        bytes.add(rest[index])
        index += 1
    }

    if not Utf8.isValid(bytes.toSlice())
    {
        return {}
    }

    // A drive letter follows the slash of a Windows path.
    let path = cast(string, bytes.toSlice())
    if path.count > 2 and path[0] == '/' and Latin1.isLetter(path[1]) and path[2] == ':'
    {
        return path[1 to]
    }

    if not host.count or Utf8.compare(host, "localhost", .Latin1NoCase) == 0
    {
        return path
    }

    var share: String = "//"
    share += host
    share += path
    return share
}

private func hexDigit(byte: u8)->u8 => Latin1.isDigit(byte) ? byte - '0'_u8 : Latin1.toLower(byte) - 'a'_u8 + 10

impl Document
{
    // Reads a Windows internet shortcut.
    mtd readInternetShortcut(bytes: [..] const u8) fail
    {
        const Section = "InternetShortcut"

        let source  = try readText(bytes)
        let entries = readEntries(source)
        .target        = entryValue(ref entries, Section, "URL")
        .workingFolder = entryValue(ref entries, Section, "WorkingDirectory")
        .icon          = entryValue(ref entries, Section, "IconFile")
        .iconIndex     = catch StrConv.toS32(entryValue(ref entries, Section, "IconIndex")) orelse 0
        .hotKey        = cast(u16, numberValue(entryValue(ref entries, Section, "HotKey")) & 0xFFFF)
        .showCommand   = numberValue(entryValue(ref entries, Section, "ShowCommand"))
        if .target.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_NoTarget}
        }
    }

    // Reads a freedesktop entry: a program with its actions, a link, or a folder.
    mtd readDesktopEntry(bytes: [..] const u8) fail
        where ends .actions
    {
        const Section = "Desktop Entry"
        const Action  = "Desktop Action "

        let source  = try readText(bytes)
        let entries = readEntries(source)
        let type    = entryValue(ref entries, Section, "Type")
        if not type.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .name          = desktopText(entryValue(ref entries, Section, "Name"))
        .description   = desktopText(entryValue(ref entries, Section, "Comment"))
        .workingFolder = desktopText(entryValue(ref entries, Section, "Path"))
        .icon          = desktopText(entryValue(ref entries, Section, "Icon"))
        .categories    = desktopText(entryValue(ref entries, Section, "Categories"))
        .mediaTypes    = desktopText(entryValue(ref entries, Section, "MimeType"))
        .terminal      = entryValue(ref entries, Section, "Terminal") == "true"
        if type == "Link"
        {
            .target = desktopText(entryValue(ref entries, Section, "URL"))
        }
        else
        {
            .target  = desktopText(entryValue(ref entries, Section, "Exec"))
            .command = true
            .program = desktopProgram(.target)
        }

        for ref entry in entries where Utf8.startsWith(entry.section, Action) and entry.key == "Name"
        {
            if .actions.count == ActionLimit
            {
                break
            }

            .actions.add({desktopText(entry.value), desktopText(entryValue(ref entries, entry.section, "Exec"))})
        }
    }

    // Reads the address a macOS location file holds, in either form of a property list.
    mtd readWebLocation(bytes: [..] const u8) fail
    {
        const Key = "URL"

        if isBinaryPropertyList(bytes)
        {
            .target = try binaryPropertyText(bytes, Key)
        }
        else
        {
            let source = try readText(bytes)
            .target = try xmlPropertyText(source, Key)
        }

        if .target.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_NoTarget}
        }
    }
}

// Returns the string that follows `key` in an XML property list, or an empty text.
private func xmlPropertyText(source, key: string)->String fail
{
    var scan = Package.Scanner.create(source)
    scan.allowDocumentType = true
    var token:   Package.Token
    var element: String
    var text:    String
    var found:   bool
    while scan.next(ref token)
    {
        switch token.kind
        {
        case .Start:
            element = token.empty ? String{} : token.name
            text.clear()

        case .Text:
            text += token.text

        case .End:
            if found and element == "string"
            {
                return text
            }

            if element == "key"
            {
                found = Latin1.trim(text) == key
            }

            element.clear()
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return {}
}
