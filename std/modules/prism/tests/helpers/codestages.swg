#global internal

using Core, Core.Math

// Stages that the tests give to a device as functions of the program, not as texts, and what they check on
// any device.

struct PlacesPush
{
    target: u32     // Buffer of `width` by `height` numbers.
    width:  u32
    height: u32
    first:  u32
}

// Writes `first` plus its place in each number of a grid that the workgroups pass.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 4)]
func fillPlaces(push: PlacesPush)
{
    let at = Swag.Gpu.globalInvocationId()
    if at.x < push.width and at.y < push.height
    {
        let place = at.y * push.width + at.x
        Shading.writableAt!{u32}(push.target)[place] = push.first + place
    }
}

// Does the same with a place multiplied by `Scale`, or counted from the end.
#[Swag.Shader(.Compute), Swag.Workgroup(4)]
func fillScaled!{Scale: u32, IsReversed: bool = false}(push: PlacesPush)
{
    let place = Swag.Gpu.globalInvocationId().x
    if place < push.width
    {
        let slot = IsReversed ? push.width - 1 - place : place
        Shading.writableAt!{u32}(push.target)[slot] = push.first + place * Scale
    }
}

struct TintPush
{
    color: Shading.F32x4
}

struct TintVertex
{
    #[Swag.ShaderField(.Position)]
    position: Shading.F32x4
    color:    Shading.F32x4
}

// Covers the view with a triangle in the pushed color.
#[Swag.Shader(.Vertex)]
func coverTinted(push: TintPush)->TintVertex
{
    let index = Swag.Gpu.vertexIndex()
    return {position: [index == 1 ? 3.0_f32 : -1, index == 2 ? 3.0_f32 : -1, 0, 1], color: push.color}
}

#[Swag.Shader(.Fragment)]
func paintTinted(#[Swag.StageInput] input: TintVertex)->Shading.F32x4 => input.color

struct TintPayload
{
    color: Shading.F32x4
}

#[Swag.Shader(.Task), Swag.Workgroup(1)]
func launchTinted(push: TintPush, payload: *TintPayload)
{
    payload.color = push.color
    Swag.Gpu.emitMeshTasks([1, 1, 1])
}

#[Swag.Shader(.Mesh), Swag.Workgroup(1)]
func meshTinted(payload: *const TintPayload, vertices: *[3] TintVertex, triangles: *[1] Shading.U32x3)
{
    Swag.Gpu.setMeshOutputs(3, 1)
    for index in 3_u32
    {
        (deref vertices)[index] = {position: [index == 1 ? 3.0_f32 : -1, index == 2 ? 3.0_f32 : -1, 0, 1], color: payload.color}
    }

    (deref triangles)[0] = [0, 1, 2]
}

// Runs `pipeline`, made from the compute stage `code`, on a grid of `width` by `height` numbers and returns them.
func runPlaces(gpu: IDevice, pipeline: PipelineHandle, code: *const Swag.ShaderCode, width, height: u32)->Array!{u32}
{
    let size   = cast(u64, width) * height * 4
    let values = expect gpu.createBuffer({size: size, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(values)
    let readback = expect gpu.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    let entry = expect gpu.createBufferDescriptor(values, 0, 0)
    defer gpu.destroyDescriptor(entry)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(PlacesPush{target: entry.index, width: width, height: height, first: 100})
    commands.dispatchInvocations(code, width, height)
    commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .CopySource))
    commands.copyBuffer(values, 0, readback, 0, size)
    commands.barrier(Barrier.ofBuffer(values, .CopySource, .AnyRead))
    expect gpu.wait(expect submitList(gpu, ref commands))
    expect gpu.invalidateBuffer(readback, 0, size)

    var result: #returntype
    result.resize(size / 4)
    Memory.copy(result.storage(), (expect gpu.mapBuffer(readback)).buffer, size)
    return result
}

// Requires that a compute pipeline made from functions of the program only runs them right, a grid that the
// workgroups do not divide included.
func requireCodeCompute(gpu: IDevice)
{
    let fill = Swag.shaderOf(fillPlaces)
    let grid = expect gpu.createComputePipeline({shaders: {compute: fill}})
    defer gpu.destroyPipeline(grid)
    for value, place in runPlaces(gpu, grid, fill, 13, 6)
    {
        Swag.require(value == 100 + place)
    }

    let scaled   = Swag.shaderOf(fillScaled!{3})
    let reversed = Swag.shaderOf(fillScaled!{3, true})
    let forward  = expect gpu.createComputePipeline({shaders: {compute: scaled}})
    defer gpu.destroyPipeline(forward)
    let backward = expect gpu.createComputePipeline({shaders: {compute: reversed}})
    defer gpu.destroyPipeline(backward)
    for value, place in runPlaces(gpu, forward, scaled, 9, 1)
    {
        Swag.require(value == 100 + place * 3)
    }

    for value, place in runPlaces(gpu, backward, reversed, 9, 1)
    {
        Swag.require(value == 100 + (8 - place) * 3)
    }
}

// Returns the description of a pipeline that covers a target with stages of the program.
func tintDesc(shaders: ShaderSources)->PipelineDesc
{
    return {shaders: shaders, cullMode: .None, depthTest: false}
}

// Requires that `desc` draws what the stages of the program do, in one color then in another.
func requireTinted(gpu: IDevice, desc: PipelineDesc, isMesh: bool = false)
{
    let pipeline = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(pipeline)
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)
    for color in [Vector4{0, 1, 0, 1}, Vector4{1, 0, 0, 1}]
    {
        var commands: CommandList
        commands.beginPass(target, {0, 0, 1, 1})
        commands.setPipeline(pipeline)
        commands.setPushConstants(deref color)
        if isMesh
        {
            commands.drawMeshTasks(1)
        }
        else
        {
            commands.draw(3)
        }

        commands.endPass()
        discard expect submitList(gpu, ref commands)
        let pixel = (expect Prism.readTarget(gpu, target)).pixelColor(2, 2).argb
        Swag.require(pixel == (color.y == 1 ? Pixel.Argb.Lime : Pixel.Argb.Red))
    }
}
