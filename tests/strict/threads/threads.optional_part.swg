#global #[Swag.StrictSafety]
#global private

// A turn gives a function a structure with its parts. A plane that is not there has no part, and the structure leads nowhere for it.

struct State
{
    value: u8
}

struct Planes
{
    #[Swag.View]
    pixels: [..] u8
    #[Swag.View]
    mask:  [..] u8
    first: u64
}

struct Work
{
    #[Swag.View]
    state: *const State
    rows:  u64
}

struct Tally
{
    #[Swag.View]
    state: *State
    rows:  u64
}

impl Work
{
    mtd const draw(planes: *const Planes)
    {
        planes.pixels[0] = .state.value
        if planes.mask.count
        {
            planes.mask[0] = 1
        }
    }
}

impl Tally
{
    mtd const draw(planes: *const Planes)
    {
        planes.pixels[0] = 1
        .state.value     += 1
    }
}

func givesTheWholeMask(work: *const Work, pixels, mask: [..] u8)
{
    let rows = Swag.partsOf(pixels, 8)
    parallel for |const work, const rows, mask| index in rows.count()
    {
        let own = Planes{pixels: rows[index], mask: mask.count ? mask : [], first: index}
        work.draw(ref own)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheNextPart(work: *const Work, pixels, mask: [..] u8)
{
    let rows  = Swag.partsOf(pixels, 8)
    let masks = Swag.partsOf(mask, 8)
    parallel for |const work, const rows, const masks| index in rows.count()
    {
        let own = Planes{pixels: rows[index], mask: index + 1 < masks.count() ? masks[index + 1] : masks[index], first: index}
        work.draw(ref own)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheState(tally: *const Tally, pixels: [..] u8)
{
    let rows = Swag.partsOf(pixels, 8)
    parallel for |const tally, const rows| index in rows.count()
    {
        let own = Planes{pixels: rows[index], mask: [], first: index}
        tally.draw(ref own)     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. The mask can be empty.
func givesAPartOfEach(work: *const Work, pixels, mask: [..] u8)
{
    let rows  = Swag.partsOf(pixels, 8)
    let masks = Swag.partsOf(mask, 8)
    parallel for |const work, const rows, const masks| index in rows.count()
    {
        let own = Planes{pixels: rows[index], mask: masks.count() ? masks[index] : [], first: index * work.rows}
        work.draw(ref own)
    }
}
