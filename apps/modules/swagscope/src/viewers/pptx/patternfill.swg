#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Pptx

using Core, Pixel

// The preset patterns as eight rows of eight dots; a set bit takes the foreground color.
private struct PatternPreset
{
    name: string
    rows: u64     // The first row is the most significant byte and its first dot the most significant bit.
}

private const PatternPresets: [?] PatternPreset = [
    {"pct5",       0x8000_0000_0800_0000},
    {"pct10",      0x8000_0800_8000_0800},
    {"pct20",      0x8800_2200_8800_2200},
    {"pct25",      0x8822_8822_8822_8822},
    {"pct30",      0xAA44_AA11_AA44_AA11},
    {"pct40",      0xAA55_AA51_AA55_AA15},
    {"pct50",      0xAA55_AA55_AA55_AA55},
    {"pct60",      0x77AA_DDAA_77AA_DDAA},
    {"pct70",      0x77DD_77DD_77DD_77DD},
    {"pct75",      0x77FF_DDFF_77FF_DDFF},
    {"pct80",      0x7FFF_F7FF_7FFF_F7FF},
    {"pct90",      0xFFFF_FFF7_FFFF_FF7F},
    {"horz",       0xFF00_0000_0000_0000},
    {"vert",       0x8080_8080_8080_8080},
    {"ltHorz",     0xFF00_0000_FF00_0000},
    {"ltVert",     0x8888_8888_8888_8888},
    {"dkHorz",     0xFFFF_0000_FFFF_0000},
    {"dkVert",     0xCCCC_CCCC_CCCC_CCCC},
    {"narHorz",    0xFF00_FF00_FF00_FF00},
    {"narVert",    0xAAAA_AAAA_AAAA_AAAA},
    {"dashHorz",   0xF000_0000_0F00_0000},
    {"dashVert",   0x8080_8080_0808_0808},
    {"cross",      0xFF80_8080_8080_8080},
    {"dnDiag",     0x8040_2010_0804_0201},
    {"upDiag",     0x0102_0408_1020_4080},
    {"ltDnDiag",   0x8844_2211_8844_2211},
    {"ltUpDiag",   0x1122_4488_1122_4488},
    {"dkDnDiag",   0xCC66_3399_CC66_3399},
    {"dkUpDiag",   0x3366_CC99_3366_CC99},
    {"wdDnDiag",   0xC1E0_7038_1C0E_0783},
    {"wdUpDiag",   0xC183_070E_1C38_70E0},
    {"dashDnDiag", 0x0000_8844_2211_0000},
    {"dashUpDiag", 0x0000_1122_4488_0000},
    {"diagCross",  0x8142_2418_1824_4281},
    {"smCheck",    0x9966_6699_9966_6699},
    {"lgCheck",    0xF0F0_F0F0_0F0F_0F0F},
    {"smGrid",     0xFF88_8888_FF88_8888},
    {"lgGrid",     0xFF80_8080_8080_8080},
    {"dotGrid",    0xAA00_8000_8000_8000},
    {"smConfetti", 0x8008_4002_1001_2004},
    {"lgConfetti", 0xB130_031B_D8C0_0C8D},
    {"horzBrick",  0xFF80_8080_FF08_0808},
    {"diagBrick",  0x0102_0408_1824_4281},
    {"solidDmnd",  0x1038_7CFE_7C38_1000},
    {"openDmnd",   0x8244_2810_2844_8201},
    {"dotDmnd",    0x8000_2200_0800_2200},
    {"plaid",      0xAA55_AA55_F0F0_F0F0},
    {"sphere",     0x7789_8F8F_7798_F8F8},
    {"weave",      0x8854_2245_8814_2251},
    {"divot",      0x0010_0810_0080_0180},
    {"shingle",    0x0384_4830_0C02_0101},
    {"wave",       0x0018_25C0_0018_25C0},
    {"trellis",    0xFF66_FF99_FF66_FF99},
    {"zigZag",     0x8142_2418_8142_2418}]

// A pattern dot is one pixel of a 96 dpi slide. The tile repeats the pattern, so that a slide needs few copies.
const PatternTileSize = 64_u32

private const PatternDotPixels = 2_u32

// Draws a `pattFill` element as a seamless PNG tile of `PatternTileSize` slide pixels. The result is empty when the
// element names no known preset.
func drawingPatternTile(source: string, theme: *const SlideTheme, placeholder: string = "")->Array!{u8}
{
    var result:     #returntype
    var scan               = Package.Scanner.create(source)
    var token:      Package.Token
    var rows               = 0_u64
    var known              = false
    var colorStart         = 0_u64
    var foreground: String = "000000"
    var background: String = "FFFFFF"
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("pattFill")
        {
            for ref preset in PatternPresets where token.attribute("prst") == preset.name
            {
                rows  = preset.rows
                known = true
            }
        }
        else if token.kind == .Start and (token.isElement("fgClr") or token.isElement("bgClr"))
        {
            colorStart = scan.offset
        }
        else if token.kind == .End and (token.isElement("fgClr") or token.isElement("bgClr"))
        {
            let color = theme.transformedColor(source[colorStart until scan.offset], linearTintShade: true, placeholder: placeholder)
            if not color.isEmpty()
            {
                deref (token.isElement("fgClr") ? ref foreground : ref background) = color
            }
        }
    }

    if not known
    {
        return result
    }

    let front  = Color.fromArgb(0xFF000000 | (catch StrConv.toU32(Format.toString("0x%", foreground)) orelse 0))
    let back   = Color.fromArgb(0xFF000000 | (catch StrConv.toU32(Format.toString("0x%", background)) orelse 0xFFFFFF))
    let side   = PatternTileSize * PatternDotPixels
    var image  = Image.create(cast(s32, side), cast(s32, side), .RGBA8)
    let pixels = image.pixels.toSlice()
    for y in side
    {
        for x in side
        {
            let bit    = 63 - ((y / PatternDotPixels % 8) * 8 + x / PatternDotPixels % 8)
            let color  = (rows >> bit) & 1 ? front : back
            let offset = cast(u64, y * side + x) * 4
            pixels[offset]     = color.r
            pixels[offset + 1] = color.g
            pixels[offset + 2] = color.b
            pixels[offset + 3] = 255
        }
    }

    return catch Png.encodeToBytes(image) orelse {}
}
