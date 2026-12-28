#global #[Swag.StrictSafety]

using Core

// Keep signed image pixel indices and the descriptor range portable across Vulkan devices.
internal const ImageMapStorageBytes = 128_u64 * 1024 * 1024

// Describes the source pixel reached by a destination column and stored row.
internal struct ImagePixelMap
{
    width, height: s32
    origin:        s32
    columnStep:    s32 = 1
    rowStep:       s32
    nearest:       bool
}

private struct RearrangeImagePush
{
    source, target: u32
    width, height:  u32
    inputWidth:     u32
    inputHeight:    u32
    nearest:        u32
    pixelBytes:     u32
    bytes:          u32
    gridWidth:      u32
    origin:         s32
    columnStep:     s32
    rowStep:        s32
}

// Finds floor(at * source / target) without requiring device int64 arithmetic.
private func nearestImageCoordinate(at, source, target: u32)->u32
{
    if source <= Swag.U32.Max / Math.max(at, 1_u32)
    {
        return at * source / target
    }

    // Keep the unfolded whole units and divide the remaining fractional product by
    // processing one coordinate bit at a time. The carry stays below three target
    // widths, within u32 under the checked image extent.
    let units      = source / target
    let fractional = source % target
    var extra, carry: u32
    for bit in 32_u32
    {
        carry = carry * 2 + (((at >> (31 - bit)) & 1) != 0 ? fractional : 0_u32)
        extra = 2 * extra + carry / target
        carry %= target
    }

    return at * units + extra
}

private func sourcePixel(push: RearrangeImagePush, pixel: u32)->u32
{
    let column = pixel % push.width
    let row    = pixel / push.width
    if push.nearest != 0
    {
        let x = nearestImageCoordinate(column, push.inputWidth, push.width)
        let y = nearestImageCoordinate(row, push.inputHeight, push.height)
        return y * push.inputWidth + x
    }

    return cast(u32, push.origin + cast(s32, column) * push.columnStep + cast(s32, row) * push.rowStep)
}

#[Swag.Shader.Compute(8, 8)]
private func rearrangeImageShader(push: RearrangeImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    // One invocation writes a whole storage word. Three-byte pixels can span two words.
    let index  = cell.y * push.gridWidth + cell.x
    let offset = index * 4
    if offset >= push.bytes
    {
        return
    }

    let source = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
    if push.pixelBytes % 4 == 0
    {
        let pixel = sourcePixel(push, offset / push.pixelBytes)
        let from  = pixel * push.pixelBytes + offset % push.pixelBytes
        target[index] = source[from / 4]
        return
    }

    var word: u32
    for lane in 4_u32
    {
        let byteIndex = offset + lane
        if byteIndex < push.bytes
        {
            let pixel  = sourcePixel(push, byteIndex / push.pixelBytes)
            let from   = pixel * push.pixelBytes + byteIndex % push.pixelBytes
            let sample = (source[from / 4] >> ((from % 4) * 8)) & 255
            word |= sample << (lane * 8)
        }
    }
    target[index] = word
}

impl Image
{
    internal mtd const checkPixelMapCompute() fail
    {
        // This keeps signed pixel indices in range and fits the guaranteed Vulkan storage range.
        if not .isValid() or .byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU image rearrangement needs valid packed pixels within the compute buffer limit"}
        }
    }

    internal mtd const rearrangedGpu(map: ImagePixelMap, device: Gpu.IDevice)->Image fail
    {
        let bytes = .byteCount
        let inputBytes = (bytes + 3) & ~3_u64
        let pixels = .pixels.toSlice()
        let fullWords = bytes & ~3_u64
        let input = try device.createBuffer({size: inputBytes, usage: .Storage}, pixels[until fullWords])
        defer device.destroyBuffer(input)
        if fullWords < bytes
        {
            var tail: [4] u8
            Slice.copy(tail[until bytes - fullWords], pixels[fullWords to])
            try device.writeBuffer(input, fullWords, tail)
        }

        let outputBytes = cast(u64, map.width) * cast(u64, map.height) * .bytesPerPixel
        let storageBytes = (outputBytes + 3) & ~3_u64
        let output = try device.createBuffer({size: storageBytes, usage: .Storage | .CopySource}, [])
        defer device.destroyBuffer(output)
        let readback = try device.createBuffer({size: storageBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        let source = try device.createBufferDescriptor(input, 0, inputBytes)
        defer device.destroyDescriptor(source)
        let target = try device.createBufferDescriptor(output, 0, storageBytes)
        defer device.destroyDescriptor(target)

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let wordCount  = cast(u32, storageBytes / 4)
        let gridWidth  = Math.min(wordCount, 4096_u32)
        let gridHeight = (wordCount + gridWidth - 1) / gridWidth
        let push = RearrangeImagePush{source: source.index, target: target.index,
                                      width: cast(u32, map.width), height: cast(u32, map.height),
                                      inputWidth: cast(u32, .width), inputHeight: cast(u32, .height),
                                      nearest: map.nearest ? 1_u32 : 0_u32, pixelBytes: cast(u32, .bytesPerPixel),
                                      bytes: cast(u32, outputBytes), gridWidth: gridWidth,
                                      origin: map.origin, columnStep: map.columnStep, rowStep: map.rowStep}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
        try compute.dispatch(ref commands, rearrangeImageShader, push, gridWidth, gridHeight)
        commands.barrier(Gpu.Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, 0, readback, 0, storageBytes)
        try device.wait(try device.submit({lists: [ref commands]}))
        try device.invalidateBuffer(readback, 0, storageBytes)
        let mapped = try device.mapBuffer(readback)

        var result = .createSimilar(map.width, map.height)
        Slice.copy(result.pixels.toSlice(), mapped[until outputBytes])
        return #move result
    }
}
