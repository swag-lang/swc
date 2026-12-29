#global private
#global #[Swag.StrictFloat]
#global #[Swag.StrictSafety]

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

internal func autoFloatGridFixture(width, height: u32)
{
    var input, native, target: [226] f32
    for i in input.count
    {
        input[i] = cast(f32, i) * 0.125 - 13
        native[i] = 81
        target[i] = 81
    }
    input[0] = cast #bit(f32, 0x8000_0000_u32)
    input[1] = cast #bit(f32, 1_u32)
    input[2] = cast #bit(f32, 0x3F80_0001_u32)
    let scale = cast #bit(f32, 0x3F80_0001_u32)
    let domain = Swag.grid2(width, height)
    let original = input
    parallel for #cpu |ref native, const input, scale| at in domain
    {
        let pair = input[at.clampedIndex(-1, 0)] + input[at.wrappedIndex(1, -1)]
        native[at.index] = pair * scale - input[at.mirroredIndex(0, 1)]
    }
    parallel for |ref target, const input, scale| at in domain
    {
        let pair = input[at.clampedIndex(-1, 0)] + input[at.wrappedIndex(1, -1)]
        target[at.index] = pair * scale - input[at.mirroredIndex(0, 1)]
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    Swag.require(Slice.equals(Slice.asBytes(input), Slice.asBytes(original)))
}

internal func autoFloatBinaryGridFixture(width, height: u32)
{
    var a, b, native, target: [226] f32
    for i in a.count
    {
        a[i]      = cast(f32, i) * 0.125 - 13
        b[i]      = 100 - cast(f32, i)
        native[i] = 81
        target[i] = 81
    }
    a[0] = cast #bit(f32, 0x8000_0000_u32)
    a[1] = cast #bit(f32, 1_u32)
    a[2] = cast #bit(f32, 0x3F80_0001_u32)
    b[0] = cast #bit(f32, 0x3F80_0001_u32)
    let grid = Swag.grid2(width, height)
    parallel for #cpu |ref native, const a, const b| at in grid
    {
        let pair = a[at.clampedIndex(-1, 0)] * b[at.wrappedIndex(1, -1)]
        native[at.index] = pair - a[at.mirroredIndex(0, 1)]
    }
    parallel for |const b, ref target, const a| at in grid
    {
        let pair = a[at.clampedIndex(-1, 0)] * b[at.wrappedIndex(1, -1)]
        target[at.index] = pair - a[at.mirroredIndex(0, 1)]
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
}

internal func autoFloatBorderFixture(binary: bool)
{
    var a, b, native, target: [226] f32
    for i in a.count
    {
        a[i]      = cast(f32, i) - 13
        b[i]      = cast(f32, i) + 1
        native[i] = 81
        target[i] = 81
    }
    a[0] = cast #bit(f32, 1_u32)
    let grid = Swag.grid2(17, 13)
    if binary
    {
        parallel for #cpu |ref native, const a, const b| at in grid
        {
            native[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) * at.sampleOr(b, 0, -1, 2.0_f32)
        }
        parallel for |const b, ref target, const a| at in grid
        {
            target[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) * at.sampleOr(b, 0, -1, 2.0_f32)
        }
    }
    else
    {
        parallel for #cpu |ref native, const a| at in grid { native[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) }
        parallel for |ref target, const a| at in grid { target[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) }
    }
    Swag.require(cast #bit(u32, target[0]) == 0x8000_0000_u32)
    Swag.require(cast #bit(u32, target[1]) == (binary ? 2_u32 : 1_u32))
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
}

internal func autoFloatVolumeFixture(width, height, depth: u32, binary: bool)
{
    var a, b, native, target: [321] f32
    let scale = cast #bit(f32, 0x3F80_0001_u32)
    for i in a.count
    {
        a[i]      = cast(f32, i) * 0.125
        b[i]      = 100 - cast(f32, i)
        native[i] = 81
        target[i] = 81
    }

    a[0] = scale
    b[0] = scale
    a[1] = 0
    b[1] = -1
    a[2] = cast #bit(f32, 1_u32)
    b[2] = 2
    let domain = Swag.grid3(width, height, depth)
    if binary
    {
        parallel for #cpu |const a, const b, ref native| v in domain { native[v.index] = a[v.index] * b[v.index] - a[v.index] }
        parallel for |const b, ref target, const a| v in domain
        {
            let product = a[v.index] * b[v.index]
            target[v.index] = product - a[v.index]
        }
    }
    else
    {
        parallel for #cpu |const a, ref native, scale| v in domain { native[v.index] = a[v.index] * scale - a[v.index] }
        parallel for |const a, ref target, scale| v in domain { target[v.index] = a[v.index] * scale - a[v.index] }
    }

    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
}
