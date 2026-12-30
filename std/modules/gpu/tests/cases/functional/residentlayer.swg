#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

struct LayerPaint
{
    target: u32
    color:  F32x4
}

struct LayerRead
{
    first, second: u32
    result:        Canvas.Elements!{u32}
}

#[Swag.Shader.Compute]
func paintLayer(args: LayerPaint)
{
    let image = Swag.Shader.image2D(0, 3, args.target, .Rgba8)
    Swag.Shader.store(image, [0, 0], args.color)
}

#[Swag.Shader.Compute]
func readLayers(args: LayerRead)
{
    let first  = Swag.Shader.image2D(0, 3, args.first, .Rgba8)
    let second = Swag.Shader.image2D(0, 3, args.second, .Rgba8)
    let color  = Swag.Shader.load(first, [0, 0])
    let other  = Swag.Shader.load(second, [0, 0])
    let size   = Swag.Shader.extent(second)
    args.result[0] = cast(u32, color.y + 2.0 * other.x) + 10 * cast(u32, size.x) + cast(u32, size.y)
}

func requireLayerTexel(device: IDevice, view: TextureView, expected: [4] u8) fail
{
    var pixels: Array!{u8}
    try device.readTextureBytes(view, ref pixels)
    Swag.require(pixels.count >= 4 and Slice.equals(pixels.toSlice()[until 4], expected))
}

func verifyLayerSchedule(device: IDevice, precise: bool) fail
{
    let texture = try device.createTexture({width: 8, height: 6, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 3}, [])
    defer device.destroyTexture(texture)
    var green: [4 * 3 * 4] u8
    green[1], green[3] = 255
    try device.writeTexture({texture, 1, layer: 2}, green)
    var red: [8 * 6 * 4] u8
    red[0], red[3] = 255
    try device.writeTexture({texture, 0, layer: 0}, red)

    let output = try device.createBuffer({size: 4, usage: .Storage | .CopySource}, [])
    defer device.destroyBuffer(output)
    let entry = try device.createBufferDescriptor(output, 0, 4)
    defer device.destroyDescriptor(entry)
    let storage = try Canvas.Elements!{u32}.fromDescriptor(entry)

    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let target   = try batch.bindLayer(texture, 1, 0)
    let neighbor = try batch.bindLayer(texture, 1, 2)
    let otherMip = try batch.bindLayer(texture, 0, 0)
    let write = precise ? target.write() : ComputeAccess.write(texture)
    let firstRead = precise ? neighbor.read() : ComputeAccess.read(texture)
    let secondRead = precise ? otherMip.read() : ComputeAccess.read(texture)
    try batch.dispatch(paintLayer, LayerPaint{target.index(), [1.0, 0.0, 0.0, 1.0]}, [write], 1)
    try batch.dispatch(readLayers, LayerRead{neighbor.index(), otherMip.index(), storage},
                       [firstRead, secondRead, ComputeAccess.write(output)], 1)
    try batch.dispatch(paintLayer, LayerPaint{target.index(), [0.0, 0.0, 1.0, 1.0]}, [write], 1)
    var observed: [1] u32
    try batch.observeBuffer(output, 0, Slice.asMutableBytes(observed))
    Swag.require(observed[0] == 89)
    Swag.require(trace.dispatches == 3 and trace.copies == 1 and trace.submissions == 1 and trace.waits == 1)
    var count, orderedWrites: u32
    for op in trace.transitions where op.change.resource == .Texture
    {
        Swag.require(op.change.texture == texture)
        Swag.require(op.change.level == (precise ? 1 : 0) and op.change.levelCount == (precise ? 1 : 0))
        Swag.require(op.change.face == 0 and op.change.faceCount == (precise ? 1 : 0))
        if op.change.before == .ShaderWrite and op.change.after == .ShaderWrite
        {
            orderedWrites += 1
        }
        count += 1
    }
    Swag.require(count == (precise ? 3 : 4) and orderedWrites == (precise ? 1 : 0))
    try requireLayerTexel(device, {texture, 1, layer: 0}, [0, 0, 255, 255])
    try requireLayerTexel(device, {texture, 1, layer: 2}, [0, 255, 0, 255])
    try requireLayerTexel(device, {texture, 0, layer: 0}, [255, 0, 0, 255])
}

