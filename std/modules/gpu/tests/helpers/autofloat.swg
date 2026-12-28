#global private
#global #[Swag.StrictFloat]

using Core

internal func autoFloatFixture(count: u64, binary: bool)
{
    var a, b, native, target: [71] f32
    let scale = cast #bit(f32, 0x3F80_0001_u32)
    for i in a.count
    {
        a[i]      = cast(f32, i) * 0.125
        b[i]      = 100 - cast(f32, i)
        native[i] = 81
        target[i] = 81
    }

    a[3] = scale
    b[3] = scale
    a[4] = 0
    b[4] = -1
    a[5] = cast #bit(f32, 1_u32)
    b[5] = 2
    let past = 3 + count
    if binary
    {
        parallel for #cpu |const a, const b, ref native| i in 3 until past { native[i] = a[i] * b[i] - a[i] }
        parallel for |const b, ref target, const a| i in 3 until past
        {
            let product = a[i] * b[i]
            target[i] = product - a[i]
        }
    }
    else
    {
        parallel for #cpu |const a, ref native, scale| i in 3 until past { native[i] = a[i] * scale - a[i] }
        parallel for |const a, ref target, scale| i in 3 until past { target[i] = a[i] * scale - a[i] }
    }

    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
}
