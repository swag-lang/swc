#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

// Microsoft Windows single-byte mappings, as published by the Unicode Consortium.
// Unassigned bytes stay distinct from supported characters as U+FFFD.
private const Windows1250: [128] rune = [
    0x20AC, 0xFFFD, 0x201A, 0xFFFD, 0x201E, 0x2026, 0x2020, 0x2021,
    0xFFFD, 0x2030, 0x0160, 0x2039, 0x015A, 0x0164, 0x017D, 0x0179,
    0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0xFFFD, 0x2122, 0x0161, 0x203A, 0x015B, 0x0165, 0x017E, 0x017A,
    0x00A0, 0x02C7, 0x02D8, 0x0141, 0x00A4, 0x0104, 0x00A6, 0x00A7,
    0x00A8, 0x00A9, 0x015E, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x017B,
    0x00B0, 0x00B1, 0x02DB, 0x0142, 0x00B4, 0x00B5, 0x00B6, 0x00B7,
    0x00B8, 0x0105, 0x015F, 0x00BB, 0x013D, 0x02DD, 0x013E, 0x017C,
    0x0154, 0x00C1, 0x00C2, 0x0102, 0x00C4, 0x0139, 0x0106, 0x00C7,
    0x010C, 0x00C9, 0x0118, 0x00CB, 0x011A, 0x00CD, 0x00CE, 0x010E,
    0x0110, 0x0143, 0x0147, 0x00D3, 0x00D4, 0x0150, 0x00D6, 0x00D7,
    0x0158, 0x016E, 0x00DA, 0x0170, 0x00DC, 0x00DD, 0x0162, 0x00DF,
    0x0155, 0x00E1, 0x00E2, 0x0103, 0x00E4, 0x013A, 0x0107, 0x00E7,
    0x010D, 0x00E9, 0x0119, 0x00EB, 0x011B, 0x00ED, 0x00EE, 0x010F,
    0x0111, 0x0144, 0x0148, 0x00F3, 0x00F4, 0x0151, 0x00F6, 0x00F7,
    0x0159, 0x016F, 0x00FA, 0x0171, 0x00FC, 0x00FD, 0x0163, 0x02D9]

private const Windows1251: [128] rune = [
    0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021,
    0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
    0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0xFFFD, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
    0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7,
    0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407,
    0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7,
    0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
    0x0410, 0x0411, 0x0412, 0x0413, 0x0414, 0x0415, 0x0416, 0x0417,
    0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E, 0x041F,
    0x0420, 0x0421, 0x0422, 0x0423, 0x0424, 0x0425, 0x0426, 0x0427,
    0x0428, 0x0429, 0x042A, 0x042B, 0x042C, 0x042D, 0x042E, 0x042F,
    0x0430, 0x0431, 0x0432, 0x0433, 0x0434, 0x0435, 0x0436, 0x0437,
    0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F,
    0x0440, 0x0441, 0x0442, 0x0443, 0x0444, 0x0445, 0x0446, 0x0447,
    0x0448, 0x0449, 0x044A, 0x044B, 0x044C, 0x044D, 0x044E, 0x044F]

private const Windows1253: [128] rune = [
    0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0xFFFD, 0x2030, 0xFFFD, 0x2039, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
    0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0xFFFD, 0x2122, 0xFFFD, 0x203A, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD,
    0x00A0, 0x0385, 0x0386, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7,
    0x00A8, 0x00A9, 0xFFFD, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x2015,
    0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x0384, 0x00B5, 0x00B6, 0x00B7,
    0x0388, 0x0389, 0x038A, 0x00BB, 0x038C, 0x00BD, 0x038E, 0x038F,
    0x0390, 0x0391, 0x0392, 0x0393, 0x0394, 0x0395, 0x0396, 0x0397,
    0x0398, 0x0399, 0x039A, 0x039B, 0x039C, 0x039D, 0x039E, 0x039F,
    0x03A0, 0x03A1, 0xFFFD, 0x03A3, 0x03A4, 0x03A5, 0x03A6, 0x03A7,
    0x03A8, 0x03A9, 0x03AA, 0x03AB, 0x03AC, 0x03AD, 0x03AE, 0x03AF,
    0x03B0, 0x03B1, 0x03B2, 0x03B3, 0x03B4, 0x03B5, 0x03B6, 0x03B7,
    0x03B8, 0x03B9, 0x03BA, 0x03BB, 0x03BC, 0x03BD, 0x03BE, 0x03BF,
    0x03C0, 0x03C1, 0x03C2, 0x03C3, 0x03C4, 0x03C5, 0x03C6, 0x03C7,
    0x03C8, 0x03C9, 0x03CA, 0x03CB, 0x03CC, 0x03CD, 0x03CE, 0xFFFD]

// Little-endian UTF-16 units of the other pages, zero where a page leaves a byte unassigned: the upper half of each page
// of `SingleBytePages`, the 256 characters of the Symbol and Wingdings fonts, then one table per page of
// `DoubleBytePages` with a unit for each lead byte from 0x81 to 0xFE and each trail byte from 0x40 to 0xFE.
private const PackedPages = #include("../../../datas/codepages.bin")