func verifyLayerPromotion(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 8, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 3}, [])
    defer device.destroyTexture(texture)
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let first = try batch.bindLayer(texture, 1, 0)
    let next  = try batch.bindLayer(texture, 1, 2)
    let mip   = try batch.bindMip(texture, 1)
    try batch.dispatch(paintLayer, LayerPaint{first.index(), [1.0, 0.0, 0.0, 1.0]}, [first.write()], 1)
    try batch.dispatch(paintLayer, LayerPaint{next.index(), [1.0, 0.0, 1.0, 1.0]}, [next.write()], 1)
    try batch.dispatch(paintLayer, LayerPaint{next.index(), [0.0, 1.0, 0.0, 1.0]}, [next.read(), mip.write(), next.write()], 1)
    try batch.dispatch(paintLayer, LayerPaint{first.index(), [0.0, 0.0, 1.0, 1.0]}, [first.write()], 1)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and trace.submissions == 1 and trace.waits == 0 and trace.copies == 0)
    Swag.require(trace.transitions.count == 7)
    let transitions = trace.transitions
    try batch.wait()
    let layers = [0_u32, 2, 0, 2, 0, 0, 0]
    let beforeStates = [ResourceState.ShaderRead, .ShaderRead, .ShaderWrite, .ShaderWrite, .ShaderRead, .ShaderWrite, .ShaderWrite]
    let afterStates = [ResourceState.ShaderWrite, .ShaderWrite, .ShaderRead, .ShaderRead, .ShaderWrite, .ShaderWrite, .ShaderRead]
    for op, i in transitions
    {
        Swag.require(op.change.texture == texture and op.change.level == 1 and op.change.levelCount == 1)
        Swag.require(op.change.face == layers[i] and op.change.faceCount == (i < 4 ? 1 : 0))
        Swag.require(op.change.before == beforeStates[i] and op.change.after == afterStates[i])
    }
    Swag.require(transitions[2].commandIndex == transitions[3].commandIndex and transitions[3].commandIndex < transitions[4].commandIndex)
    try requireLayerTexel(device, {texture, 1, layer: 0}, [0, 0, 255, 255])
    try requireLayerTexel(device, {texture, 1, layer: 2}, [0, 255, 0, 255])
}

func verifyLayerRange(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 6, format: .R32Uint, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 4}, [])
    defer device.destroyTexture(texture)
    for value, layer in [700_u32, 101, 202, 900]
    {
        var pixels: [4 * 3] u32
        pixels[0] = value
        try device.writeTexture({texture, 1, layer: cast(u32, layer)}, Slice.asBytes(pixels))
    }
    var large: [8 * 6] u32
    large[0] = 43
    try device.writeTexture({texture, 0, layer: 1}, Slice.asBytes(large))

    let entry = try createStorageTextureLayers(device, texture, 1, 1, 2)
    defer device.destroyDescriptor(entry)
    let words = SoftGpu.loadWords("storage-layer-range.spv")
    let shader = Swag.ShaderCode{name: "storage-layer-range", words: words.toSlice(), stage: .Compute,
                                 workgroup: [1, 1, 1], constantSize: 4}
    let pipeline = try device.createComputePipeline({shaders: {compute: ref shader}})
    defer device.destroyPipeline(pipeline)
    var commands: CommandList
    var change = Barrier.ofTexture(texture, .ShaderRead, .ShaderWrite)
    change.level, change.levelCount = 1
    change.face = 1
    change.faceCount = 2
    commands.barrier(change)
    commands.setPipeline(pipeline)
    commands.setPushConstants(entry.index)
    commands.dispatch(1)
    change.before = .ShaderWrite
    change.after  = .ShaderRead
    commands.barrier(change)
    try device.wait(try device.submit({lists: [ref commands]}))

    var readback: Array!{u8}
    for value, layer in [700_u32, 106, 436, 900]
    {
        readback.clear()
        try device.readTextureBytes({texture, 1, layer: cast(u32, layer)}, ref readback)
        Swag.require(Slice.loadAt!{u32}(readback.toSlice(), 0) == value)
    }
    readback.clear()
    try device.readTextureBytes({texture, 0, layer: 1}, ref readback)
    Swag.require(Slice.loadAt!{u32}(readback.toSlice(), 0) == 43)
}

