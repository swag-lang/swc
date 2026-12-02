//! Inverse overlap filters shared by the lowpass grid and the reconstructed pixels.
#global namespace Jxr

using Swag, Core

#[Swag.Inline]
private func rotateOverlap(first, second: *s64)
{
    let a = first[] - ((second[] + 1) >> 1)
    let b = second[] + ((a + 1) >> 1)
    first[]  = a
    second[] = b
}

#[Swag.Inline]
private func scaleOverlap(first, second: *s64)
{
    let sum   = first[] + second[]
    let diff  = (sum >> 1) - second[]
    let value = sum + ((diff * 3) >> 3)
    first[]  = value
    second[] = diff + ((value * 3) >> 4) + (value >> 7) - (value >> 10)
}

#[Swag.Inline]
private func finishOverlap(values: *[16]s64, i, j, k, l: u64)
{
    let y = values[][j] - values[][k]
    let x = values[][i] + ((values[][l] * 3 + 4) >> 3)
    let c = values[][l] - (y >> 1)
    let d = ((x - y) >> 1) - values[][k]
    values[][i] = x - d
    values[][j] = y + c
    values[][k] = c
    values[][l] = d
}

#[Swag.Inline]
private func diagonalOverlap(values: *[16]s64)
{
    let sum   = values[][15] + values[][10]
    let diff  = values[][14] - values[][11]
    let halfA = sum >> 1
    let halfB = diff >> 1
    var a     = values[][10] - halfA
    var b     = values[][11] + halfB
    a            -= (b * 3 + 6) >> 3
    b            += (a * 3 + 2) >> 2
    a            -= (b * 3 + 4) >> 3
    a            += halfA
    b            -= halfB
    values[][10] = a
    values[][11] = b
    values[][14] = diff + b
    values[][15] = sum - a
}

private func filterCenter(values: *[16]s64)
{
    liftEven(values, 0, 3, 12, 15, 0)
    liftEven(values, 1, 2, 13, 14, 0)
    liftEven(values, 4, 7, 8, 11, 0)
    liftEven(values, 5, 6, 9, 10, 0)
    rotateOverlap(&values[][13], &values[][12])
    rotateOverlap(&values[][9], &values[][8])
    rotateOverlap(&values[][7], &values[][3])
    rotateOverlap(&values[][6], &values[][2])
    diagonalOverlap(values)
    scaleOverlap(&values[][0], &values[][15])
    scaleOverlap(&values[][1], &values[][14])
    scaleOverlap(&values[][4], &values[][11])
    scaleOverlap(&values[][5], &values[][10])
    finishOverlap(values, 0, 3, 12, 15)
    finishOverlap(values, 1, 2, 13, 14)
    finishOverlap(values, 4, 7, 8, 11)
    finishOverlap(values, 5, 6, 9, 10)
}

#[Swag.Inline]
private func filterEdge(values: [*]s64, i, j, k: u64)
{
    var a = values[0] + values[k]
    var b = values[i] + values[j]
    var c = values[j] - ((b + 1) >> 1)
    var d = values[k] - ((a + 1) >> 1)
    scaleOverlap(&a, &d)
    scaleOverlap(&b, &c)
    a += (d * 3 + 4) >> 3
    b += (c * 3 + 4) >> 3
    d -= a >> 1
    c -= b >> 1
    a += d
    b += c
    d = -d
    c = -c
    rotateOverlap(&c, &d)
    d         += (a + 1) >> 1
    c         += (b + 1) >> 1
    values[0] = a - d
    values[i] = b - c
    values[j] = c
    values[k] = d
}

private func filterRegionRows(values: [*]s64, stride, width, first, last: u64)
{
    let across = width / 4 - 1
    for y in first until last
    {
        let row = values + (y * 4 + 2) * stride
        for x in across
        {
            let start = row + x * 4 + 2
            var group: [16]s64
            for yy in 4
            {
                for xx in 4
                {
                    group[yy * 4 + xx] = start[yy * stride + xx]
                }
            }

            filterCenter(&group)
            for yy in 4
            {
                for xx in 4
                {
                    start[yy * stride + xx] = group[yy * 4 + xx]
                }
            }
        }

        filterEdge(row, stride, 2 * stride, 3 * stride)
        filterEdge(row + 1, stride, 2 * stride, 3 * stride)
        filterEdge(row + width - 2, stride, 2 * stride, 3 * stride)
        filterEdge(row + width - 1, stride, 2 * stride, 3 * stride)
    }
}

