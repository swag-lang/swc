//! Format: Subtitle pages of teletext inside a transport stream, ETSI EN 300 472 and EN 300 706.
//! Supported: Pages in the Latin, Cyrillic, Greek, Arabic and Hebrew character sets, with the national characters, and the accents and symbols of enhancement packets (X/26). The region of the character set comes from packets X/28 and M/29.
//! Not supported: Colors and places, mosaics, and pages that a subtitle descriptor does not name.
//! Role: This file takes the lines of the named pages out of the packets and turns each showing of a page into text.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core

private const TeletextRows    = 25_u64     // Row 0 is the header of the page, and holds no text of it.
private const TeletextColumns = 40_u64

// Bytes of a teletext descriptor for one page: the language, its kind and magazine, and the number.
private const PageBytes = 5_u64

// Bytes of one line of a packet after its head: the field, the framing, the address and the data.
private const LineBytes = 44_u64

// What one national option puts in place of thirteen characters of the basic set.
private const NationalCodes = "#$@[\\]^_`{|}~"

private const English  = "£$@←½→↑#—¼‖¾÷"
private const German   = "#$§ÄÖÜ^_°äöüß"
private const Swedish  = "#¤ÉÄÖÅÜ_éäöåü"
private const Italian  = "£$é°ç→↑#ùàòèì"
private const French   = "éïàëêùî#èâôûç"
private const Spanish  = "ç$¡áéíóú¿üñèà"
private const Czech    = "#ůčťžýířéáěúš"
private const Polish   = "#ńąƵŚŁćóężśłź"
private const Turkish  = "₺ğİŞÖÇÜĞışöçü"
private const Slovene  = "#ËČĆŽĐŠëčćžđš"
private const Romanian = "#¤ŢÂŞĂÎıţâşăî"
private const Estonian = "#õŠÄÖŽÜÕšäöžü"
private const Baltic   = "#$ŠėęŽčūšąųžį"

// The characters of the sets without Latin letters, from code 0x40 on.
private const Serbian   = "ЧАБЦДЕФГХИЈКЛМНОПЌРСТУВЃЉЊЗЋЖЂШЏчабцдефгхијклмнопќрстувѓљњзћжђш■"
private const Russian   = "ЮАБЦДЕФГХИЙКЛМНОПЯРСТУЖВЬЪЗШЭЩЧЫюабцдефгхийклмнопярстужвьъзшэщч■"
private const Ukrainian = "ЮАБЦДЕФГХИЙКЛМНОПЯРСТУЖВЬІЗШЄЩЧЇюабцдефгхийклмнопярстужвьізшєщч■"
private const Greek     = "ΐΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡʹΣΤΥΦΧΨΩΪΫάέήίΰαβγδεζηθικλμνξοπρςστυφχψωϊϋόύώ■"
private const Arabic    = "ةءببتتاابةتثجحخدذرزسشصضطظعغثجحخ#ـفقكلمنهوىيثجحخيىعغففققكللممننﻻ■"
private const Hebrew    = "@ABCDEFGHIJKLMNOPQRSTUVWXYZ←½→↑#אבגדהוזחטיךכלםמןנסעףפץצקרשת₪‖¾÷■"

// A character set, as the region and the option of a page choose it.
private struct TeletextSet
{
    national:      string = ""     // What takes the place of `NationalCodes`, or nothing.
    letters:       string = ""     // The characters from code 0x40 on, when they are not Latin.
    isRightToLeft: bool            // The rows hold the characters as the eye meets them, from the left.
}

