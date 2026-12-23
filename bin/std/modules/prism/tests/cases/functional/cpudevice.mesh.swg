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

// One triangle whose clip corners a storage buffer holds, in the pushed color.
const TriangleMesh = """
    #version 450
    layout(local_size_x = 1) in;
    layout(triangles, max_vertices = 3, max_primitives = 1) out;
    PRISM_PUSH_CONSTANTS { vec4 color; uint entry; uint count; } push;
    PRISM_BUFFER(MeshCorners) { vec4 corners[]; } PRISM_BUFFER_INSTANCE(meshCorners);
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(3, 1);
        for (uint corner = 0u; corner < 3u; ++corner)
        {
            gl_MeshVerticesEXT[corner].gl_Position = prismBuffer(meshCorners, push.entry).corners[corner];
            meshColor[corner] = push.color;
        }
        gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
    }
    """

// Launches one mesh workgroup for each of the pushed count of bands, from each task workgroup.
const BandsTask = """
    #version 450
    #extension GL_ARB_shader_draw_parameters : require
    layout(local_size_x = 1) in;
    PRISM_PUSH_CONSTANTS { vec4 color; uint entry; uint count; } push;
    struct Bands { uint count; uint row; uint rows; uint draw; };
    taskPayloadSharedEXT Bands bands;
    void main()
    {
        bands = Bands(push.count, gl_WorkGroupID.x, gl_NumWorkGroups.x, uint(gl_DrawIDARB));
        EmitMeshTasksEXT(push.count, 1u, 1u);
    }
    """

// Covers a cell of the view, its column the mesh workgroup and its row the task workgroup, with two
// triangles. The red channel tells the column, the green one the row and the blue one the draw.
const BandsMesh = """
    #version 450
    layout(local_size_x = 4) in;
    layout(triangles, max_vertices = 4, max_primitives = 2) out;
    struct Bands { uint count; uint row; uint rows; uint draw; };
    taskPayloadSharedEXT Bands bands;
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(4, 2);
        uint corner = gl_LocalInvocationID.x;
        uvec2 cell  = uvec2(gl_WorkGroupID.x, bands.row);
        vec2 place  = vec2(cell + uvec2(corner & 1u, corner >> 1)) / vec2(bands.count, bands.rows);
        gl_MeshVerticesEXT[corner].gl_Position = vec4(place * 2.0 - 1.0, 0.0, 1.0);
        meshColor[corner] = vec4(vec3(uvec3(cell, bands.draw) + 1u) / 255.0, 1.0);
        if (corner == 0u)
        {
            gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
            gl_PrimitiveTriangleIndicesEXT[1] = uvec3(1u, 3u, 2u);
        }
    }
    """

const MeshColorFragment = """
    #version 450
    layout(location = 0) in vec4 meshColor;
    layout(location = 0) out vec4 fragment;
    void main() { fragment = meshColor; }
    """

// Four cells side by side whose eight triangles share ten vertices, each triangle with a color of its
// own, and the third cell culled.
const TintsMesh = """
    #version 450
    layout(local_size_x = 10) in;
    layout(triangles, max_vertices = 10, max_primitives = 8) out;
    layout(location = 0) out vec2 meshPlace[];
    layout(location = 1) perprimitiveEXT out vec4 meshTint[];
    void main()
    {
        SetMeshOutputsEXT(10, 8);
        uint lane = gl_LocalInvocationID.x;
        vec2 place = vec2(float(lane >> 1) / 4.0, float(lane & 1u));
        gl_MeshVerticesEXT[lane].gl_Position = vec4(place * 2.0 - 1.0, 0.0, 1.0);
        meshPlace[lane] = place;
        if (lane < 8u)
        {
            gl_PrimitiveTriangleIndicesEXT[lane] = uvec3(lane, lane + 1u, lane + 2u);
            gl_MeshPrimitivesEXT[lane].gl_CullPrimitiveEXT = (lane >> 1) == 2u;
            meshTint[lane] = vec4(float((lane >> 1) + 1u) / 255.0, float((lane & 1u) + 1u) / 255.0, 0.0, 1.0);
        }
    }
    """

const TintsFragment = """
    #version 450
    #extension GL_EXT_mesh_shader : require
    layout(location = 0) in vec2 meshPlace;
    layout(location = 1) perprimitiveEXT in vec4 meshTint;
    layout(location = 0) out vec4 fragment;
    void main() { fragment = vec4(meshTint.xy, floor(meshPlace.x * 16.0) / 255.0, 1.0); }
    """

