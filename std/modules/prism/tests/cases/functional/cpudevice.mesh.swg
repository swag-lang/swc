#global private

using Core, Core.Math

// Draws through the task and mesh stages of the CPU device, which its options turn on.

// The push constants of the mesh test pipelines: a color, the buffer table entry that the stage
// reads, and a number that each pipeline uses its own way.
struct MeshPush
{
    color:  Vector4
    entry:  u32
    count:  u32
    unused: [2] u32
}

const MeshPushBytes = cast(u32, #sizeof(MeshPush))

const MeshSource = """

    struct MeshPush
    {
        color: F32x4
        entry: u32
        count: u32
    }

    struct ColorVertex
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4
        color:    F32x4
    }

    // Covers the view with the three clip corners `x` and `y` of a triangle.
    func coverCorner(index: u32)->F32x4 => [index == 1 ? 3.0_f32 : -1, index == 2 ? 3.0_f32 : -1, 0, 1]

    // One triangle whose clip corners a storage buffer holds, in the pushed color.
    #[Swag.Shader(.Mesh), Swag.Workgroup(1)]
    func buildTriangle(push: MeshPush, vertices: *[3] ColorVertex, triangles: *[1] U32x3)
    {
        Swag.Gpu.setMeshOutputs(3, 1)
        for corner in 3_u32
        {
            (deref vertices)[corner] = {bufferAt!{F32x4}(push.entry)[corner], push.color}
        }

        (deref triangles)[0] = [0, 1, 2]
    }

    struct Bands
    {
        count: u32
        row:   u32
        rows:  u32
    }

    // Launches one mesh workgroup for each of the pushed count of bands, from each task workgroup.
    #[Swag.Shader(.Task), Swag.Workgroup(1)]
    func launchBands(push: MeshPush, payload: *Bands)
    {
        payload.count = push.count
        payload.row   = Swag.Gpu.workgroupId().x
        payload.rows  = Swag.Gpu.workgroupCount().x
        Swag.Gpu.emitMeshTasks([push.count, 1, 1])
    }

    #[Swag.Shader(.Task), Swag.Workgroup(43, 3)]
    func launchWideBands(push: MeshPush, payload: *Bands)
    {
        payload.count = push.count
        Swag.Gpu.emitMeshTasks([push.count, 1, 1])
    }

    // Covers a cell of the view, its column the mesh workgroup and its row the task workgroup, with two
    // triangles. The red channel tells the column and the green one the row.
    #[Swag.Shader(.Mesh), Swag.Workgroup(4)]
    func buildBands(_: MeshPush, payload: *const Bands, vertices: *[4] ColorVertex, triangles: *[2] U32x3)
    {
        Swag.Gpu.setMeshOutputs(4, 2)
        let corner = Swag.Gpu.localInvocationIndex()
        let column = Swag.Gpu.workgroupId().x
        let x      = cast(f32, column + (corner & 1)) / cast(f32, payload.count)
        let y      = cast(f32, payload.row + (corner >> 1)) / cast(f32, payload.rows)
        (deref vertices)[corner] = {[x * 2 - 1, y * 2 - 1, 0, 1], [cast(f32, column + 1) / 255, cast(f32, payload.row + 1) / 255, 0, 1]}
        if corner == 0
        {
            (deref triangles)[0] = [0, 1, 2]
            (deref triangles)[1] = [1, 3, 2]
        }
    }

    #[Swag.Shader(.Fragment)]
    func paintColor(#[Swag.StageInput] point: ColorVertex)->F32x4 => point.color

    struct TintVertex
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4
        #[Swag.ShaderField(.Smooth, 0)]
        place:    F32x2
    }

    struct TintSide
    {
        #[Swag.ShaderField(.PerPrimitive, 1)]
        tint: F32x4
    }

    // Four cells side by side whose eight triangles share ten vertices, each triangle with a color of its own.
    #[Swag.Shader(.Mesh), Swag.Workgroup(10)]
    func buildTints(_: MeshPush, vertices: *[10] TintVertex, triangles: *[8] U32x3, sides: *[8] TintSide)
    {
        Swag.Gpu.setMeshOutputs(10, 8)
        let lane = Swag.Gpu.localInvocationIndex()
        let place: F32x2 = [cast(f32, lane >> 1) / 4, cast(f32, lane & 1)]
        (deref vertices)[lane] = {[place.x * 2 - 1, place.y * 2 - 1, 0, 1], place}
        if lane < 8
        {
            (deref triangles)[lane]  = [lane, lane + 1, lane + 2]
            (deref sides)[lane].tint = [cast(f32, (lane >> 1) + 1) / 255, cast(f32, (lane & 1) + 1) / 255, 0, 1]
        }
    }

    struct TintPoint
    {
        #[Swag.ShaderField(.Smooth, 0)]
        place: F32x2
        #[Swag.ShaderField(.PerPrimitive, 1)]
        tint:  F32x4
    }

    #[Swag.Shader(.Fragment)]
    func paintTints(#[Swag.StageInput] point: TintPoint)->F32x4 => [point.tint.x, point.tint.y, Swag.floor(point.place.x * 16) / 255, 1]

    struct SmoothPoint
    {
        #[Swag.ShaderField(.Smooth, 0)]
        place: F32x2
        #[Swag.ShaderField(.Smooth, 1)]
        tint:  F32x4
    }

    #[Swag.Shader(.Fragment)]
    func paintSmoothTints(#[Swag.StageInput] point: SmoothPoint)->F32x4 => [point.tint.x, point.tint.y, point.place.x, 1]

    struct PlainPoint
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4
    }

    struct NumberSide
    {
        #[Swag.ShaderField(.PrimitiveIndex)]
        number: s32
    }

    // Two triangles that share their first vertex and halve the view, each with its number.
    #[Swag.Shader(.Mesh), Swag.Workgroup(1)]
    func buildNumbers(_: MeshPush, vertices: *[4] PlainPoint, triangles: *[2] U32x3, sides: *[2] NumberSide)
    {
        Swag.Gpu.setMeshOutputs(4, 2)
        for i in 4_u32
        {
            (deref vertices)[i].position = [i == 1 or i == 2 ? 1.0_f32 : -1, i >= 2 ? 1.0_f32 : -1, 0, 1]
        }

        for i in 2_u32
        {
            (deref triangles)[i]    = [0, i + 1, i + 2]
            (deref sides)[i].number = cast(s32, 20 + i)
        }
    }

    #[Swag.Shader(.Fragment)]
    func paintNumber()->F32x4 => [cast(f32, Swag.Gpu.primitiveIndex()) / 255, 0, 0, 1]

    // Leaves the color of its last vertex without a value.
    #[Swag.Shader(.Mesh), Swag.Workgroup(3)]
    func buildUnset(_: MeshPush, vertices: *[3] ColorVertex, triangles: *[1] U32x3)
    {
        Swag.Gpu.setMeshOutputs(3, 1)
        let lane = Swag.Gpu.localInvocationIndex()
        (deref vertices)[lane].position = coverCorner(lane)
        if lane < 2
        {
            (deref vertices)[lane].color = splat4(1)
        }

        (deref triangles)[0] = [0, 1, 2]
    }

    #[Swag.Shader(.Vertex)]
    func placePlain()->ColorVertex => {coverCorner(Swag.Gpu.vertexIndex()), splat4(1)}

    """

const TriangleMesh       = #run testStage("buildTriangle", MeshSource)
const BandsTask          = #run testStage("launchBands", MeshSource)
const WideBandsTask      = #run testStage("launchWideBands", MeshSource)
const BandsMesh          = #run testStage("buildBands", MeshSource)
const MeshColorFragment  = #run testStage("paintColor", MeshSource)
const TintsMesh          = #run testStage("buildTints", MeshSource)
const TintsFragment      = #run testStage("paintTints", MeshSource)
const SmoothTintFragment = #run testStage("paintSmoothTints", MeshSource)
const NumbersMesh        = #run testStage("buildNumbers", MeshSource)
const NumbersFragment    = #run testStage("paintNumber", MeshSource)
const UnsetMesh          = #run testStage("buildUnset", MeshSource)
const PlainVertex        = #run testStage("placePlain", MeshSource)

// Returns the description of a mesh pipeline that culls nothing.
func meshPipeline(mesh, fragment: string, task: string = "")->PipelineDesc
{
    return {shaders: {task: task, mesh: mesh, fragment: fragment, name: "test.cpumesh"},
            cullMode: .None,
            depthTest: false,
            pushConstantBytes: MeshPushBytes}
}

// Submits what `record` draws into `target`, cleared to blue, and returns the image.
func drawMeshes(gpu: IDevice, target: TargetHandle, pipeline: PipelineHandle, push: MeshPush, record: func||(*CommandList))->Pixel.Image fail
{
    var commands: CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    record(ref commands)
    commands.endPass()
    discard try submitList(gpu, ref commands)
    return try Prism.readTarget(gpu, target)
}

// Requires that a call failed with `error`, whose message holds `text`.
func requireSays(error: Swag.Error, text: string)
{
    Swag.require(error.value() != null, text)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, text), message)
}