private func characterSet(region, option: u32)->TeletextSet
{
    switch region << 4 | option
    {
    case 0x01, 0x11, 0x21, 0x41: return {national: German}
    case 0x02, 0x12, 0x22:       return {national: Swedish}
    case 0x03, 0x13, 0x23:       return {national: Italian}
    case 0x04, 0x14, 0x24, 0x84: return {national: French}
    case 0x05, 0x25:             return {national: Spanish}
    case 0x06, 0x16, 0x46:       return {national: Czech}
    case 0x10:                   return {national: Polish}
    case 0x26, 0x66:             return {national: Turkish}
    case 0x35:                   return {national: Slovene}
    case 0x37:                   return {national: Romanian}
    case 0x42:                   return {national: Estonian}
    case 0x43:                   return {national: Baltic}
    case 0x40:                   return {letters: Serbian}
    case 0x44:                   return {letters: Russian}
    case 0x45:                   return {letters: Ukrainian}
    case 0x67:                   return {letters: Greek}
    case 0x87, 0xA7:             return {letters: Arabic, isRightToLeft: true}
    case 0xA5:                   return {letters: Hebrew, isRightToLeft: true}
    case 0x07, 0x15, 0x17, 0x27: return {}
    }

    // The options without a meaning.
    return region == 3 ? {} : {national: English}
}

// The supplementary set, from code 0x20 on. A space stands for a code without a character, and for the
// marks that go on a letter.
private const Supplementary =
    " ¡¢£$¥#§¤‘“«←↑→↓°±²³×µ¶·÷’”»¼½¾¿                —¹®©™♪₠‰∝   ⅛⅜⅝⅞ΩÆĐªĦ ĲĿŁØŒºÞŦŊŉĸæđðħıĳŀłøœßþŧŋ■"

// The same for the regions that have pages in Arabic or Hebrew.
private const ArabicSupplementary =
    " عآأؤإئئچچچپپپژگ٠١٢٣٤٥٦٧٨٩غغﻻهههàABCDEFGHIJKLMNOPQRSTUVWXYZëêùîعéabcdefghijklmnopqrstuvwxyzâôûç "

// The letters that take each diacritical mark, by its code.
private const MarkedLetters = [
    {letters: "",                         marked: ""},
    {letters: "AEIOUaeiou",               marked: "ÀÈÌÒÙàèìòù"},
    {letters: "ACEILNORSUYZaceilnorsuyz", marked: "ÁĆÉÍĹŃÓŔŚÚÝŹáćéíĺńóŕśúýź"},
    {letters: "ACEGHIJOSUWYaceghijosuwy", marked: "ÂĈÊĜĤÎĴÔŜÛŴŶâĉêĝĥîĵôŝûŵŷ"},
    {letters: "AINOUainou",               marked: "ÃĨÑÕŨãĩñõũ"},
    {letters: "AEIOUaeiou",               marked: "ĀĒĪŌŪāēīōū"},
    {letters: "AGUagu",                   marked: "ĂĞŬăğŭ"},
    {letters: "CEGIZcegz",                marked: "ĊĖĠİŻċėġż"},
    {letters: "AEIOUYaeiouy",             marked: "ÄËÏÖÜŸäëïöüÿ"},
    {letters: "",                         marked: ""},
    {letters: "AUau",                     marked: "ÅŮåů"},
    {letters: "CGKLNRSTcgklnrst",         marked: "ÇĢĶĻŅŖŞŢçģķļņŗşţ"},
    {letters: "",                         marked: ""},
    {letters: "OUou",                     marked: "ŐŰőű"},
    {letters: "AEIUaeiu",                 marked: "ĄĘĮŲąęįų"},
    {letters: "CDELNRSTZcdelnrstz",       marked: "ČĎĚĽŇŘŠŤŽčďěľňřšťž"}]

// The text a page shows from a packet on.
struct TeletextShowing
{
    packet: u32     // Rank of the packet in the stream, whose time it has.
    text:   String
}

// One page that a descriptor names.
struct TeletextPage
{
    language: String
    magazine: u32     // From 0, which stands for 8, to 7.
    number:   u32     // Two hexadecimal digits.
    showings: Array!{TeletextShowing}

