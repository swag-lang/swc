//! Forward overlap lifting, corresponding to the inverse filters in ITU-T T.832.
#global namespace Jxr

using Swag, Core

#[Swag.Inline]
private func undoRotate(first, second: *s64)
{
    let b = second[] - ((first[] + 1) >> 1)
    first[]  += (b + 1) >> 1
    second[] = b
}

#[Swag.Inline]
private func undoScale(first, second: *s64)
{
    let value = first[]
    let diff  = second[] - ((value * 3) >> 4) - (value >> 7) + (value >> 10)
    let sum   = value - ((diff * 3) >> 3)
    let b     = (sum >> 1) - diff
    first[]  = sum - b
    second[] = b
}

#[Swag.Inline]
private func undoFinish(values: *[16]s64, i, j, k, l: u64)
{
    let x = values[][i] + values[][l]
    let y = values[][j] - values[][k]
    let d = values[][k] + (y >> 1)
    let c = ((x - y) >> 1) - values[][l]
    values[][i] = x - ((d * 3 + 4) >> 3)
    values[][j] = y + c
    values[][k] = c
    values[][l] = d
}

#[Swag.Inline]
private func undoDiagonal(values: *[16]s64)
{
    let sum   = values[][10] + values[][15]
    let diff  = values[][14] - values[][11]
    let halfA = sum >> 1
    let halfB = diff >> 1
    var a     = values[][10] - halfA
    var b     = values[][11] + halfB
    a            += (b * 3 + 4) >> 3
    b            -= (a * 3 + 2) >> 2
    a            += (b * 3 + 6) >> 3
    a            += halfA
    b            -= halfB
    values[][10] = a
    values[][11] = b
    values[][14] = diff + b
    values[][15] = sum - a
}

private func prefilterCenter(values: *[16]s64)
{
    undoFinish(values, 0, 3, 12, 15)
    undoFinish(values, 1, 2, 13, 14)
    undoFinish(values, 4, 7, 8, 11)
    undoFinish(values, 5, 6, 9, 10)
    undoScale(&values[][0], &values[][15])
    undoScale(&values[][1], &values[][14])
    undoScale(&values[][4], &values[][11])
    undoScale(&values[][5], &values[][10])
    undoDiagonal(values)
    undoRotate(&values[][13], &values[][12])
    undoRotate(&values[][9], &values[][8])
    undoRotate(&values[][7], &values[][3])
    undoRotate(&values[][6], &values[][2])
    liftEven(values, 0, 3, 12, 15, 0)
    liftEven(values, 1, 2, 13, 14, 0)
    liftEven(values, 4, 7, 8, 11, 0)
    liftEven(values, 5, 6, 9, 10, 0)
}

#[Swag.Inline]
private func prefilterEdge(values: [*]s64, i, j, k: u64)
{
    var a = values[0] + values[k]
    var b = values[i] + values[j]
    var c = values[j] - ((b + 1) >> 1)
    var d = values[k] - ((a + 1) >> 1)
    undoRotate(&c, &d)
    c = -c
    d = -d
    a -= d
    b -= c
    d += a >> 1
    c += b >> 1
    a -= (d * 3 + 4) >> 3
    b -= (c * 3 + 4) >> 3
    undoScale(&a, &d)
    undoScale(&b, &c)
    c         += (b + 1) >> 1
    d         += (a + 1) >> 1
    values[0] = a - d
    values[i] = b - c
    values[j] = c
    values[k] = d
}

internal func prefilterRegion(values: [*]s64, width, height: u64)
{
    let lastRow = (height - 2) * width
    prefilterEdge(values, 1, width, width + 1)
    prefilterEdge(values + width - 2, 1, width, width + 1)
    prefilterEdge(values + lastRow, 1, width, width + 1)
    prefilterEdge(values + lastRow + width - 2, 1, width, width + 1)

    let across = width / 4 - 1
    for y in height / 4 - 1
    {
        let row = values + (y * 4 + 2) * width
        for x in across
        {
            let start = row + x * 4 + 2
            var group: [16]s64
            for blockRow in 4
            {
                Memory.copy(group.buffer + blockRow * 4, start + blockRow * width, 4 * #sizeof(s64))
            }

            prefilterCenter(&group)
            for blockRow in 4
            {
                Memory.copy(start + blockRow * width, group.buffer + blockRow * 4, 4 * #sizeof(s64))
            }
        }

        prefilterEdge(row, width, 2 * width, 3 * width)
        prefilterEdge(row + 1, width, 2 * width, 3 * width)
        prefilterEdge(row + width - 2, width, 2 * width, 3 * width)
        prefilterEdge(row + width - 1, width, 2 * width, 3 * width)
    }

    for x in across
    {
        let top    = values + x * 4 + 2
        let bottom = top + lastRow
        prefilterEdge(top, 1, 2, 3)
        prefilterEdge(top + width, 1, 2, 3)
        prefilterEdge(bottom, 1, 2, 3)
        prefilterEdge(bottom + width, 1, 2, 3)
    }
}
