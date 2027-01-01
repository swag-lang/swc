//! Inverse overlap filters shared by the lowpass grid and the reconstructed pixels.
#global #[Swag.StrictSafety]
#global namespace Jxr

using Swag, Core

#[Swag.Inline]
private func rotateOverlap(first, second: *s64)
{
    let a = deref first - ((deref second + 1) >> 1)
    let b = deref second + ((a + 1) >> 1)
    deref first  = a
    deref second = b
}

#[Swag.Inline]
private func scaleOverlap(first, second: *s64)
{
    let sum   = deref first + deref second
    let diff  = (sum >> 1) - deref second
    let value = sum + ((diff * 3) >> 3)
    deref first  = value
    deref second = diff + ((value * 3) >> 4) + (value >> 7) - (value >> 10)
}

#[Swag.Inline]
private func finishOverlap(values: *[16]s64, i, j, k, l: u64)
{
    let y = (deref values)[j] - (deref values)[k]
    let x = (deref values)[i] + (((deref values)[l] * 3 + 4) >> 3)
    let c = (deref values)[l] - (y >> 1)
    let d = ((x - y) >> 1) - (deref values)[k]
    (deref values)[i] = x - d
    (deref values)[j] = y + c
    (deref values)[k] = c
    (deref values)[l] = d
}

#[Swag.Inline]
private func diagonalOverlap(values: *[16]s64)
{
    let sum   = (deref values)[15] + (deref values)[10]
    let diff  = (deref values)[14] - (deref values)[11]
    let halfA = sum >> 1
    let halfB = diff >> 1
    var a     = (deref values)[10] - halfA
    var b     = (deref values)[11] + halfB
    a                  -= (b * 3 + 6) >> 3
    b                  += (a * 3 + 2) >> 2
    a                  -= (b * 3 + 4) >> 3
    a                  += halfA
    b                  -= halfB
    (deref values)[10] = a
    (deref values)[11] = b
    (deref values)[14] = diff + b
    (deref values)[15] = sum - a
}

private func filterCenter(values: *[16]s64)
{
    liftEven(values, 0, 3, 12, 15, 0)
    liftEven(values, 1, 2, 13, 14, 0)
    liftEven(values, 4, 7, 8, 11, 0)
    liftEven(values, 5, 6, 9, 10, 0)
    rotateOverlap(ref (deref values)[13], ref (deref values)[12])
    rotateOverlap(ref (deref values)[9], ref (deref values)[8])
    rotateOverlap(ref (deref values)[7], ref (deref values)[3])
    rotateOverlap(ref (deref values)[6], ref (deref values)[2])
    diagonalOverlap(values)
    scaleOverlap(ref (deref values)[0], ref (deref values)[15])
    scaleOverlap(ref (deref values)[1], ref (deref values)[14])
    scaleOverlap(ref (deref values)[4], ref (deref values)[11])
    scaleOverlap(ref (deref values)[5], ref (deref values)[10])
    finishOverlap(values, 0, 3, 12, 15)
    finishOverlap(values, 1, 2, 13, 14)
    finishOverlap(values, 4, 7, 8, 11)
    finishOverlap(values, 5, 6, 9, 10)
}

#[Swag.Inline]
private func filterEdge(values: [..] s64, i, j, k: u64)
{
    var a = values[0] + values[k]
    var b = values[i] + values[j]
    var c = values[j] - ((b + 1) >> 1)
    var d = values[k] - ((a + 1) >> 1)
    scaleOverlap(ref a, ref d)
    scaleOverlap(ref b, ref c)
    a += (d * 3 + 4) >> 3
    b += (c * 3 + 4) >> 3
    d -= a >> 1
    c -= b >> 1
    a += d
    b += c
    d = -d
    c = -c
    rotateOverlap(ref c, ref d)
    d         += (a + 1) >> 1
    c         += (b + 1) >> 1
    values[0] = a - d
    values[i] = b - c
    values[j] = c
    values[k] = d
}

// `values` starts with the first row of a strip.
private func filterRegionRows(values: [..] s64, stride, width, strips: u64)
{
    let across = width / 4 - 1
    for y in strips
    {
        let row = values[y * 4 * stride until y * 4 * stride + 3 * stride + width]
        for x in across
        {
            let start = row[x * 4 + 2 until x * 4 + 2 + 3 * stride + 4]
            var group: [16]s64
            for yy in 4_u32
            {
                Slice.storeAt(group, yy * 4, Slice.loadAt!{Math.Simd.S64x2}(start, yy * stride))
                Slice.storeAt(group, yy * 4 + 2, Slice.loadAt!{Math.Simd.S64x2}(start, yy * stride + 2))
            }

            filterCenter(ref group)
            for yy in 4_u32
            {
                Slice.storeAt(start, yy * stride, Slice.loadAt!{Math.Simd.S64x2}(group, yy * 4))
                Slice.storeAt(start, yy * stride + 2, Slice.loadAt!{Math.Simd.S64x2}(group, yy * 4 + 2))
            }
        }

        filterEdge(row, stride, 2 * stride, 3 * stride)
        filterEdge(row[1 to], stride, 2 * stride, 3 * stride)
        filterEdge(row[width - 2 to], stride, 2 * stride, 3 * stride)
        filterEdge(row[width - 1 to], stride, 2 * stride, 3 * stride)
    }
}