// Two triangles that share their first vertex and halve the view. Each has its layer and its viewport.
const LayersMesh = """
    #version 450
    layout(local_size_x = 1) in;
    layout(triangles, max_vertices = 4, max_primitives = 2) out;
    void main()
    {
        SetMeshOutputsEXT(4, 2);
        for (uint i = 0u; i < 4u; ++i)
            gl_MeshVerticesEXT[i].gl_Position = vec4(vec2(i == 1u || i == 2u, i >= 2u) * 2.0 - 1.0, 0.0, 1.0);
        for (uint i = 0u; i < 2u; ++i)
        {
            gl_PrimitiveTriangleIndicesEXT[i] = uvec3(0u, i + 1u, i + 2u);
            gl_MeshPrimitivesEXT[i].gl_PrimitiveID = int(20u + i);
            gl_MeshPrimitivesEXT[i].gl_Layer = int(3u + i);
            gl_MeshPrimitivesEXT[i].gl_ViewportIndex = int(7u - i);
        }
    }
    """

const LayersFragment = """
    #version 450
    layout(location = 0) out vec4 fragment;
    void main() { fragment = vec4(vec3(gl_PrimitiveID, gl_Layer, gl_ViewportIndex) / 255.0, 1.0); }
    """

// The pushed count of points of one pixel, on the diagonal of a view of sixteen pixels.
const PointsMesh = """
    #version 450
    layout(local_size_x = 1) in;
    layout(points, max_vertices = 16, max_primitives = 16) out;
    PRISM_PUSH_CONSTANTS { vec4 color; uint entry; uint count; } push;
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(push.count, push.count);
        for (uint i = 0u; i < push.count; ++i)
        {
            gl_MeshVerticesEXT[i].gl_Position = vec4((vec2(i) + 0.5) / 8.0 - 1.0, 0.0, 1.0);
            gl_MeshVerticesEXT[i].gl_PointSize = 1.0;
            gl_PrimitivePointIndicesEXT[i] = i;
            meshColor[i] = push.color;
        }
    }
    """

// Leaves the color of its last vertex without a value.
const UnsetMesh = """
    #version 450
    layout(local_size_x = 3) in;
    layout(triangles, max_vertices = 3, max_primitives = 1) out;
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(3, 1);
        uint lane = gl_LocalInvocationID.x;
        gl_MeshVerticesEXT[lane].gl_Position = vec4(lane == 1u ? 3.0 : -1.0, lane == 2u ? 3.0 : -1.0, 0.0, 1.0);
        if (lane < 2u)
            meshColor[lane] = vec4(1.0);
        gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
    }
    """

const PlainVertex = """
    #version 450
    layout(location = 0) out vec4 meshColor;
    void main()
    {
        gl_Position = vec4(gl_VertexIndex == 1 ? 3.0 : -1.0, gl_VertexIndex == 2 ? 3.0 : -1.0, 0.0, 1.0);
        meshColor = vec4(1.0);
    }
    """

// Opens a CPU device that runs mesh pipelines and checks its shaders.
func openMeshDevice()->*CpuDevice
{
    let cache  = Env.variable("PRISM_CPU_TEST_CACHE")
    let result = expect CpuDevice.open({cacheDirectory: cache.toString(), checkShaders: true, meshShaders: true})
    result.threads = Env.variable("PRISM_CPU_SERIAL").count == 0
    return result
}