// Requires that the pixel `x`, `y` of an image holds `r`, `g` and `b`. Rows count from the bottom, which is
// the lowest clip ordinate.
func requireColor(image: *const Pixel.Image, x, y, r, g, b: u32)
{
    let color = image.pixelColor(cast(s32, x), cast(s32, image.height - 1 - y))
    Swag.require(color.r == r and color.g == g and color.b == b, Format.toString("pixel %, % is %, %, %", x, y, color.r, color.g, color.b))
}

// Requires that the image of a grid of `columns` by `rows` cells holds them.
func requireCells(image: *const Pixel.Image, columns, rows: u32)
{
    for y in 16_u32
    {
        for x in 16_u32
        {
            requireColor(image, x, y, (2 * x + 1) * columns / 32 + 1, (2 * y + 1) * rows / 32 + 1, 0)
        }
    }
}

// The device reports mesh shaders only when its options ask for them, and refuses what its limits or
// the interface of the stages do not allow.
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    Swag.require(features.meshShaders and
                 features.maxMeshOutputVertices == 256 and
                 features.maxMeshOutputPrimitives == 256)
    Swag.require(features.maxMeshWorkGroupInvocations == 128 and features.maxTaskWorkGroupInvocations == 128)
    Swag.require(features.maxTaskPayloadBytes == 16384 and features.maxMeshTaskGroups == 65535)

    var desc = meshPipeline(TriangleMesh, MeshColorFragment)
    let attributes: [1] VertexAttribute = [VertexAttribute{location: 0, format: .Float3}]
    desc.attributes = attributes
    var error: Swag.Error
    discard catch gpu.createPipeline(desc) into error
    requireSays(error, "a mesh pipeline reads no vertex attribute")

    discard catch gpu.createPipeline(meshPipeline(BandsMesh, MeshColorFragment, WideBandsTask)) into error
    requireSays(error, "a task workgroup has more than 128 invocations")

    discard catch gpu.createPipeline(meshPipeline(TintsMesh, SmoothTintFragment)) into error
    requireSays(error, "location 1 is per primitive in one of the mesh and fragment stages only")
}