internal func verifyResidentLayerDevice(device: IDevice) fail
{
    try verifyLayerSchedule(device, false)
    try verifyLayerSchedule(device, true)
    try verifyLayerPromotion(device)
    try verifyLayerRange(device)
    let plain = try device.createTexture({width: 1, height: 1, format: .Rgba8, storage: true}, [])
    defer device.destroyTexture(plain)
    requireError(try createStorageTextureLayers(device, plain, 0, 0, 1), Errors.BadParameterError)

    let array = try device.createTexture({width: 1, height: 1, dimension: .Array2D, layers: 2, format: .Rgba8, storage: true}, [])
    defer device.destroyTexture(array)
    requireError(try createStorageTextureLayers(device, array, 1, 0, 1), Errors.BadParameterError)
    requireError(try createStorageTextureLayers(device, array, 0, 2, 1), Errors.BadParameterError)
    requireError(try createStorageTextureLayers(device, array, 0, 1, 2), Errors.BadParameterError)
    requireError(try createStorageTextureLayers(device, array, 0, 0, 0), Errors.BadParameterError)
    requireError(try createStorageTextureLayers(device, array, 0, 1, Swag.U32.Max), Errors.BadParameterError)

    // Destroy the texture first after all use has retired, then release the descriptor slot.
    let retired = try device.createTexture({width: 1, height: 1, dimension: .Array2D, layers: 2, format: .Rgba8, storage: true}, [])
    let entry = try createStorageTextureLayers(device, retired, 0, 1, 1)
    device.destroyTexture(retired)
    device.destroyDescriptor(entry)
    device.destroyDescriptor(entry)

    var first, second: ResidentCompute
    try first.open(device)
    defer expect first.close()
    try second.open(device)
    defer expect second.close()
    let foreign = try first.bindLayer(array, 0, 0)
    let local = try second.bindLayer(array, 0, 1)
    let push = LayerPaint{local.index(), [1.0, 0.0, 0.0, 1.0]}
    requireError(try second.dispatch(paintLayer, push, [foreign.write()], 1), Errors.BadParameterError)
    requireError(try second.dispatch(paintLayer, push, [local.read()], 1), Errors.BadParameterError)
    Swag.require(second.commands.isEmpty())
    try first.close()
    try first.open(device)
    requireError(try first.dispatch(paintLayer, LayerPaint{foreign.index(), push.color}, [foreign.write()], 1), Errors.BadParameterError)
    Swag.require(first.commands.isEmpty())

    try second.dispatch(paintLayer, push, [local.write()], 1)
    let ticket = try second.submit()
    Swag.require(ticket.isValid())
    requireError(try second.bindLayer(array, 0, 0), Errors.BadParameterError)
    try second.wait()
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentLayerDevice(device)
}

struct RangePaint
{
    target, first, second: u32
}

struct RangeRead
{
    source, at: u32
    result:     Canvas.Elements!{u32}
}

#[Swag.Shader.Compute]
func paintLayerRange(args: RangePaint)
{
    let image = Swag.Shader.image2DArray(0, 3, args.target, .Rgba8)
    Swag.Shader.store(image, [0, 0, 0], [cast(f32, args.first) / 255.0, 0.0, 0.0, 1.0])
    Swag.Shader.store(image, [0, 0, 1], [cast(f32, args.second) / 255.0, 0.0, 0.0, 1.0])
}

#[Swag.Shader.Compute]
func readLayerRange(args: RangeRead)
{
    let image = Swag.Shader.image2DArray(0, 3, args.source, .Rgba8)
    let first = Swag.Shader.load(image, [0, 0, 0])
    let second = Swag.Shader.load(image, [0, 0, 1])
    args.result[args.at] = cast(u32, first.x * 255.0 + 0.5)
    args.result[args.at + 1] = cast(u32, second.x * 255.0 + 0.5)
}