// Returns the description of a mesh pipeline that culls nothing.
func meshPipeline(mesh, fragment: string, task: string = "")->PipelineDesc
{
    return {shaders: {glslTask: task, glslMesh: mesh, glslFragment: fragment, name: "test.cpumesh"},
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
    return try gpu.readTarget(target)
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

// Requires that the image of a grid of `columns` by `rows` cells holds them, as the draw `draw` left them.
func requireCells(image: *const Pixel.Image, columns, rows, draw: u32)
{
    for y in 16_u32
    {
        for x in 16_u32
        {
            requireColor(image, x, y, (2 * x + 1) * columns / 32 + 1, (2 * y + 1) * rows / 32 + 1, draw + 1)
        }
    }
}

// The device reports mesh shaders only when its options ask for them, and refuses what its limits or
// the interface of the stages do not allow.
#test
{
    let device = openMeshDevice()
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

    var large = String.from(BandsTask)
    large.replace("local_size_x = 1", "local_size_x = 43, local_size_y = 3")
    discard catch gpu.createPipeline(meshPipeline(BandsMesh, MeshColorFragment, large.toString())) into error
    requireSays(error, "a task workgroup has more than 128 invocations")

    var smooth = String.from(TintsFragment)
    smooth.replace("perprimitiveEXT in", "in")
    discard catch gpu.createPipeline(meshPipeline(TintsMesh, smooth.toString())) into error
    requireSays(error, "location 1 is per primitive in one of the mesh and fragment stages only")
}

// A mesh stage alone reads the tables, a task stage hands its mesh workgroups a payload, and indirect
// draws read their grids, and their count, from buffers.
#test
{
    let device = openMeshDevice()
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
    requireCells(ref grid, 4, 2, 0)

    // More vertices than the device hands to the rasterizer at once, in cells smaller than a pixel.
    let dense = expect drawMeshes(gpu, target, bands, {count: 112}, func||(commands: *CommandList) { commands.drawMeshTasks(176) })
    requireCells(ref dense, 112, 176, 0)

    // A task stage that launches nothing, and an empty grid, draw nothing.
    let none = expect drawMeshes(gpu, target, bands, {}, func||(commands: *CommandList) { commands.drawMeshTasks(2) })
    requireColor(ref none, 8, 8, 0, 0, 255)
    let empty = expect drawMeshes(gpu, target, bands, push, func||(commands: *CommandList) { commands.drawMeshTasks(2, 0) })
    requireColor(ref empty, 8, 8, 0, 0, 255)

    // Two records, sixteen bytes apart; the last draw covers the one before, and the draw index tells them.
    let records: [8] u32 = [4, 1, 1, 0, 2, 1, 1, 0]
    let counts:  [3] u32 = [0, 1, 9]
    let arguments        = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref records[0]), 32))
    let numbers          = expect gpu.createBuffer(BufferDesc{size: 12, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref counts[0]), 12))
    let indirect         = expect drawMeshes(gpu, target, bands, push, func|arguments|(commands: *CommandList) { commands.drawMeshTasksIndirect(arguments, 0, 2, 16) })
    requireCells(ref indirect, 4, 2, 1)
    let zero = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 0, 2, 16) })
    requireColor(ref zero, 8, 8, 0, 0, 255)
    let one = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 4, 2, 16) })
    requireCells(ref one, 4, 4, 0)
    let most = expect drawMeshes(gpu, target, bands, push, func|arguments, numbers|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, numbers, 8, 2, 16) })
    requireCells(ref most, 4, 2, 1)
}

// The fragment stage reads what each primitive gives once, beside the interpolated outputs of the
// vertices that the primitives share, and a culled primitive draws nothing.
#test
{
    let device = openMeshDevice()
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
            if cell == 2
            {
                requireColor(ref image, x, y, 0, 0, 255)
                continue
            }

            // The diagonal of a cell of 4 by 16 pixels goes from its top left to its bottom right. No
            // pixel center lies on it.
            let second = (2 * (x & 3) + 1) * 4 + 2 * y + 1 > 32
            requireColor(ref image, x, y, cell + 1, second ? 2 : 1, x)
        }
    }
}

// The fragment stage reads the number, the layer and the viewport that the mesh stage gives each primitive.
#test
{
    let device = openMeshDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let pipeline     = expect gpu.createPipeline(meshPipeline(LayersMesh, LayersFragment))
    let image        = expect drawMeshes(gpu, target, pipeline, {}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    for y in 16_u32
    {
        for x in 16_u32 where x != y
        {
            let second = y > x ? 1_u32 : 0
            requireColor(ref image, x, y, 20 + second, 3 + second, 7 - second)
        }
    }

    // A mesh stage that gives no number cannot feed a fragment stage that reads it.
    var error: Swag.Error
    discard catch gpu.createPipeline(meshPipeline(BandsMesh, LayersFragment, BandsTask)) into error
    requireSays(error, "the fragment stage reads gl_PrimitiveID, which the mesh stage does not write")
}

// A mesh stage draws points, one pixel each.
#test
{
    let device = openMeshDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let pipeline     = expect gpu.createPipeline(meshPipeline(PointsMesh, MeshColorFragment))
    let image        = expect drawMeshes(gpu, target, pipeline, {color: {1, 0, 0, 1}, count: 5}, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    for y in 16_u32
    {
        for x in 16_u32
        {
            let drawn = x == y and x < 5
            requireColor(ref image, x, y, drawn ? 255 : 0, 0, drawn ? 0 : 255)
        }
    }
}

// A submission fails when a mesh stage leaves an output without a value, when a draw does not match
// its pipeline, and when a grid exceeds the limit of the device.
#test
{
    let device = openMeshDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let unset        = expect gpu.createPipeline(meshPipeline(UnsetMesh, MeshColorFragment))
    let bands        = expect gpu.createPipeline(meshPipeline(BandsMesh, MeshColorFragment, BandsTask))
    let plain        = expect gpu.createPipeline({shaders: {glslVertex: PlainVertex, glslFragment: MeshColorFragment, name: "test.cpumesh"},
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
    requireCells(ref image, 1, 1, 0)
}
