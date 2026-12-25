#global internal
#global namespace Doc

using Core, Swag

// Everything here works on bytes: the pages keep the encoding of the sources, and every character that the
// generator looks for is ASCII.

#[Swag.Inline]
{
    // The classes of characters of the C library in its default locale.
    func isSpace(c: u8)->bool
        where never writes     => c == ' ' or (c - #wrap 9) <= 4
    func isDigit(c: u8)->bool
        where never writes     => (c - #wrap '0') <= 9
    func isUpper(c: u8)->bool     => (c - #wrap 'A') <= 25
    func isWordStart(c: u8)->bool
        where never writes => ((c | 0x20) - #wrap 'a') <= 25 or c == '_'
    func isWordPart(c: u8)->bool
        where never writes  => isWordStart(c) or isDigit(c)
    func toLower(c: u8)->u8       => isUpper(c) ? c | 0x20 : c
    func anchorByte(c: u8)->u8    => isWordPart(c) or c == '-' ? c : cast(u8, '_')
    func toUpper(c: u8)->u8       => (c - #wrap 'a') <= 25 ? c & 0xDF : c

    // Returns the bytes of `text` from `start` to `stop`, which is not part of them.
    func cut(text: string, start, stop: u64)->string
        where never writes => Swag.makeString(text.buffer + start, stop - start)

    // Returns the bytes of `text` from `start` to its end.
    func cut(text: string, start: u64)->string => Swag.makeString(text.buffer + start, text.count - start)
}

// Returns whether `what` is in `text` at `at`.
func hasAt(text: string, at: u64, what: string)->bool
    where never writes
{
    if at + what.count > text.count
    {
        return false
    }

    for i in what.count
    {
        if text[at + i] != what[i]
        {
            return false
        }
    }

    return true
}

// Returns the position of `what` in `text` from `from`, or [[Swag.U64.Max]].
func find(text, what: string, from: u64 = 0)->u64
{
    return from >= text.count ? Swag.U64.Max : Utf8.indexOf(text, what, from)
}

// Returns the position of the last `what` in `text`, or [[Swag.U64.Max]].
func findLast(text: string, what: u8)->u64
{
    for i in reversed(text.count)
    {
        if text[i] == what
        {
            return i
        }
    }

    return Swag.U64.Max
}

// Returns `text` without the white space around it.
func trim(text: string)->string
    where never writes
{
    var first = 0_u64
    var last  = text.count
    while first < last and isSpace(text[first])
    {
        first += 1
    }

    while last > first and isSpace(text[last - 1])
    {
        last -= 1
    }

    return cut(text, first, last)
}

// Appends the lines of `text`, ended by `\n`, `\r` or `\r\n`. A text that ends a line has an empty last one.
func appendLines(lines: *Array!{string}, text: string)
    where lines keeps text
    where ends lines
{
    var start = 0_u64
    for i in text.count
    {
        let c = text[i]
        if i < start or (c != '\n' and c != '\r')
        {
            continue
        }

        lines.add(cut(text, start, i))
        start = i + (hasAt(text, i, "\r\n") ? 2 : 1)
    }

    lines.add(cut(text, start))
}

// Returns the length of the valid UTF-8 sequence at `at`, or zero.
func sequenceLength(text: string, at: u64)->u64
{
    let decoded = Utf8.decodeRune(cut(text, at))
    return decoded.eat == 1 and text[at] >= 0x80 ? 0 : decoded.eat
}

// Appends `text` to an HTML text.
func appendEscaped(html: *String, text: string)
{
    appendEscaped(html, text, false)
}

// Appends `text` as the value of an attribute between double quotes.
func appendAttribute(html: *String, text: string)
{
    appendEscaped(html, text, true)
}

private func appendEscaped(html: *String, text: string, isAttribute: bool)
{
    var start = 0_u64
    for i in text.count
    {
        var entity: string
        switch text[i]
        {
        case '&': entity = "&amp;"
        case '<': entity = "&lt;"
        case '>': entity = "&gt;"
        case '"': entity = isAttribute ? "&quot;" : ""
        default:  continue
        }

        if entity.count
        {
            html.append(cut(text, start, i))
            html.append(entity)
            start = i + 1
        }
    }

    html.append(cut(text, start))
}

// Appends the text of a source of the module that is part of the pages, with `\n` alone at the end of each line.
//
// The line endings of a checkout must not change the pages.
func appendResource(html: *String, bytes: [..] const u8)
{
    html.reserve(html.length + bytes.count + 1)
    for c in bytes where c != '\r'
    {
        html.append(c)
    }
}

// Appends the anchor of a name: the name with `_` for each character that an anchor does not keep.
func appendAnchor(html: *String, name: string)
{
    if name.count == 0 or isDigit(name[0])
    {
        html.append("_")
    }

    for c in name
    {
        html.append(anchorByte(c))
    }
}

// Returns whether two names have the same anchor.
func sameAnchor(left, right: string)->bool
{
    if left.count != right.count
    {
        return false
    }

    for i in left.count
    {
        if anchorByte(left[i]) != anchorByte(right[i])
        {
            return false
        }
    }

    return true
}

// Returns the title that a file name stands for: `001_the_basics` gives `001 the Basics`.
func titleOf(name: string)->String
{
    const Small = ["and", "or", "in", "the", "of", "a", "an", "but", "for", "nor", "on", "at", "by", "with", "to"]

    var words: Array!{string}
    var start = 0_u64
    for i in name.count + 1
    {
        if i == name.count or isSpace(name[i]) or name[i] == '_'
        {
            if i > start
            {
                words.add(cut(name, start, i))
            }

            start = i + 1
        }
    }

    var result: #returntype
    for word, index in words
    {
        if index
        {
            result.append(" ")
        }

        let first = result.length
        for c in word
        {
            result.append(toLower(c))
        }

        let lower = cut(result, first)
        if index == 0 or index + 1 == words.count or not Slice.contains(Small, lower)
        {
            result.bytes()[first] = toUpper(word[0])
        }
    }

    return result
}

// Returns the part of a path after its last separator.
func fileName(path: string)->string
{
    for i in reversed(path.count)
    {
        if path[i] == '/' or path[i] == '\\'
        {
            return cut(path, i + 1)
        }
    }

    return path
}

// Returns the name of a file without its directory and its extension.
func fileStem(path: string)->string
{
    let name = fileName(path)
    let dot  = findLast(name, '.')
    return dot == 0 or dot == Swag.U64.Max ? name : cut(name, 0, dot)
}

// Returns whether the name of a file ends with `extension`, dot included.
func hasExtension(path, extension: string)->bool => path.count > extension.count and hasAt(path, path.count - extension.count, extension)

// Orders two texts by their bytes.
func compareBytes(left, right: string)->s32
{
    for i in Math.min(left.count, right.count)
    {
        if left[i] != right[i]
        {
            return left[i] < right[i] ? -1 : 1
        }
    }

    return left.count == right.count ? 0 : left.count < right.count ? -1 : 1
}

// Orders two names as a reader looks for them: letters before their case, then the shortest one.
func compareNames(left, right: string)->s32
{
    for i in Math.min(left.count, right.count)
    {
        let a = toLower(left[i])
        let b = toLower(right[i])
        if a != b
        {
            return a < b ? -1 : 1
        }
    }

    return left.count == right.count ? compareBytes(left, right) : left.count < right.count ? -1 : 1
}