private func filterRegionParallel(values: [..] s64, stride, width, rows, lanes: u64)
    where lends values
{
    // The last strip ends with its last column.
    var parts = Swag.lanesOf(values[until (rows * 4 - 1) * stride + width], stride * 4, lanes)
    let mine  = parts.take()
    var jobs: Swag.TaskGroup
    for lane in 1 until parts.count()
    {
        let part   = parts.take()
        let strips = parts.firstRow(lane + 1) - parts.firstRow(lane)
        jobs.spawn(func|part, stride, width, strips|()
        {
            filterRegionRows(part, stride, width, strips)
        })
    }

    filterRegionRows(mine, stride, width, parts.firstRow(1))
}

private func filterRegion(values: [..] s64, stride, width, height: u64)
    where lends values
{
    // The four corners and the inner strips occupy disjoint windows.
    let rows  = height / 4 - 1
    let lanes = Math.min(rows, cast(u64, Swag.workerCount()) + 1, width * height / 250_000)
    if lanes >= 4 or (lanes >= 2 and width * height >= 1_000_000)
    {
        filterRegionParallel(values[2 * stride to], stride, width, rows, lanes)
    }
    else
    {
        filterRegionRows(values[2 * stride to], stride, width, rows)
    }

    let lastRow = (height - 2) * stride
    filterEdge(values, 1, stride, stride + 1)
    filterEdge(values[width - 2 to], 1, stride, stride + 1)
    filterEdge(values[lastRow to], 1, stride, stride + 1)
    filterEdge(values[lastRow + width - 2 to], 1, stride, stride + 1)

    for x in width / 4 - 1
    {
        let top    = values[x * 4 + 2 to]
        let bottom = top[(height - 2) * stride to]
        filterEdge(top, 1, 2, 3)
        filterEdge(top[stride to], 1, 2, 3)
        filterEdge(bottom, 1, 2, 3)
        filterEdge(bottom[stride to], 1, 2, 3)
    }
}

#[Swag.Inline]
private func filterPair!{Forward: bool}(first, second: *s64)
{
    #static if Forward
    {
        let b = deref second - ((deref first + 2) >> 2)
        let a = deref first - ((b + 1) >> 1) - (b >> 5) - (b >> 9) - (b >> 13)
        deref first  = a
        deref second = b - ((a + 2) >> 2)
    }
    else
    {
        let b = deref second + ((deref first + 2) >> 2)
        let a = deref first + ((b + 1) >> 1) + (b >> 5) + (b >> 9) + (b >> 13)
        deref first  = a
        deref second = b + ((a + 2) >> 2)
    }
}

internal func filterNarrowRegion!{Forward: bool}(values: [..] s64, stride, width, height: u64)
{
    let bottom      = values[(height - 1) * stride to]
    let edge        = width - 1
    let topLeft     = values[1]
    let topRight    = values[edge - 1]
    let bottomLeft  = bottom[1]
    let bottomRight = bottom[edge - 1]
    for y in height / 2 - 1
    {
        let row = values[(y * 2 + 1) * stride until (y * 2 + 2) * stride + width]
        for x in width / 2 - 1
        {
            let at = x * 2 + 1
            var a  = row[at] + row[stride + at + 1]
            var b  = row[at + 1] + row[stride + at]
            var c  = row[stride + at] - ((b + 1) >> 1)
            var d  = row[stride + at + 1] - ((a + 1) >> 1)
            filterPair!{Forward}(ref a, ref b)
            d                    += (a + 1) >> 1
            c                    += (b + 1) >> 1
            row[at]              = a - d
            row[at + 1]          = b - c
            row[stride + at]     = c
            row[stride + at + 1] = d
        }

        filterPair!{Forward}(ref row[0], ref row[stride])
        filterPair!{Forward}(ref row[edge], ref row[stride + edge])
    }

    for x in width / 2 - 1
    {
        let at = x * 2 + 1
        filterPair!{Forward}(ref values[at], ref values[at + 1])
        filterPair!{Forward}(ref bottom[at], ref bottom[at + 1])
    }

    if width > 2
    {
        values[0]    += values[1] - topLeft
        values[edge] += values[edge - 1] - topRight
        bottom[0]    += bottom[1] - bottomLeft
        bottom[edge] += bottom[edge - 1] - bottomRight
    }
}

internal func filterPlane!{Narrow: bool}(samples: [..] s64, stream: *const StreamHeader, blockWidth, blockHeight: u64)
    where lends samples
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
            let tileData  = samples[top * width + left to]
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