private const SingleBytePages: [?] u32 = [437, 850, 852, 855, 857, 860, 861, 863, 865, 866, 874, 1254, 1255, 1256, 1257, 1258,
                                          10000, 10006, 10007, 10029, 10081]

// Shift JIS, GBK, Unified Hangul and Big5, as Windows extends them.
private const DoubleBytePages: [?] u32 = [932, 936, 949, 950]

private const SymbolUnits     = SingleBytePages.count * 128
private const DoubleByteUnits = SymbolUnits + 512
private const LeadBytes       = 0xFF - 0x81
private const TrailBytes      = 0xFF - 0x40

// The code page of a font whose bytes name glyphs of the Symbol font, and the one Scope gives to the Wingdings fonts.
const SymbolPage    = 42_u32
const WingdingsPage = 43_u32

private func packedRune(unit: u64)->rune
{
    let bytes = cast([..] const u8, PackedPages)
    return cast(rune, cast(u32, bytes[unit * 2]) | (cast(u32, bytes[unit * 2 + 1]) << 8))
}

private func pageIndex(pages: [..] const u32, page: u32)->u64
{
    for value, index in pages where value == page
    {
        return index
    }

    return Swag.U64.Max
}

// The character that a symbol font draws for `code`, or zero.
func symbolRune(code: u32, wingdings: bool)->rune => code < 256 ? packedRune(SymbolUnits + (wingdings ? 256 : 0) + code) : 0

// Turns the bytes of one or more RTF runs into text. A double-byte character can be split between runs, which is how
// writers escape it, so its first byte waits for the second.
struct Decoder
{
    lead:        u8
    leadPage:    u32
    unsupported: u32     // The first page met that has no table.
}

impl Decoder
{
    // Reports whether `value` opens a double-byte character of `page`.
    func isLead(value: u8, page: u32)->bool
    {
        switch page
        {
        case 932: return (value >= 0x81 and value <= 0x9F) or (value >= 0xE0 and value <= 0xFC)
        case 936, 949, 950: return value >= 0x81 and value <= 0xFE
        default:  return false
        }
    }

    // Writes a lead byte that never met its second byte as an unknown character.
    mtd flush(output: *String)
        where ends output.buffer
    {
        if .lead
        {
            .lead = 0
            output.append(cast(rune, 0xFFFD))
        }
    }

    mtd append(output: *String, bytes: [..] const u8, page: u32)
        where ends output.buffer
        where output.buffer apart from bytes
    {
        for byte in bytes
        {
            if .lead
            {
                let row  = pageIndex(DoubleBytePages, .leadPage)
                var unit = cast(rune, 0)
                if byte >= 0x40 and byte < 0xFF
                {
                    unit = packedRune(DoubleByteUnits + (row * LeadBytes + (.lead - 0x81)) * TrailBytes + (byte - 0x40))
                }

                .lead = 0
                output.append(unit ? unit : cast(rune, 0xFFFD))
                if unit or byte >= 0x40
                {
                    continue
                }
            }

            if isLead(byte, page)
            {
                .lead     = byte
                .leadPage = page
                continue
            }

            if byte >= 128 and not .unsupported and not supportedCodePage(page)
            {
                .unsupported = page
            }

            output.append(codePageRune(byte, page))
        }
    }
}

func supportedCodePage(page: u32)->bool
{
    return (page >= 1250 and page <= 1253) or
           page == SymbolPage or
           page == WingdingsPage or
           pageIndex(SingleBytePages, page) != Swag.U64.Max or
           pageIndex(DoubleBytePages, page) != Swag.U64.Max
}

// An ANSI/default font follows the document encoding. An explicit font code page takes priority.
func charsetCodePage(charset: s32)->u32
{
    switch charset
    {
    case 2:   return 42
    case 77:  return 10000
    case 78:  return 932
    case 128: return 932
    case 129: return 949
    case 130: return 1361
    case 134: return 936
    case 136: return 950
    case 161: return 1253
    case 162: return 1254
    case 163: return 1258
    case 177: return 1255
    case 178: return 1256
    case 186: return 1257
    case 204: return 1251
    case 222: return 874
    case 238: return 1250
    case 254: return 437
    case 255: return 437
    default:  return 0
    }
}

func codePageRune(value: u8, page: u32)->rune
{
    if page == SymbolPage or page == WingdingsPage
    {
        let glyph = symbolRune(value, page == WingdingsPage)
        return glyph ? glyph : value < 128 ? cast(rune, value) : 0xFFFD
    }

    if value < 128
    {
        return cast(rune, value)
    }

    let index = cast(u64, value - 128)
    switch page
    {
    case 1250: return Windows1250[index]
    case 1251: return Windows1251[index]
    case 1252: return Text.windows1252Rune(value)
    case 1253: return Windows1253[index]

    // Shift JIS keeps its half-width katakana in single bytes.
    case 932 where value >= 0xA1 and value <= 0xDF: return cast(rune, 0xFF61 + cast(u32, value - 0xA1))
    }

    let row = pageIndex(SingleBytePages, page)
    if row == Swag.U64.Max
    {
        return 0xFFFD
    }

    let unit = packedRune(row * 128 + index)
    return unit ? unit : 0xFFFD
}