    private
    {
        rows:         [TeletextRows, TeletextColumns] u8     // With their parity bit.
        enhancements: Array!{u32}
        packet:       u32     // The one that holds the header.
        option:       u32     // The three control bits of the header that choose a national set.
        region:       u32
        hasRegion:    bool     // The page states its own.
        isBoxed:      bool     // Only what lies in a box is shown.
        isInhibited:  bool
    }
}

// Decodes the pages of one stream.
struct TeletextDecoder
{
    pages: Array!{TeletextPage}

    private
    {
        active:  [8] u32     // The page each magazine is sending, plus one, or zero.
        regions: [8] u32
        packet:  u32
    }
}

// Returns the four bits of a Hamming 8/4 byte, correcting one wrong bit, or 0xFF.
private func hamming8(value: u8)->u32
{
    const Codes = [0x15_u8, 0x02, 0x49, 0x5E, 0x64, 0x73, 0x38, 0x2F, 0xD0, 0xC7, 0x8C, 0x9B, 0xA1, 0xB6, 0xFD, 0xEA]
    for code, index in Codes where Math.countOnes(value ^ code) <= 1
    {
        return cast(u32, index)
    }

    return 0xFF
}

// Returns the eighteen bits of a Hamming 24/18 triplet, correcting one wrong bit, or `Swag.U32.Max`.
private func hamming24(bytes: [..] const u8)->u32
{
    var value    = cast(u32, bytes[0]) | cast(u32, bytes[1]) << 8 | cast(u32, bytes[2]) << 16
    var syndrome = 31_u32
    for place in 23_u32 where value >> place & 1
    {
        syndrome ^= place + 1
    }

    if not (Math.countOnes(value) & 1)
    {
        if syndrome > 23
        {
            return Swag.U32.Max
        }

        value ^= syndrome ? 1_u32 << (syndrome - 1) : 0
    }
    else if syndrome
    {
        return Swag.U32.Max
    }

    return value >> 2 & 1 | value >> 3 & 0xE | value >> 4 & 0x7F0 | value >> 5 & 0x3F800
}

// Returns the character at place `index` of `text`.
private func runeAt(text: string, index: u64)->rune
{
    var offset: u64
    for _ in index
    {
        offset += Utf8.decodeRune(text[offset to]).eat
    }

    return Utf8.decodeRune(text[offset to]).c
}

private func markedLetter(letter: u8, mark: u32)->rune
{
    let set = MarkedLetters[mark]
    for value, index in set.letters where value == letter
    {
        return runeAt(set.marked, index)
    }

    return cast(rune, letter)
}

// The left half of some Arabic letters at the end of a word. It adds nothing to the letter.
private const SeenTail = '\uFE73'
private const LamAlef  = 'ﻻ'

private func isRightToLeft(c: rune)->bool => c >= 0x590 and c < 0x700 and not (c >= '٠' and c <= '٩') or c == LamAlef or c == SeenTail

// Returns whether `c` belongs to a word or a number that is read from the left.
private func isLeftToRight(c: rune)->bool => Unicode.isLetter(c) and not isRightToLeft(c) or isNumeral(c)

private func isNumeral(c: rune)->bool => c >= '0' and c <= '9' or c >= '٠' and c <= '٩'

// Returns where the words and numbers that begin at `from` and are read from the left end.
private func leftToRightEnd(row: [..] const rune, from: u64)->u64
{
    const Separators = ".,:/-"
    const Units      = "%£$₪"
    var end      = from + 1
    var hasWords = not isNumeral(row[from])
    while end < row.count
    {
        var next = end
        while next < row.count and not isLeftToRight(row[next]) and not isRightToLeft(row[next])
        {
            next += 1
        }

        // Signs belong to the text on both sides of them, or to the number they divide.
        if next < row.count and isLeftToRight(row[next])
        {
            let isWord    = not isNumeral(row[next])
            let isDivided = next == end + 1 and Utf8.contains(Separators, row[end])
            if next == end or hasWords or isWord or isDivided
            {
                hasWords = hasWords or isWord
                end      = next + 1
                continue
            }
        }

        return isNumeral(row[end - 1]) and Utf8.contains(Units, row[end]) ? end + 1 : end
    }

    return end
}

