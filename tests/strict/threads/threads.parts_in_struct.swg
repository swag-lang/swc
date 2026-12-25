#global #[Swag.StrictSafety]
#global private

// A turn groups the parts that it has of several slices in a value, and gives it to a function.

struct Rows
{
    #[Swag.View]
    pixels: [..] u8
    #[Swag.View]
    mask: [..] u8
    last: s32
}

func draw(rows: *const Rows, last: s32)
{
    rows.pixels[cast(u64, rows.last - last)] = 1
    rows.mask[0] = 2
}

func givesTheSamePart(pixels, mask: [..] u8)
{
    let colors = Swag.partsOf(pixels, 64)
    let masks  = Swag.partsOf(mask, 16)
    parallel for |const colors, const masks| index in colors.count()
    {
        let rows = Rows{pixels: colors[index], mask: masks[0], last: 0}
        draw(ref rows, 0)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheNextPart(pixels, mask: [..] u8)
{
    let colors = Swag.partsOf(pixels, 64)
    let masks  = Swag.partsOf(mask, 16)
    parallel for |const colors, const masks| index in colors.count() - 1
    {
        masks[index][0] = 1
        let rows = Rows{pixels: colors[index], mask: masks[index + 1], last: 0}
        draw(ref rows, 0)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesPartsOfTheSameSlice(pixels: [..] u8)
{
    let colors = Swag.partsOf(pixels, 64)
    let masks  = Swag.partsOf(pixels, 16)
    parallel for |const colors, const masks| index in colors.count()
    {
        let rows = Rows{pixels: colors[index], mask: masks[index], last: 0}
        draw(ref rows, 0)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheWholeSlice(pixels, mask: [..] u8)
{
    let colors = Swag.partsOf(pixels, 64)
    parallel for |const colors, mask| index in colors.count()
    {
        let rows = Rows{pixels: colors[index], mask: mask, last: 0}
        draw(ref rows, 0)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesPartsFromBothEnds(pixels: [..] u8, last: s32)
{
    let colors = Swag.partsOf(pixels, 64)
    parallel for |const colors, last| index in colors.count()
    {
        let rows = Rows{pixels: colors[index], mask: colors.fromEnd(index), last: last}
        draw(ref rows, last)     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. Each turn has its part of each slice, and a number that goes with them.
func givesItsParts(pixels, mask: [..] u8, last: s32)
{
    let colors = Swag.partsOf(pixels, 64)
    let masks  = Swag.partsOf(mask, 16)
    parallel for |const colors, const masks, last| index in colors.count()
    {
        let bottom = last - cast(s32, index) * 16
        let rows   = Rows{pixels: colors[index], mask: masks[index], last: bottom}
        draw(ref rows, bottom)
    }
}

// Right. A plane that is not there has no part.
func givesAnEmptyPart(pixels, mask: [..] u8, last: s32)
{
    let colors = Swag.partsOf(pixels, 64)
    let masks  = Swag.partsOf(mask, 16)
    parallel for |const colors, const masks, last| index in colors.count()
    {
        var rows = Rows{pixels: colors[index], mask: [], last: last}
        if masks.count()
        {
            rows.mask = masks[index]
        }

        draw(ref rows, last)
    }
}