func verifyRangeHazards(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 6, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 5}, [])
    defer device.destroyTexture(texture)
    var large: [8 * 6 * 4] u8
    large[0] = 91
    large[3] = 255
    try device.writeTexture({texture, 0, layer: 1}, large)
    var outside: [4 * 3 * 4] u8
    outside[0] = 92
    outside[3] = 255
    try device.writeTexture({texture, 1, layer: 4}, outside)

    let output = try device.createBuffer({size: 16, usage: .Storage | .CopySource}, [])
    defer device.destroyBuffer(output)
    let entry = try device.createBufferDescriptor(output, 0, 16)
    defer device.destroyDescriptor(entry)
    let storage = try Canvas.Elements!{u32}.fromDescriptor(entry)

    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let first = try batch.bindLayerRange(texture, 1, 0, 2)
    let second = try batch.bindLayerRange(texture, 1, 2, 2)
    let overlap = try batch.bindLayerRange(texture, 1, 1, 2)
    let sameRange = try batch.bindLayerRange(texture, 1, 1, 2)
    Swag.require(overlap.index() != sameRange.index())

    try batch.dispatch(paintLayerRange, RangePaint{first.index(), 11, 22}, [first.write()], 1)
    try batch.dispatch(paintLayerRange, RangePaint{second.index(), 33, 44}, [second.write()], 1)
    try batch.dispatch(readLayerRange, RangeRead{overlap.index(), 0, storage}, [overlap.read(), ComputeAccess.write(output)], 1)
    try batch.dispatch(paintLayerRange, RangePaint{overlap.index(), 55, 66}, [overlap.write()], 1)
    try batch.dispatch(paintLayerRange, RangePaint{sameRange.index(), 77, 88}, [sameRange.write()], 1)
    try batch.dispatch(readLayerRange, RangeRead{first.index(), 2, storage}, [first.read(), ComputeAccess.write(output)], 1)
    var observed: [4] u32
    try batch.observeBuffer(output, 0, Slice.asMutableBytes(observed))
    Swag.require(observed == [22, 33, 11, 77])
    Swag.require(trace.dispatches == 6 and trace.copies == 1 and trace.submissions == 1 and trace.waits == 1)

    let layers = [0_u32, 2, 0, 2, 1, 1, 1]
    let beforeStates = [ResourceState.ShaderRead, .ShaderRead, .ShaderWrite, .ShaderWrite, .ShaderRead, .ShaderWrite, .ShaderWrite]
    let afterStates = [ResourceState.ShaderWrite, .ShaderWrite, .ShaderRead, .ShaderRead, .ShaderWrite, .ShaderWrite, .ShaderRead]
    var count: u32
    for op in trace.transitions where op.change.resource == .Texture
    {
        Swag.require(count < layers.count and op.change.texture == texture and op.change.level == 1 and op.change.levelCount == 1)
        Swag.require(op.change.face == layers[count] and op.change.faceCount == 2)
        Swag.require(op.change.before == beforeStates[count] and op.change.after == afterStates[count])
        count += 1
    }
    Swag.require(count == layers.count)
    try requireLayerTexel(device, {texture, 0, layer: 1}, [91, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 2}, [88, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 3}, [44, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 4}, [92, 0, 0, 255])
}

func verifyRangePromotion(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 8, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 5}, [])
    defer device.destroyTexture(texture)
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let first = try batch.bindLayerRange(texture, 1, 0, 2)
    let second = try batch.bindLayerRange(texture, 1, 2, 2)
    let third = try batch.bindLayerRange(texture, 1, 3, 2)
    try batch.dispatch(paintLayerRange, RangePaint{first.index(), 11, 22}, [first.write()], 1)
    try batch.dispatch(paintLayerRange, RangePaint{third.index(), 44, 55}, [first.read(), second.read(), third.write()], 1)
    try batch.dispatch(paintLayerRange, RangePaint{third.index(), 66, 77}, [third.write()], 1)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and trace.submissions == 1 and trace.waits == 0 and trace.copies == 0)
    try batch.wait()
    Swag.require(trace.transitions.count == 5)
    let transitions = trace.transitions
    let beforeStates = [ResourceState.ShaderRead, .ShaderWrite, .ShaderRead, .ShaderWrite, .ShaderWrite]
    let afterStates = [ResourceState.ShaderWrite, .ShaderRead, .ShaderWrite, .ShaderWrite, .ShaderRead]
    for op, i in transitions
    {
        Swag.require(op.change.texture == texture and op.change.level == 1 and op.change.levelCount == 1)
        Swag.require(op.change.face == 0 and op.change.faceCount == (i < 2 ? 2 : 0))
        Swag.require(op.change.before == beforeStates[i] and op.change.after == afterStates[i])
    }
    Swag.require(transitions[1].commandIndex < transitions[2].commandIndex)
    try requireLayerTexel(device, {texture, 1, layer: 0}, [11, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 1}, [22, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 3}, [66, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 4}, [77, 0, 0, 255])
}

