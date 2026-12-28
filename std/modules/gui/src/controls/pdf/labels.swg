#global namespace Pdf

using Core

// Selects how a PDF page label adds a number after its prefix.
public enum PageLabelStyle
{
    Automatic           // Uses the page's one-based position without a prefix.
    PrefixOnly          // Uses only the prefix, which may be empty.
    Decimal             // Uses decimal digits.
    UppercaseRoman      // Uses uppercase Roman numerals.
    LowercaseRoman      // Uses lowercase Roman numerals.
    UppercaseLetter     // Uses A through Z, then AA through ZZ, and so on.
    LowercaseLetter     // Uses a through z, then aa through zz, and so on.
}

// Gives an editable page its displayed label.
//
// Selecting [[Gui.Pdf.PageLabelStyle.Automatic]] uses the position of the page in its document.
// Explicit labels belong to the page and keep their prefix and number when its position changes.
public struct PageLabel
{
    public
    {
        style:  PageLabelStyle = .Automatic     // Numbering style.
        prefix: String      // UTF-8 text before any number.
        number: u64 = 1     // Positive number for the selected style.
    }
}

private const PageLabelStyles: [5] struct {name: string, style: PageLabelStyle} = [
    {name: "D", style: .Decimal},
    {name: "R", style: .UppercaseRoman},
    {name: "r", style: .LowercaseRoman},
    {name: "A", style: .UppercaseLetter},
    {name: "a", style: .LowercaseLetter}]

internal func pageLabelStyleName(style: PageLabelStyle)->string
{
    for entry in PageLabelStyles where entry.style == style
    {
        return entry.name
    }

    return ""
}

private func pageLabelStyle(name: string)->PageLabelStyle
{
    for entry in PageLabelStyles where entry.name == name
    {
        return entry.style
    }

    return .PrefixOnly
}

// Decodes one byte of PDFDocEncoding, also used to look up legacy password bytes.
internal func pdfDocRune(byte: u8)->rune
{
    const Diacritics: [8] rune  = [0x02D8, 0x02C7, 0x02C6, 0x02D9, 0x02DD, 0x02DB, 0x02DA, 0x02DC]
    const Special:    [33] rune = [0xFFFD, 0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192,
                                   0x2044, 0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D,
                                   0x2018, 0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152,
                                   0x0160, 0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0xFFFD]
    if byte >= 0x18 and byte <= 0x1F
    {
        return Diacritics[byte - 0x18]
    }

    if byte >= 0x7F and byte <= 0x9F
    {
        return Special[byte - 0x7F]
    }

    if byte == 0xA0
    {
        return '€'
    }

    if byte == 0x16 or byte == 0xAD
    {
        return cast(rune, 0xFFFD)
    }

    return cast(rune, byte)
}

// A PDF text string uses PDFDocEncoding unless it carries a Unicode byte order mark.
internal func decodePdfTextString(text: string)->String
{
    let bytes = cast([..] const u8, text)
    if bytes.count >= 2 and bytes[0] == 0xFE and bytes[1] == 0xFF
    {
        return Text.decode(bytes[2 until], .Utf16Be)
    }

    if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    {
        return Text.decode(bytes[3 until], .Utf8)
    }

    var result: String
    for byte in bytes
    {
        result += pdfDocRune(byte)
    }

    return result
}

// A numbering range and the label of its first page.
internal struct PageLabelRange
{
    start: u64
    label: PageLabel
}

internal func readPageLabelRanges(parser: *PdfParser)->Array!{PageLabelRange}
    where ends parser
{
    var result: #returntype
    let root = parser.dict(parser.catalogId, "PageLabels")
    if root == InvalidNode
    {
        return result
    }

    var pending: Array!{u32}
    var visited: HashTable!{u32, bool}
    pending.add(root)
    while pending.count
    {
        let node = parser.resolve(pending.popBack())
        if node == InvalidNode or visited.contains(node) or visited.count > 4096
        {
            continue
        }

        visited[node] = true
        let numsId = parser.dict(node, "Nums")
        if numsId != InvalidNode and parser.nodes[numsId].kind == .Array
        {
            let pairs = parser.nodes[numsId].values
            for var index = 0_u64; index + 1 < pairs.count; index += 2
            {
                let start = parser.integer(pairs[index], -1)
                if start < 0
                {
                    continue
                }

                let labelId = parser.resolve(pairs[index + 1])
                var label   = PageLabel{}
                label.style  = pageLabelStyle(parser.name(parser.dict(labelId, "S")))
                label.prefix = #move decodePdfTextString(parser.stringValue(parser.dict(labelId, "P")))
                label.number = cast(u64, Math.max(parser.integer(parser.dict(labelId, "St"), 1), 1))
                result.add({start: cast(u64, start), label: #move label})
            }
        }

        let kidsId = parser.dict(node, "Kids")
        if kidsId != InvalidNode and parser.nodes[kidsId].kind == .Array
        {
            pending.add(parser.nodes[kidsId].values.toSlice())
        }
    }

    result.sort(func(a, b: PageLabelRange)->s32 => a.start < b.start ? -1 : (a.start > b.start ? 1 : 0))
    return result
}

// The caller reads page indexes in order, starting with a zero cursor.
internal func readPageLabel(ranges: [..] const PageLabelRange, index: u64, cursor: *u64)->PageLabel
{
    while deref cursor < ranges.count and ranges[deref cursor].start <= index
    {
        deref cursor += 1
    }

    if not deref cursor
    {
        return {}
    }

    let range = ref ranges[deref cursor - 1]
    var label = range.label
    if label.style != .PrefixOnly
    {
        label.number += index - range.start
    }

    return label
}