// A mesh stage alone reads the tables, a task stage hands its mesh workgroups a payload, and indirect
// draws read their grids, and their count, from buffers.
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu:     IDevice  = device
    let target            = expect gpu.createTarget({width: 16, height: 16})
    let corners: [12] f32 = [-1, -1, 0, 1, 3, -1, 0, 1, -1, 3, 0, 1]
    let positions         = expect gpu.createBuffer(BufferDesc{size: 48, usage: .Storage}, bytesOf(corners))
    let entry             = expect gpu.createBufferDescriptor(positions, 0, 0)
    let triangle          = expect gpu.createPipeline(meshPipeline(TriangleMesh, MeshColorFragment))
    let bands             = expect gpu.createPipeline(meshPipeline(BandsMesh, MeshColorFragment, BandsTask))

    let yellow = expect drawMeshes(gpu, target, triangle, {color: {1, 1, 0, 1}, entry: entry.index}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    for i in 16_u32
    {
        requireColor(ref yellow, i, 15 - i, 255, 255, 0)
    }

    // Two task workgroups, each launching four mesh workgroups.
    let push = MeshPush{count: 4}
    let grid = expect drawMeshes(gpu, target, bands, push, func||(commands: *CommandList) { commands.drawMeshTasks(2) })
    requireCells(ref grid, 4, 2)

    // More vertices than the device hands to the rasterizer at once, in cells smaller than a pixel.
    let dense = expect drawMeshes(gpu, target, bands, {count: 112}, func||(commands: *CommandList) { commands.drawMeshTasks(176) })
    requireCells(ref dense, 112, 176)

    // A task stage that launches nothing, and an empty grid, draw nothing.
    let none = expect drawMeshes(gpu, target, bands, {}, func||(commands: *CommandList) { commands.drawMeshTasks(2) })
    requireColor(ref none, 8, 8, 0, 0, 255)
    let empty = expect drawMeshes(gpu, target, bands, push, func||(commands: *CommandList) { commands.drawMeshTasks(2, 0) })
    requireColor(ref empty, 8, 8, 0, 0, 255)

    // Two records, sixteen bytes apart; the last draw covers the one before.
    let records: [8] u32 = [4, 1, 1, 0, 2, 1, 1, 0]
    let counts:  [3] u32 = [0, 1, 9]
    let arguments        = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref records[0]), 32))
    let numbers          = expect gpu.createBuffer(BufferDesc{size: 12, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref counts[0]), 12))
    let indirect         = expect drawMeshes(gpu, target, bands, push, func|arguments|(commands: *CommandList) { commands.drawMeshTasksIndirect(arguments, 0, 2, 16) })
    requireCells(ref indirect, 4, 2)
    let zero = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 0, 2, 16) })
    requireColor(ref zero, 8, 8, 0, 0, 255)
    let one = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 4, 2, 16) })
    requireCells(ref one, 4, 4)
    let most = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 8, 2, 16) })
    requireCells(ref most, 4, 2)
}