private func filterRegionParallel(values: [*]s64, stride, width, rows, lanes: u64)
{
    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        let first = rows * lane / lanes
        let last  = rows * (lane + 1) / lanes
        jobs.spawn(func|values, stride, width, first, last|()
        {
            filterRegionRows(values, stride, width, first, last)
        })
    }

    filterRegionRows(values, stride, width, 0, rows / lanes)
}

private func filterRegion(values: [*]s64, stride, width, height: u64)
{
    // The four corners and the inner strips occupy disjoint windows.
    let rows  = height / 4 - 1
    let lanes = Math.min(rows, Math.min(cast(u64, Swag.workerCount()) + 1, 4_u64))
    if lanes >= 2 and width * height >= 1_000_000
    {
        filterRegionParallel(values, stride, width, rows, lanes)
    }
    else
    {
        filterRegionRows(values, stride, width, 0, rows)
    }

    let lastRow = (height - 2) * stride
    filterEdge(values, 1, stride, stride + 1)
    filterEdge(values + width - 2, 1, stride, stride + 1)
    filterEdge(values + lastRow, 1, stride, stride + 1)
    filterEdge(values + lastRow + width - 2, 1, stride, stride + 1)

    for x in width / 4 - 1
    {
        let top    = values + x * 4 + 2
        let bottom = top + (height - 2) * stride
        filterEdge(top, 1, 2, 3)
        filterEdge(top + stride, 1, 2, 3)
        filterEdge(bottom, 1, 2, 3)
        filterEdge(bottom + stride, 1, 2, 3)
    }
}

#[Swag.Inline]
private func(Forward: bool) filterPair(first, second: *s64)
{
    #static if Forward
    {
        let b = second[] - ((first[] + 2) >> 2)
        let a = first[] - ((b + 1) >> 1) - (b >> 5) - (b >> 9) - (b >> 13)
        first[]  = a
        second[] = b - ((a + 2) >> 2)
    }
    else
    {
        let b = second[] + ((first[] + 2) >> 2)
        let a = first[] + ((b + 1) >> 1) + (b >> 5) + (b >> 9) + (b >> 13)
        first[]  = a
        second[] = b + ((a + 2) >> 2)
    }
}

internal func(Forward: bool) filterNarrowRegion(values: [*]s64, stride, width, height: u64)
{
    let bottom      = values + (height - 1) * stride
    let edge        = width - 1
    let topLeft     = values[1]
    let topRight    = values[edge - 1]
    let bottomLeft  = bottom[1]
    let bottomRight = bottom[edge - 1]
    for y in height / 2 - 1
    {
        let row = values + (y * 2 + 1) * stride
        for x in width / 2 - 1
        {
            let at = x * 2 + 1
            var a  = row[at] + row[stride + at + 1]
            var b  = row[at + 1] + row[stride + at]
            var c  = row[stride + at] - ((b + 1) >> 1)
            var d  = row[stride + at + 1] - ((a + 1) >> 1)
            filterPair!{Forward}(&a, &b)
            d                    += (a + 1) >> 1
            c                    += (b + 1) >> 1
            row[at]              = a - d
            row[at + 1]          = b - c
            row[stride + at]     = c
            row[stride + at + 1] = d
        }

        filterPair!{Forward}(&row[0], &row[stride])
        filterPair!{Forward}(&row[edge], &row[stride + edge])
    }

    for x in width / 2 - 1
    {
        let at = x * 2 + 1
        filterPair!{Forward}(&values[at], &values[at + 1])
        filterPair!{Forward}(&bottom[at], &bottom[at + 1])
    }

    if width > 2
    {
        values[0]    += values[1] - topLeft
        values[edge] += values[edge - 1] - topRight
        bottom[0]    += bottom[1] - bottomLeft
        bottom[edge] += bottom[edge - 1] - bottomRight
    }
}

internal func(Narrow: bool) filterPlane(samples: [..]s64, stream: const *StreamHeader, blockWidth, blockHeight: u64)
{
    let width = stream.columns * blockWidth
    var top: u64
    for span in stream.tileHeights
    {
        var left: u64
        let height = stream.hardTiles ? span * blockHeight : stream.rows * blockHeight
        for across in stream.tileWidths
        {
            let tileWidth = stream.hardTiles ? across * blockWidth : width
            let tileData  = samples.buffer + top * width + left
            #static if Narrow
            {
                filterNarrowRegion!{false}(tileData, width, tileWidth, height)
            }
            else
            {
                filterRegion(tileData, width, tileWidth, height)
            }

            if not stream.hardTiles
            {
                return
            }

            left += tileWidth
        }

        top += height
    }
}
