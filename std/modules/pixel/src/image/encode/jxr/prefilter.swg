//! Forward overlap lifting, corresponding to the inverse filters in ITU-T T.832.
#global #[Swag.StrictSafety]
#global namespace Jxr

using Swag, Core

#[Swag.Inline]
private func undoRotate(first, second: *s64)
{
    let b = deref second - ((deref first + 1) >> 1)
    deref first  += (b + 1) >> 1
    deref second = b
}

#[Swag.Inline]
private func undoScale(first, second: *s64)
{
    let value = deref first
    let diff  = deref second - ((value * 3) >> 4) - (value >> 7) + (value >> 10)
    let sum   = value - ((diff * 3) >> 3)
    let b     = (sum >> 1) - diff
    deref first  = sum - b
    deref second = b
}

#[Swag.Inline]
private func undoFinish(values: *[16]s64, i, j, k, l: u64)
{
    let x = (deref values)[i] + (deref values)[l]
    let y = (deref values)[j] - (deref values)[k]
    let d = (deref values)[k] + (y >> 1)
    let c = ((x - y) >> 1) - (deref values)[l]
    (deref values)[i] = x - ((d * 3 + 4) >> 3)
    (deref values)[j] = y + c
    (deref values)[k] = c
    (deref values)[l] = d
}

#[Swag.Inline]
private func undoDiagonal(values: *[16]s64)
{
    let sum   = (deref values)[10] + (deref values)[15]
    let diff  = (deref values)[14] - (deref values)[11]
    let halfA = sum >> 1
    let halfB = diff >> 1
    var a     = (deref values)[10] - halfA
    var b     = (deref values)[11] + halfB
    a                  += (b * 3 + 4) >> 3
    b                  -= (a * 3 + 2) >> 2
    a                  += (b * 3 + 6) >> 3
    a                  += halfA
    b                  -= halfB
    (deref values)[10] = a
    (deref values)[11] = b
    (deref values)[14] = diff + b
    (deref values)[15] = sum - a
}

private func prefilterCenter(values: *[16]s64)
{
    undoFinish(values, 0, 3, 12, 15)
    undoFinish(values, 1, 2, 13, 14)
    undoFinish(values, 4, 7, 8, 11)
    undoFinish(values, 5, 6, 9, 10)
    undoScale(ref (deref values)[0], ref (deref values)[15])
    undoScale(ref (deref values)[1], ref (deref values)[14])
    undoScale(ref (deref values)[4], ref (deref values)[11])
    undoScale(ref (deref values)[5], ref (deref values)[10])
    undoDiagonal(values)
    undoRotate(ref (deref values)[13], ref (deref values)[12])
    undoRotate(ref (deref values)[9], ref (deref values)[8])
    undoRotate(ref (deref values)[7], ref (deref values)[3])
    undoRotate(ref (deref values)[6], ref (deref values)[2])
    liftEven(values, 0, 3, 12, 15, 0)
    liftEven(values, 1, 2, 13, 14, 0)
    liftEven(values, 4, 7, 8, 11, 0)
    liftEven(values, 5, 6, 9, 10, 0)
}

#[Swag.Inline]
private func prefilterEdge(values: [..] s64, i, j, k: u64)
{
    var a = values[0] + values[k]
    var b = values[i] + values[j]
    var c = values[j] - ((b + 1) >> 1)
    var d = values[k] - ((a + 1) >> 1)
    undoRotate(ref c, ref d)
    c = -c
    d = -d
    a -= d
    b -= c
    d += a >> 1
    c += b >> 1
    a -= (d * 3 + 4) >> 3
    b -= (c * 3 + 4) >> 3
    undoScale(ref a, ref d)
    undoScale(ref b, ref c)
    c         += (b + 1) >> 1
    d         += (a + 1) >> 1
    values[0] = a - d
    values[i] = b - c
    values[j] = c
    values[k] = d
}

internal func prefilterRegion(values: [..] s64, width, height: u64)
{
    let lastRow = (height - 2) * width
    prefilterEdge(values, 1, width, width + 1)
    prefilterEdge(values[width - 2 to], 1, width, width + 1)
    prefilterEdge(values[lastRow to], 1, width, width + 1)
    prefilterEdge(values[lastRow + width - 2 to], 1, width, width + 1)

    let across = width / 4 - 1
    for y in height / 4 - 1
    {
        let row = values[(y * 4 + 2) * width to]
        for x in across
        {
            let start = row[x * 4 + 2 to]
            var group: [16]s64
            for blockRow in 4_u32
            {
                Slice.copy(group[blockRow * 4 until blockRow * 4 + 4], start[blockRow * width until blockRow * width + 4])
            }

            prefilterCenter(ref group)
            for blockRow in 4_u32
            {
                Slice.copy(start[blockRow * width until blockRow * width + 4], group[blockRow * 4 until blockRow * 4 + 4])
            }
        }

        prefilterEdge(row, width, 2 * width, 3 * width)
        prefilterEdge(row[1 to], width, 2 * width, 3 * width)
        prefilterEdge(row[width - 2 to], width, 2 * width, 3 * width)
        prefilterEdge(row[width - 1 to], width, 2 * width, 3 * width)
    }

    for x in across
    {
        let top    = values[x * 4 + 2 to]
        let bottom = top[lastRow to]
        prefilterEdge(top, 1, 2, 3)
        prefilterEdge(top[width to], 1, 2, 3)
        prefilterEdge(bottom, 1, 2, 3)
        prefilterEdge(bottom[width to], 1, 2, 3)
    }
}
