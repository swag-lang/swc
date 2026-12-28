#global namespace Jpg

using Core

internal struct ChromaMcuGrid
{
    samples:              Array!{u8}
    columns, rows, blocks: u32
    horizontal, vertical: u32
    compH, compV, offsets: [3] u32
}

private struct ChromaMcuPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, outputWords, gridWidth: u32
    columns, blocks, horizontal, vertical: u32
    compH, compV, offsets: [3] u32
}

private func readChromaMcuSample(push: ChromaMcuPush, address, column, row, component: u32)->u32
{
    let x = column * push.compH[component] / push.horizontal
    let y = row * push.compV[component] / push.vertical
    let block = push.offsets[component] + (y / 8) * push.compH[component] + x / 8
    let byte = address + block * 64 + (y % 8) * 8 + x % 8
    return (push.source[byte / 4] >> ((byte % 4) * 8)) & 255
}

private func reconstructChromaPixel(push: ChromaMcuPush, pixel: u32)->u32
{
    let x = pixel % push.width
    let y = push.height - 1 - pixel / push.width
    let mcuWidth = push.horizontal * 8
    let mcuHeight = push.vertical * 8
    let mcu = (y / mcuHeight) * push.columns + x / mcuWidth
    let column = x % mcuWidth
    let row = y % mcuHeight
    let start = mcu * push.blocks * 64
    let luma = readChromaMcuSample(push, start, column, row, 0)
    let cb = readChromaMcuSample(push, start, column, row, 1)
    let cr = readChromaMcuSample(push, start, column, row, 2)
    return chromaBgr8(luma, cb, cr)
}

#[Swag.Shader.Compute(8, 8)]
private func reconstructChromaMcus(push: ChromaMcuPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    if word >= push.outputWords
    {
        return
    }

    let bytes = push.width * push.height * 3
    var packed: u32
    var previous = Swag.U32.Max
    var color: u32
    for lane in 4_u32
    {
        let address = word * 4 + lane
        if address < bytes
        {
            let pixel = address / 3
            if pixel != previous
            {
                color = reconstructChromaPixel(push, pixel)
                previous = pixel
            }

            packed |= ((color >> ((address % 3) * 8)) & 255) << (lane * 8)
        }
    }

    push.target[word] = packed
}

internal func reconstructChromaOnDevice(result: *Image, source: *const ChromaMcuGrid, device: Gpu.IDevice) fail
    where lends result
    where waits
{
    try result.checkPixelMapCompute()
    if result.pixelFormat != .BGR8 or
       source.samples.count != cast(u64, source.rows) * source.columns * source.blocks * 64 or
       source.samples.count > ImageMapStorageBytes
    {
        fail ImageProcessingError{"JPEG chroma reconstruction needs a valid MCU grid and a packed BGR8 output"}
    }

    let input = try createImageComputeBuffer(device, source.samples.count, source.samples.toSlice())
    defer releaseImageComputeBuffer(device, input)
    let words = cast(u32, (result.byteCount + 3) / 4)
    let gridWidth = Math.min(words, 4096_u32)
    let gridHeight = (words + gridWidth - 1) / gridWidth
    var push = ChromaMcuPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                            width: cast(u32, result.width), height: cast(u32, result.height),
                            outputWords: words, gridWidth: gridWidth,
                            columns: source.columns, blocks: source.blocks,
                            horizontal: source.horizontal, vertical: source.vertical,
                            compH: source.compH, compV: source.compV, offsets: source.offsets}
    let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->ChromaMcuPush
    {
        var record = push
        record.target = target
        return record
    }

    try result.writePackedCompute(Swag.Shader.of!{ChromaMcuPush}(reconstructChromaMcus), bind, gridWidth, gridHeight, device)
}

impl Decoder
{
    mtd const usesChromaMcus()->bool
    {
        switch .scanType
        {
        case YH1V1, YH1V2, YH2V1, YH2V2, YGeneric: return true
        default: return false
        }
    }

    // The scan is initialized and the baseline/progressive IDCT still writes its native MCU rows.
    // GPU staging keeps those rows packed, including the final padded MCU.
    internal mtd stageChromaMcus()->ChromaMcuGrid fail
        where ends .metadata
    {
        var result = ChromaMcuGrid{columns: cast(u32, .maxMcusPerRow), rows: cast(u32, .maxMcusPerCol),
                                   blocks: cast(u32, .maxBlocksPerMcu),
                                   horizontal: cast(u32, .maxMcuSizeX / 8), vertical: cast(u32, .maxMcuSizeY / 8)}
        let rowBytes = cast(u64, result.columns) * result.blocks * 64
        let imageBytes = cast(u64, .imageSizeX) * cast(u64, .imageSizeY) * 3
        if rowBytes * result.rows > ImageMapStorageBytes or imageBytes > ImageMapStorageBytes
        {
            fail ImageProcessingError{"JPEG chroma reconstruction exceeds the GPU storage limit"}
        }

        var block: u32
        for component in 3
        {
            result.compH[component] = cast(u32, .compSampH[component])
            result.compV[component] = cast(u32, .compSampV[component])
            result.offsets[component] = block
            block += result.compH[component] * result.compV[component]
        }

        result.samples.resize(rowBytes * result.rows)
        let rows = result.samples.toSlice()
        for row in result.rows
        {
            try .decodeSampleMcuRow()
            let first = cast(u64, row) * rowBytes
            Slice.copy(rows[first until first + rowBytes], .sampleBuf.toSlice()[until rowBytes])
            .totalLinesLeft -= Math.min(.totalLinesLeft, .maxMcuSizeY)
        }

        return result
    }

    mtd reconstructChromaOnHardware(result: *Image) fail
        where ends .metadata
        where ends result.pixels
        where waits
    {
        let source = try .stageChromaMcus()
        let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(device)
        result.allocPixels()
        try reconstructChromaOnDevice(result, ref source, device)
    }
}