private func mirrored(c: rune)->rune
{
    switch c
    {
    case '(': return ')'
    case ')': return '('
    case '<': return '>'
    case '>': return '<'
    default:  return c
    }
}

// Returns the text of a row of Arabic or Hebrew in the order it is read.
private func readingOrder(row: [..] const rune)->String
{
    var result:    #returntype
    var hasScript: bool
    for c in row
    {
        hasScript = hasScript or isRightToLeft(c)
    }

    var ends: [TeletextColumns] u64     // Of the text that begins at each place, or zero.
    var at:   u64
    while at < row.count
    {
        let isRun = isLeftToRight(row[at])
        let end   = not hasScript ? row.count : isRun ? leftToRightEnd(row, at) : at + 1
        ends[at] = end
        at       = end
    }

    for back in row.count where ends[row.count - 1 - back]
    {
        let start = row.count - 1 - back
        for c in row[start until ends[start]]
        {
            switch c
            {
            case SeenTail: continue
            case LamAlef:  result.append("لا")
            default:       result.append(ends[start] - start == 1 and hasScript ? mirrored(c) : c)
            }
        }
    }

    return result
}

private impl TeletextSet
{
    // Returns the character of a code from 0x20 to 0x7F.
    mtd const character(code: u8)->rune
    {
        if .letters.count
        {
            if code >= 0x40
            {
                return runeAt(.letters, code - 0x40)
            }

            // A few of the signs differ too.
            switch code
            {
            case '&' where .letters == Russian:   return 'ы'
            case '&' where .letters == Ukrainian: return 'ї'
            case '<' where .letters == Greek:     return '«'
            case '>' where .letters == Greek:     return '»'
            case '#' where .isRightToLeft:        return '£'
            }

            if .letters == Arabic
            {
                switch code
                {
                case '"':  return '”'
                case '&':  return SeenTail
                case '\'': return 'ي'
                case '(':  return ')'
                case ')':  return '('
                case '<':  return '>'
                case '>':  return '<'
                case ',':  return '،'
                case ';':  return '؛'
                case '?':  return '؟'
                }
            }
        }

        for value, index in NationalCodes where value == code and .national.count
        {
            return runeAt(.national, index)
        }

        return code == 0x7F ? '■' : cast(rune, code)
    }
}

private impl TeletextPage
{
    // Lays one row out. A zero stands for a place that is not shown. Returns whether it covers the next row.
    mtd const layRow(row: u64, cells: [..] rune, set: TeletextSet)->bool
    {
        const EndBox       = 0x0A_u8
        const StartBox     = 0x0B_u8
        const DoubleHeight = 0x0D_u8
        const DoubleSize   = 0x0F_u8
        const FirstMosaic  = 0x10_u8
        const LastMosaic   = 0x17_u8

        var isInside = not .isBoxed
        var isMosaic, isTall: bool
        for column in TeletextColumns
        {
            let stored   = .rows[row, column]
            let code     = Math.countOnes(stored) & 1 ? stored & 0x7F : 0x20_u8
            let isBlock  = isMosaic and code >= ' ' and (code < 0x40 or code >= 0x60)
            let isLetter = code >= ' ' and not isBlock
            cells[column] = not isInside ? 0_rune : isLetter ? set.character(code) : ' '_rune
            if code >= ' '
            {
                continue
            }

            isTall = isTall or code == DoubleHeight or code == DoubleSize
            if code == StartBox
            {
                isInside = true
            }
            else if code == EndBox
            {
                isInside = not .isBoxed
            }
            else if code < 8 or code >= FirstMosaic and code <= LastMosaic
            {
                isMosaic = code >= FirstMosaic
            }
        }

        return isTall
    }

