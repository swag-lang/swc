#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

struct AstcLdrPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, columns, rows, footprintWidth, footprintHeight, topDown: u32
}

private func readAstcGpuWeight(source: Gpu.Canvas.ConstElements!{u32}, start, planeOffset, gridSize, index: u32)->u32
{
    if index >= gridSize
    {
        return 0
    }

    let at = planeOffset + index
    return (source[start + at / 4] >> ((at % 4) * 8)) & 255
}

private func filterAstcGpuWeight(source: Gpu.Canvas.ConstElements!{u32}, start, planeOffset, gridSize, width: u32,
                                 column, row: AstcGridStep)->u32
{
    let at = row.index * width + column.index
    return interpolateAstcWeight(column, row,
                                 readAstcGpuWeight(source, start, planeOffset, gridSize, at),
                                 readAstcGpuWeight(source, start, planeOffset, gridSize, at + 1),
                                 readAstcGpuWeight(source, start, planeOffset, gridSize, at + width),
                                 readAstcGpuWeight(source, start, planeOffset, gridSize, at + width + 1))
}

private func astcLdrGpuPixel(push: AstcLdrPush, record, flags, x, y: u32)->u32
{
    if flags == 0
    {
        return push.source[record + 1]
    }

    let gridWidth  = flags & 15
    let gridHeight = (flags >> 4) & 15
    let partitions = (flags >> 8) & 7
    let planeChannel = (flags >> 11) & 7
    let partitionIndex = flags >> 14
    let partition = partitions > 1 ?
                    astcPartition(partitionIndex, partitions, x, y, push.footprintWidth * push.footprintHeight < 31) : 0_u32
    let endpoint = record + 1 + partition * 2
    let first = expandAstcColor(push.source[endpoint])
    let second = expandAstcColor(push.source[endpoint + 1])
    let column = astcGridStep(x, push.footprintWidth, gridWidth)
    let row = astcGridStep(y, push.footprintHeight, gridHeight)
    let start = record + 1 + partitions * 2
    let gridSize = gridWidth * gridHeight
    let firstWeight = filterAstcGpuWeight(push.source, start, 0, gridSize, gridWidth, column, row)
    var weight = cast(U32x4, [firstWeight, firstWeight, firstWeight, firstWeight])
    if planeChannel < 4
    {
        weight[planeChannel] = filterAstcGpuWeight(push.source, start, gridSize, gridSize, gridWidth, column, row)
    }

    return packAstcLdrColor(interpolateAstcColor(first, second, weight))
}

#[Swag.Shader.Compute(8, 8)]
private func decodeAstcLdrBlocks(push: AstcLdrPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let record = push.source[tid[1] * push.columns + tid[0]]
    let flags = push.source[record]
    let x = tid[0] * push.footprintWidth
    let y = tid[1] * push.footprintHeight
    for row in Math.min(push.footprintHeight, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for column in Math.min(push.footprintWidth, push.width - x)
        {
            push.target[targetY * push.width + x + column] = astcLdrGpuPixel(push, record, flags, column, row)
        }
    }
}

func decodeAstcLdrGpu(compute: *Gpu.ComputeContext, source: [..] const u8, target: [..] u8,
                      width, height, topDown: u32, footprint: Footprint) fail
    where waits
{
    let blocks = try prepareAstcLdrBlocks(source, footprint)
    let columns = (width + footprint.width - 1) / footprint.width
    let rows = (height + footprint.height - 1) / footprint.height
    let bind = func|width, height, columns, rows, footprint, topDown|
                   (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->AstcLdrPush
    {
        return {src, dst, width, height, columns, rows, footprint.width, footprint.height, topDown}
    }

    try compute.dispatchTransformBytes(Swag.Shader.of!{AstcLdrPush}(decodeAstcLdrBlocks),
                                       Slice.asBytes(blocks.toSlice()), target, bind, columns, rows)
}
