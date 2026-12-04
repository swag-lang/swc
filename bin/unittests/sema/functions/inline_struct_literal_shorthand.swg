#global private

// An inlined body replaces a parameter named like a field; the brace shorthand must still
// land in that field and leave the following values positional.
struct InlineShorthandImage
{
    pixels: const [..] u8
    width:  u8
    rows:   u8
}

struct InlineShorthandPoint { x, y: s32 }

#[Swag.Inline]
func inlineShorthandImage(metrics, pixels: const [..] u8)->InlineShorthandImage => {pixels, metrics[1], metrics[0]}

#[Swag.Inline]
func inlineShorthandSwap(y, x: s32)->InlineShorthandPoint => {y, x}

#test
{
    let metrics: [2] u8 = [3, 4]
    let pixels: [1] u8  = [9]
    let image           = inlineShorthandImage(metrics, pixels)
    Swag.require(image.width == 4 and image.rows == 3 and image.pixels[0] == 9)

    let point = inlineShorthandSwap(1, 2)
    Swag.require(point.x == 2 and point.y == 1)
}