    // Returns the text the page shows.
    mtd const compose()->String
    {
        const LastRow = TeletextRows - 1
        var result: #returntype
        if .isInhibited
        {
            return result
        }

        let set = characterSet(.region, .option)
        var isCovered: bool
        for row in 1_u64 to LastRow
        {
            var cells: [TeletextColumns] rune
            if isCovered
            {
                isCovered = false
                continue
            }

            isCovered = .layRow(row, cells, set)
            .enhanceRow(row, cells, set)

            // Codes that take a place without a character leave runs of spaces.
            var count: u64
            for cell in cells
            {
                let isSpace = not cell or cell == ' '
                if not isSpace or count and cells[count - 1] != ' '
                {
                    cells[count] = isSpace ? ' ' : cell
                    count        += 1
                }
            }

            var line: String
            if set.isRightToLeft
            {
                line = readingOrder(cells[until count])
            }
            else
            {
                for cell in cells[until count]
                {
                    line.append(cell)
                }
            }

            addCaptionLine(ref result, line.toString())
        }

        return result
    }

    // Puts the characters of the enhancement packets in place, clause 12.3.
    mtd const enhanceRow(row: u64, cells: [..] rune, set: TeletextSet)
    {
        const FirstRowAddress = 40_u32
        const SetPosition     = 4_u32
        const Symbol          = 15_u32
        const FirstMark       = 16_u32

        var current: u64
        for triplet in .enhancements
        {
            let address = triplet & 63
            let mode    = triplet >> 6 & 31
            let data    = cast(u8, triplet >> 11)
            if address >= FirstRowAddress
            {
                if mode == SetPosition
                {
                    // The first address of this group is that of the last row.
                    current = address == FirstRowAddress ? TeletextRows - 1 : address - FirstRowAddress
                }

                continue
            }

            if current != row or not cells[address] or data < 0x20
            {
                continue
            }

            if mode == Symbol
            {
                let hasArabic = .region == 8 or .region == 10
                cells[address] = runeAt(hasArabic ? ArabicSupplementary : Supplementary, data - 0x20)
            }
            else if mode >= FirstMark
            {
                // The mark without a code makes an at sign of the asterisk.
                cells[address] = mode == FirstMark and data == '*' ? '@' :
                                 mode == FirstMark and set.letters.count ? set.character(data) : markedLetter(data, mode - FirstMark)
            }
        }
    }

