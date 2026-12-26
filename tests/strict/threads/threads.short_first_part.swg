#global #[Swag.StrictSafety]
#global private

// A first part with its own size changes no rule: an index has one part, and two splitters of the same slice share it.

func splitsItAtTwoPlaces(pixels: [..] u32)
{
    let rows    = Swag.partsOf(pixels, 4)
    let shifted = Swag.partsOf(pixels, 4, 1)
    parallel for |rows, shifted| index in rows.count()
    {
        rows[index][0]    = 1     // swc-expected-error {{strict_err_shared_write}}
        shifted[index][0] = 2     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheNextPart(pixels: [..] u32)
{
    let rows = Swag.partsOf(pixels, 4, 1)
    parallel for |rows| index in rows.count() - 1
    {
        rows[index][0]     = 1
        rows[index + 1][0] = 2     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheFirstPart(pixels: [..] u32)
{
    let rows = Swag.partsOf(pixels, 4, 1)
    parallel for |rows| index in rows.count()
    {
        discard index
        rows[0][0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func countsFromBothEnds(pixels: [..] u32)
{
    let rows = Swag.partsOf(pixels, 4, 1)
    parallel for |rows| index in rows.count()
    {
        rows[index][0]         = 1
        rows.fromEnd(index)[0] = 2     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. Each turn has the part of its index.
func writesItsPart(pixels: [..] u32, first: u64)
{
    let rows = Swag.partsOf(pixels, 4, first)
    parallel for |rows| index in rows.count()
    {
        for ref pixel in rows[index]
        {
            deref pixel = cast(u32, index)
        }
    }
}

// Right. The same rows of two planes, from the end.
func writesItsRows(pixels, mask: [..] u8, first: u64)
{
    let colors = Swag.partsOf(pixels, 64, first * 4)
    let masks  = Swag.partsOf(mask, 16, first)
    parallel for |colors, const masks| index in colors.count()
    {
        for ref pixel in colors.fromEnd(index)
        {
            deref pixel = 1
        }

        for ref value in masks.fromEnd(index)
        {
            deref value = 1
        }
    }
}
