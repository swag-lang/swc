#global private

using Core, Core.Math

// The push constants of the mesh test pipelines: a color, the buffer table entry of the corners
// of a triangle, and how many mesh workgroups the task stage launches.
struct MeshTestConstants
{
    color:     Vector4
    positions: u32
    halves:    u32
    unused:    [2] u32
}

// One triangle whose clip corners a storage buffer holds, drawn in the pushed color.
const TriangleMesh = """
    #version 450
    layout(local_size_x = 1) in;
    layout(triangles, max_vertices = 3, max_primitives = 1) out;
    PRISM_PUSH_CONSTANTS { vec4 color; uint positions; uint halves; } push;
    PRISM_BUFFER(MeshCorners) { vec4 corners[]; } PRISM_BUFFER_INSTANCE(meshCorners);
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(3, 1);
        for (uint corner = 0u; corner < 3u; ++corner)
        {
            gl_MeshVerticesEXT[corner].gl_Position = prismBuffer(meshCorners, push.positions).corners[corner];
            meshColor[corner] = push.color;
        }
        gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
    }
    """

// Launches one mesh workgroup per vertical band of the view, as many as the push constants say.
const BandsTask = """
    #version 450
    layout(local_size_x = 1) in;
    PRISM_PUSH_CONSTANTS { vec4 color; uint positions; uint halves; } push;
    taskPayloadSharedEXT uint bandCount;
    void main()
    {
        bandCount = push.halves;
        EmitMeshTasksEXT(push.halves, 1u, 1u);
    }
    """

// Covers band `gl_WorkGroupID.x` of the view with two triangles, red for the first band and lime
// for the others.
const BandsMesh = """
    #version 450
    layout(local_size_x = 4) in;
    layout(triangles, max_vertices = 4, max_primitives = 2) out;
    taskPayloadSharedEXT uint bandCount;
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(4, 2);
        uint  corner = gl_LocalInvocationID.x;
        float width  = 2.0 / float(bandCount);
        float x      = -1.0 + width * float(gl_WorkGroupID.x + (corner & 1u));
        float y      = (corner & 2u) != 0u ? 1.0 : -1.0;
        gl_MeshVerticesEXT[corner].gl_Position = vec4(x, y, 0.0, 1.0);
        meshColor[corner] = gl_WorkGroupID.x == 0u ? vec4(1.0, 0.0, 0.0, 1.0) : vec4(0.0, 1.0, 0.0, 1.0);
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

// Draws into `target` after clearing it to blue, with `record` recording the draw, and returns
// the colors of the left and right quarters of the middle row.
func drawMeshes(gpu: IDevice, target: TargetHandle, pipeline: PipelineHandle, constants: MeshTestConstants, record: func||(*CommandList))->{left: u32, right: u32}
{
    var commands: CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    record(ref commands)
    commands.endPass()
    discard expect submitList(gpu, ref commands)
    let image = expect gpu.readTarget(target)
    return {image.pixelColor(4, 8).argb, image.pixelColor(12, 8).argb}
}

// A device with mesh shaders reports their limits and draws with task and mesh stages: a mesh
// stage alone reads a storage buffer of the tables, a task stage hands its mesh workgroups a
// payload, and the indirect draws read their grid, and their count, from buffers. A device without
// them refuses a mesh pipeline. The validation layer reports nothing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.meshShaders
    {
        var error: Swag.Error
        discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment}}) into error
        Swag.require(error.value() != null)
        return
    }

    // The forward cluster path draws up to 64 triangles of 192 corners per mesh workgroup.
    Swag.require(features.maxMeshOutputVertices >= 192 and features.maxMeshOutputPrimitives >= 64)
    Swag.require(features.maxMeshWorkGroupInvocations >= 64 and features.maxTaskWorkGroupInvocations >= 32)
    Swag.require(features.maxTaskPayloadBytes >= 1024 and features.maxMeshTaskGroups >= 65535)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let corners: [12] f32 = [-1, -1, 0, 1,
                             3, -1, 0, 1,
                             -1, 3, 0, 1]
    let positions = expect gpu.createBuffer(BufferDesc{size: 48, usage: .Storage}, bytesOf(corners))
    defer gpu.destroyBuffer(positions)
    let entry = expect gpu.createBufferDescriptor(positions, 0, 0)
    defer gpu.destroyDescriptor(entry)

    let triangle = expect gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(triangle)
    let bands = expect gpu.createPipeline({shaders: {glslTask: BandsTask, glslMesh: BandsMesh, glslFragment: MeshColorFragment},
                                           cullMode: .None,
                                           depthTest: false,
                                           pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(bands)

    // A mesh pipeline reads no vertex attribute.
    var refused: Swag.Error
    discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment},
                                      attributes: [VertexAttribute{location: 0, format: .Float3}]}) into refused
    Swag.require(refused.value() != null)

    // The mesh stage alone covers the view with the triangle of the buffer.
    let yellow = MeshTestConstants{color: {1, 1, 0, 1}, positions: entry.index}
    let direct = drawMeshes(gpu, target, triangle, yellow, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(direct.left == Pixel.Argb.Yellow and direct.right == Pixel.Argb.Yellow)

    // The task stage launches one mesh workgroup per band.
    var split = yellow
    split.halves = 2
    let halves = drawMeshes(gpu, target, bands, split, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(halves.left == Pixel.Argb.Red and halves.right == Pixel.Argb.Lime)
    split.halves = 1
    let whole = drawMeshes(gpu, target, bands, split, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(whole.left == Pixel.Argb.Red and whole.right == Pixel.Argb.Red)

    // Indirect grids, then a count of zero, which draws nothing, and of one.
    let grid: [4] u32 = [1, 1, 1, 0]
    let zero: [1] u32 = [0]
    let one:  [1] u32 = [1]
    let arguments = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref grid[0]), 16))
    let none      = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref zero[0]), 4))
    let single    = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref one[0]), 4))
    defer
    {
        gpu.destroyBuffer(arguments)
        gpu.destroyBuffer(none)
        gpu.destroyBuffer(single)
    }

    split.halves = 2
    let indirect = drawMeshes(gpu, target, bands, split, func|arguments|(commands: *CommandList) { commands.drawMeshTasksIndirect(arguments, 0, 1) })
    Swag.require(indirect.left == Pixel.Argb.Red and indirect.right == Pixel.Argb.Lime)
    let counted = drawMeshes(gpu, target, bands, split, func|arguments, single|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, single, 0, 1) })
    Swag.require(counted.left == Pixel.Argb.Red and counted.right == Pixel.Argb.Lime)
    let skipped = drawMeshes(gpu, target, bands, split, func|arguments, none|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, none, 0, 1) })
    Swag.require(skipped.left == Pixel.Argb.Blue and skipped.right == Pixel.Argb.Blue)
}