func verifyRangeDimensions(device: IDevice) fail
{
    let texture = try device.createTexture({width: 4, height: 4, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 4}, [])
    defer device.destroyTexture(texture)

    var legacyShader = deref Swag.Shader.of!{RangePaint, .Compute}(paintLayerRange)
    Swag.require(legacyShader.resources.count == 1 and legacyShader.resources[0].dimension == .Image2DArray)
    var legacyResources = [legacyShader.resources[0]]
    legacyResources[0].dimension = .Unknown
    legacyShader.resources = legacyResources

    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let single = try batch.bindLayer(texture, 1, 0)
    let range = try batch.bindLayerRange(texture, 1, 2, 2)
    try batch.dispatch(paintLayer, LayerPaint{single.index(), [0.0, 1.0, 0.0, 1.0]}, [single.write()], 1)
    let commandCount = batch.commands.commands.count
    let barrierCount = batch.commands.barrierData.count

    requireError(try batch.dispatch(paintLayer, LayerPaint{range.index(), [1.0, 0.0, 0.0, 1.0]}, [range.write()], 1),
                 Errors.BadParameterError)
    requireError(try batch.dispatch(paintLayerRange, RangePaint{single.index(), 12, 34}, [single.write()], 1),
                 Errors.BadParameterError)
    Swag.require(batch.commands.commands.count == commandCount and batch.commands.barrierData.count == barrierCount)

    try batch.dispatchCode(ref legacyShader, RangePaint{range.index(), 56, 78}, [range.write()], 1)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and trace.dispatches == 2 and trace.submissions == 1 and trace.waits == 0)
    try batch.wait()
    try requireLayerTexel(device, {texture, 1, layer: 0}, [0, 255, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 2}, [56, 0, 0, 255])
    try requireLayerTexel(device, {texture, 1, layer: 3}, [78, 0, 0, 255])
}

internal func verifyResidentLayerRangeDevice(device: IDevice) fail
{
    try verifyRangeHazards(device)
    try verifyRangePromotion(device)
    try verifyRangeDimensions(device)
    let texture = try device.createTexture({width: 4, height: 4, format: .Rgba8, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 4}, [])
    defer device.destroyTexture(texture)
    var batch: ResidentCompute
    try batch.open(device)
    defer expect batch.close()
    requireError(try batch.bindLayerRange(texture, 2, 0, 2), Errors.BadParameterError)
    requireError(try batch.bindLayerRange(texture, 1, 0, 0), Errors.BadParameterError)
    requireError(try batch.bindLayerRange(texture, 1, 2, 3), Errors.BadParameterError)
    requireError(try batch.bindLayerRange(texture, 1, 2, Swag.U32.Max), Errors.BadParameterError)
    let range = try batch.bindLayerRange(texture, 1, 2, 2)
    let push = RangePaint{range.index(), 11, 22}
    requireError(try batch.dispatch(paintLayerRange, push, [range.read()], 1), Errors.BadParameterError)
    Swag.require(batch.commands.isEmpty())
    try batch.dispatch(paintLayerRange, push, [range.write()], 1)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid())
    requireError(try batch.bindLayerRange(texture, 1, 0, 2), Errors.BadParameterError)
    try batch.wait()
    discard try batch.bindLayerRange(texture, 1, 0, 2)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentLayerRangeDevice(device)
}
