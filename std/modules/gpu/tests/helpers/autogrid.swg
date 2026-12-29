#global #[Swag.StrictSafety]

using Core

func autoGridFixture(width, height: u32, mask: u32)
{
    var source, native, target: [263] u32
    let bits = mask
    for i in source.count
    {
        source[i] = cast(u32, i) * 11 + 3
        native[i] = 0xDEAD_BEEF
        target[i] = 0xDEAD_BEEF
    }

    let domain = Swag.grid2(width, height)
    parallel for #cpu |ref native, const source, bits| cell in domain
    {
        let left = source[cell.wrappedIndex(-1, 0)]
        let below = source[cell.mirroredIndex(0, 1)]
        native[cell.index] = (left ^ bits) | (below & bits)
    }

    parallel for |ref target, const source, bits| cell in domain
    {
        let left = source[cell.wrappedIndex(-1, 0)]
        let below = source[cell.mirroredIndex(0, 1)]
        target[cell.index] = (left ^ bits) | (below & bits)
    }

    Swag.require(Slice.equals(target, native))
}