// The fragment stage reads what each primitive gives once, beside the interpolated outputs of the
// vertices that the primitives share.
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let pipeline     = expect gpu.createPipeline(meshPipeline(TintsMesh, TintsFragment))
    let image        = expect drawMeshes(gpu, target, pipeline, {}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    for y in 16_u32
    {
        for x in 16_u32
        {
            let cell = x / 4
            // The diagonal of a cell of 4 by 16 pixels goes from its top left to its bottom right. No
            // pixel center lies on it.
            let second = (2 * (x & 3) + 1) * 4 + 2 * y + 1 > 32
            requireColor(ref image, x, y, cell + 1, second ? 2 : 1, x)
        }
    }
}

// The fragment stage reads the number that the mesh stage gives each primitive.
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let pipeline     = expect gpu.createPipeline(meshPipeline(NumbersMesh, NumbersFragment))
    let image        = expect drawMeshes(gpu, target, pipeline, {}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    for y in 16_u32
    {
        for x in 16_u32 where x != y
        {
            let second = y > x ? 1_u32 : 0
            requireColor(ref image, x, y, 20 + second, 0, 0)
        }
    }

    // A mesh stage that gives no number cannot feed a fragment stage that reads it.
    var error: Swag.Error
    discard catch gpu.createPipeline(meshPipeline(BandsMesh, NumbersFragment, BandsTask)) into error
    requireSays(error, "the fragment stage reads gl_PrimitiveID, which the mesh stage does not write")
}

// A submission fails when a mesh stage leaves an output without a value, when a draw does not match
// its pipeline, and when a grid exceeds the limit of the device.
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let unset        = expect gpu.createPipeline(meshPipeline(UnsetMesh, MeshColorFragment))
    let bands        = expect gpu.createPipeline(meshPipeline(BandsMesh, MeshColorFragment, BandsTask))
    let plain        = expect gpu.createPipeline({shaders: {PlainVertex, MeshColorFragment, name: "test.cpumesh"},
                                                  cullMode: .None,
                                                  depthTest: false,
                                                  pushConstantBytes: MeshPushBytes})
    var error: Swag.Error
    discard catch drawMeshes(gpu, target, unset, {}, func||(commands: *CommandList) { commands.drawMeshTasks(1) }) into error
    requireSays(error, "(Stage.Mesh)")
    requireSays(error, "ends without a value in component 0 of output location 0 of vertex 2")
    discard catch drawMeshes(gpu, target, plain, {}, func||(commands: *CommandList) { commands.drawMeshTasks(1) }) into error
    requireSays(error, "a mesh draw has no mesh pipeline")
    discard catch drawMeshes(gpu, target, bands, {}, func||(commands: *CommandList) { commands.draw(3) }) into error
    requireSays(error, "a mesh pipeline draws through drawMeshTasks")
    discard catch drawMeshes(gpu, target, bands, {}, func||(commands: *CommandList) { commands.drawMeshTasks(65536) }) into error
    requireSays(error, "a mesh draw launches 65536 by 1 by 1 workgroups")
    discard catch drawMeshes(gpu, target, bands, {count: 65536}, func||(commands: *CommandList) { commands.drawMeshTasks(1) }) into error
    requireSays(error, "a mesh draw launches 65536 by 1 by 1 workgroups")

    // The device draws again after each of them.
    let image = expect drawMeshes(gpu, target, bands, {count: 1}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    requireCells(ref image, 1, 1)
}
