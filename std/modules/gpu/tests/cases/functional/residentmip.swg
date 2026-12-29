#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

private struct MipPaint
{
    target: u32
    color:  F32x4
}

private struct MipRead
{
    source: u32
    result: Canvas.Elements!{u32}
}

#[Swag.Shader.Compute]
private func paintMip(args: MipPaint)
{
    let image = Swag.Shader.image2D(0, 3, args.target, .Rgba8)
    Swag.Shader.store(image, [0, 0], args.color)
}

#[Swag.Shader.Compute]
private func dynamicPaintMip(args: MipPaint)
{
    let image = Swag.Shader.image2D(0, 3, args.target + Swag.Shader.globalInvocationId().x, .Rgba8)
    Swag.Shader.store(image, [0, 0], args.color)
}

private struct MipVolumePaint
{
    target, slice: u32
    color:         F32x4
}

#[Swag.Shader.Compute]
private func paintVolumeMip(args: MipVolumePaint)
{
    let image = Swag.Shader.image3D(0, 3, args.target, .Rgba8)
    Swag.Shader.store(image, [0, 0, cast(s32, args.slice)], args.color)
}

#[Swag.Shader.Compute]
private func readMip(args: MipRead)
{
    let image = Swag.Shader.image2D(0, 3, args.source, .Rgba8)
    let color = Swag.Shader.load(image, [0, 0])
    args.result[0] = cast(u32, color.x + 2.0 * color.y + 4.0 * color.z + 8.0 * color.w)
}

private func requireTexel(device: IDevice, view: TextureView, expected: [4] u8) fail
{
    var pixels: Array!{u8}
    try device.readTextureBytes(view, ref pixels)
    Swag.require(pixels.count >= 4 and Slice.equals(pixels.toSlice()[until 4], expected))
}

private func verifyMipSchedule(device: IDevice, precise: bool) fail
{
    let texture = try device.createTexture({width: 8, height: 8, format: .Rgba8, levels: 3, storage: true}, [])
    defer device.destroyTexture(texture)
    var green: [4 * 4 * 4] u8
    green[1] = 255
    green[3] = 255
    try device.writeTexture({texture, 1}, green)

    let output = try device.createBuffer({size: 4, usage: .Storage | .CopySource}, [])
    defer device.destroyBuffer(output)
    let entry = try device.createBufferDescriptor(output, 0, 4)
    defer device.destroyDescriptor(entry)
    let storage = try Canvas.Elements!{u32}.fromDescriptor(entry)

    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let large = try batch.bindMip(texture, 0)
    let small = try batch.bindMip(texture, 1)
    let write = precise ? large.write() : ComputeAccess.write(texture)
    let read = precise ? small.read() : ComputeAccess.read(texture)
    try batch.dispatch(paintMip, MipPaint{large.index(), [1.0, 0.0, 0.0, 1.0]}, [write], 1)
    try batch.dispatch(readMip, MipRead{small.index(), storage}, [read, ComputeAccess.write(output)], 1)
    try batch.dispatch(paintMip, MipPaint{large.index(), [0.0, 0.0, 1.0, 1.0]}, [write], 1)

    var observed: [1] u32
    try batch.observeBuffer(output, 0, Slice.asMutableBytes(observed))
    Swag.require(observed[0] == 10)
    Swag.require(trace.dispatches == 3 and trace.copies == 1 and trace.submissions == 1 and trace.waits == 1)
    var count: u32
    var orderedWrites: u32
    for op in trace.transitions where op.change.resource == .Texture
    {
        Swag.require(op.change.texture == texture and op.change.level == 0)
        Swag.require(op.change.face == 0 and op.change.faceCount == 0)
        Swag.require(op.change.levelCount == (precise ? 1 : 0))
        if op.change.before == .ShaderWrite and op.change.after == .ShaderWrite
        {
            orderedWrites += 1
        }
        count += 1
    }
    Swag.require(count == (precise ? 3 : 4) and orderedWrites == (precise ? 1 : 0))
    try requireTexel(device, {texture, 0}, [0, 0, 255, 255])
    try requireTexel(device, {texture, 1}, [0, 255, 0, 255])
}