    // Keeps what the page shows, once all of it was sent.
    mtd close()
    {
        var text   = .compose()
        let isSame = .showings.isEmpty() ? text.isEmpty() : .showings.back().text == text
        if not isSame
        {
            .showings.add({.packet, #move text})
        }
    }
}

impl TeletextDecoder
{
    // Reads the descriptor of the stream, and returns whether it names a page of subtitles.
    mtd open(descriptor: [..] const u8)->bool
        where ends .pages
        where .pages apart from descriptor
    {
        const Subtitles        = 2_u8
        const SubtitlesForDeaf = 5_u8
        for index in descriptor.count / PageBytes
        {
            let entry = descriptor[index * PageBytes until (index + 1) * PageBytes]
            let kind  = entry[3] >> 3
            if kind != Subtitles and kind != SubtitlesForDeaf
            {
                continue
            }

            var page: TeletextPage
            page.language = Text.decode(entry[until 3], .Windows1252)
            page.magazine = entry[3] & 7
            page.number   = entry[4]
            .pages.add(#move page)
        }

        return not .pages.isEmpty()
    }

    // Reads packet `packet` of the stream, without its header.
    mtd accept(bytes: [..] const u8, packet: u32)
        where ends .pages
    {
        const Lines          = 0x02_u8
        const SubtitleLines  = 0x03_u8
        const FirstDataBlock = 0x10_u8
        const LastDataBlock  = 0x1F_u8
        if not bytes.count or bytes[0] < FirstDataBlock or bytes[0] > LastDataBlock
        {
            return
        }

        .packet = packet
        var at = 1_u64
        while at + 2 <= bytes.count
        {
            let size = cast(u64, bytes[at + 1])
            if size > bytes.count - at - 2
            {
                break
            }

            if size == LineBytes and (bytes[at] == Lines or bytes[at] == SubtitleLines)
            {
                // Lines are stored in the order of the signal, which sends the lowest bit first.
                var line: [LineBytes - 2] u8
                for ref value, index in line
                {
                    deref value = Math.reverse(bytes[at + 4 + index])
                }

                .readLine(line)
            }

            at += 2 + size
        }
    }

    // Ends the pages in progress.
    mtd finish()
        where ends .pages
    {
        for magazine in 8_u32
        {
            .closePage(magazine)
        }
    }

    private mtd closePage(magazine: u32)
    {
        if .active[magazine]
        {
            .pages[.active[magazine] - 1].close()
            .active[magazine] = 0
        }
    }

    private mtd readLine(line: [..] const u8)
    {
        let low  = hamming8(line[0])
        let high = hamming8(line[1])
        if low > 15 or high > 15
        {
            return
        }

        let magazine = low & 7
        let row      = cast(u64, low >> 3 | high << 1)
        let data     = line[2 to]
        if not row
        {
            .openPage(magazine, data)
            return
        }

        if row == 29
        {
            .regions[magazine] = readRegion(data, .regions[magazine])
            return
        }

        if not .active[magazine]
        {
            return
        }

        let page = ref .pages[.active[magazine] - 1]
        if row < TeletextRows
        {
            for value, column in data
            {
                page.rows[row, column] = value
            }
        }
        else if row == 26
        {
            const Triplets = 13_u64
            const Ending   = 0x7FF_u32
            for index in Triplets
            {
                let triplet = hamming24(data[1 + index * 3 until 4 + index * 3])
                if triplet == Swag.U32.Max or triplet & 0x7FF == Ending
                {
                    continue
                }

                page.enhancements.add(triplet)
            }
        }
        else if row == 28
        {
            page.region    = readRegion(data, page.region)
            page.hasRegion = true
        }
    }

    // Returns the region that packet X/28 or M/29 gives to the character set, or `current` when it gives none.
    private func readRegion(data: [..] const u8, current: u32)->u32
    {
        let designation = hamming8(data[0])
        let triplet     = hamming24(data[1 until 4])
        let isStated    = (designation == 0 or designation == 4) and triplet != Swag.U32.Max
        return isStated ? triplet >> 10 & 15 : current
    }

    // Reads the header of a page, which ends the one before it.
    private mtd openPage(magazine: u32, data: [..] const u8)
    {
        const ControlBytes = 8_u64
        var controls: [ControlBytes] u32
        for ref value, index in controls
        {
            deref value = hamming8(data[index])
            if deref value > 15
            {
                return
            }
        }

        // The magazines of a serial service follow each other.
        if controls[7] & 1
        {
            .finish()
        }

        .closePage(magazine)
        let number = controls[0] | controls[1] << 4
        for ref page, index in .pages where page.magazine == magazine and page.number == number
        {
            .active[magazine] = cast(u32, index) + 1
            page.packet       = .packet
            page.enhancements.clear()
            if controls[3] & 8
            {
                var blank: [TeletextRows, TeletextColumns] u8
                page.rows      = blank
                page.hasRegion = false
            }

            if not page.hasRegion
            {
                page.region = .regions[magazine]
            }

            // The option is sent with its highest bit first.
            page.option      = controls[7] >> 3 & 1 | controls[7] >> 1 & 2 | controls[7] << 1 & 4
            page.isBoxed     = controls[5] & 0xC != 0
            page.isInhibited = controls[6] & 8 != 0
            break
        }
    }
}
