#global private
#global #[Swag.StrictSafety]

using Core

internal func autoBinaryGridFixture(width, height: u32)
{
    var left, right, native, target: [263] u32
    for i in left.count
    {
        left[i]  = cast(u32, i) * 31 + 17
        right[i] = cast(u32, i) * 23 + 43
        native[i] = 0xDEAD_BEEF
        target[i] = native[i]
    }

    let domain = Swag.grid2(width, height)
    parallel for #cpu |ref native, const right, const left| cell in domain
    {
        let a = left[cell.wrappedIndex(-1, 1)]
        let b = right[cell.mirroredIndex(1, 0)]
        native[cell.index] = a ^ b
    }

    parallel for |ref target, const right, const left| cell in domain
    {
        let a = left[cell.wrappedIndex(-1, 1)]
        let b = right[cell.mirroredIndex(1, 0)]
        target[cell.index] = a ^ b
    }

    Swag.require(Slice.equals(target, native))
}