private func verifyWholePromotion(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 8, format: .Rgba8, levels: 3, storage: true}, [])
    defer device.destroyTexture(texture)
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let large = try batch.bindMip(texture, 0)
    let small = try batch.bindMip(texture, 1)
    try batch.dispatch(paintMip, MipPaint{large.index(), [1.0, 0.0, 0.0, 1.0]}, [large.write()], 1)
    let mixed = [small.read(), ComputeAccess.write(texture), small.write()]
    try batch.dispatch(paintMip, MipPaint{small.index(), [0.0, 1.0, 0.0, 1.0]}, mixed, 1)
    try batch.dispatch(paintMip, MipPaint{large.index(), [0.0, 0.0, 1.0, 1.0]}, [large.write()], 1)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and trace.submissions == 1 and trace.waits == 0 and trace.copies == 0)
    Swag.require(trace.transitions.count == 5)
    let restore = trace.transitions[1]
    let whole = trace.transitions[2]
    Swag.require(restore.change.levelCount == 1 and restore.change.before == .ShaderWrite and restore.change.after == .ShaderRead)
    Swag.require(whole.change.levelCount == 0 and whole.change.before == .ShaderRead and whole.change.after == .ShaderWrite)
    Swag.require(restore.commandIndex < whole.commandIndex)
    Swag.require(trace.transitions[3].change.levelCount == 0 and trace.transitions[3].change.before == .ShaderWrite)
    Swag.require(trace.transitions[3].change.after == .ShaderWrite and trace.transitions[4].change.after == .ShaderRead)
    try batch.wait()
    try requireTexel(device, {texture, 0}, [0, 0, 255, 255])
    try requireTexel(device, {texture, 1}, [0, 255, 0, 255])
}

private func verifyVolumeMipScope(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 8, depth: 8, dimension: .Texture3D,
                                            format: .Rgba8, levels: 3, storage: true}, [])
    defer device.destroyTexture(texture)
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let large = try batch.bindMip(texture, 0)
    let small = try batch.bindMip(texture, 1)
    try batch.dispatch(paintVolumeMip, MipVolumePaint{large.index(), 7, [1.0, 0.0, 0.0, 1.0]}, [large.write()], 1)
    try batch.dispatch(paintVolumeMip, MipVolumePaint{small.index(), 3, [0.0, 1.0, 0.0, 1.0]}, [small.write()], 1)
    discard try batch.submit()
    try batch.wait()
    Swag.require(trace.transitions.count == 4 and trace.copies == 0 and trace.submissions == 1 and trace.waits == 1)
    for op, i in trace.transitions
    {
        Swag.require(op.change.texture == texture and op.change.level == i % 2 and op.change.levelCount == 1)
        Swag.require(op.change.face == 0 and op.change.faceCount == 0)
        Swag.require(op.change.after == (i < 2 ? .ShaderWrite : .ShaderRead))
    }
    try requireTexel(device, {texture, 0, layer: 7}, [255, 0, 0, 255])
    try requireTexel(device, {texture, 1, layer: 3}, [0, 255, 0, 255])
}

internal func verifyResidentMipDevice(device: IDevice) fail
{
    try verifyMipSchedule(device, false)
    try verifyMipSchedule(device, true)
    try verifyWholePromotion(device)
    try verifyVolumeMipScope(device)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentMipDevice(device)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let texture = expect gpu.createTexture({width: 8, height: 8, format: .Rgba8, levels: 3, storage: true}, [])
    defer gpu.destroyTexture(texture)
    var first, second: ResidentCompute
    expect first.open(device)
    defer expect first.close()
    expect second.open(device)
    defer expect second.close()
    requireError(try first.bindMip(texture, 3), Errors.BadParameterError)

    let foreign = expect first.bindMip(texture, 1)
    let owner = expect second.bindMip(texture, 0)
    let input = MipPaint{owner.index(), [1.0, 0.0, 0.0, 1.0]}
    expect second.dispatch(paintMip, input, [owner.write()], 1)
    let commandCount = second.commands.commands.count
    requireError(try second.dispatch(paintMip, input, [owner.read()], 1), Errors.BadParameterError)
    requireError(try second.dispatch(paintMip, input, [foreign.write()], 1), Errors.BadParameterError)
    requireError(try second.dispatch(paintMip, input, [ResidentMipBinding{}.write()], 1), Errors.BadParameterError)
    requireError(try second.dispatch(dynamicPaintMip, input, [owner.write()], 1), Errors.BadParameterError)
    let mismatch = MipPaint{foreign.index(), [1.0, 0.0, 0.0, 1.0]}
    requireError(try second.dispatch(paintMip, mismatch, [owner.write()], 1), Errors.BadParameterError)
    Swag.require(second.commands.commands.count == commandCount)
    let ticket = expect second.submit()
    Swag.require(ticket.isValid())
    requireError(try second.bindMip(texture, 0), Errors.BadParameterError)
    expect second.wait()

    expect first.close()
    expect first.open(device)
    requireError(try first.dispatch(paintMip, mismatch, [foreign.write()], 1), Errors.BadParameterError)
    Swag.require(first.commands.isEmpty())

    var tracker: ComputeResourceTracker
    var commands: CommandList
    tracker.transition(ref commands, [owner.write()])
    Swag.require(commands.barrierData.count == 1 and commands.barrierData[0].levelCount == 0)
}
