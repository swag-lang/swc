#global #[Swag.Proven(.BoundCheck)]
#global using Core

using Pixel

func nnFont(font: maybe *Font)->*Font => unwrap font

// Returns the top edge of a glyph of height `size` set level with a line of `family` centered on `centerY`.
//
// Every glyph a widget sets beside a word centered that way goes through this: an icon, a check
// mark, a drop-down arrow. Centering them on the cell instead leaves them off the word by the
// difference between the middle of the line box and the middle of the capitals, which belongs to
// the face. See [[Pixel.Font.opticalOffset]]. A family without a regular face falls back to the
// plain center, which is all that can be said without metrics.
//
// A widget that centers its line on the capitals — a field, a cell, anything with a frame the
// reader sees — needs no offset at all: see [[Pixel.Font.opticalLineTop]] and center the glyph on
// the same point.
func opticalTop(family: maybe *const FontFamily, centerY, size: f32)->f32
{
    if not family
    {
        return centerY - size * 0.5
    }

    let font = family.getFont(.Regular)
    if not font
    {
        return centerY - size * 0.5
    }

    return font.opticalTop(centerY, size)
}

// Returns `color` at `share` of its own opacity: what a layer that is coming or going is drawn in.
func fadeColor(color: Color, share: f32)->Color => share >= 1 ? color : color.withAlpha(cast(u8, color.a * Math.saturate(share)))

func nnPixels(pixels: maybe [*] u8)->*const u8 => cast(*const u8, unwrap pixels)
