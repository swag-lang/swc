#global private

using Core

struct ClaimConstants
{
    trace: TraceConstants
    extra: [4] u32
}

// Only a cell admitted to the refresh queue advances its timestamp.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        return
    }

    const CacheBytes = (131072 + 1 + 2 * 32768) * 16_u64
    let cache = expect gpu.createBuffer({size: CacheBytes, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(cache)
    let entry = expect gpu.createBufferDescriptor(cache, 0, 0)
    defer gpu.destroyDescriptor(entry)

    const ScreenSource  = #include("../../../src/renderer/screenspace/shaders/screenspace.glsl")
    const SurfaceSource = #include("../../../src/renderer/screenspace/shaders/gathersurface.glsl")
    var shader = String.from("#version 450\n#define TRACE_PASS_EXTRA\n#define TRACE_DIFFUSE_TRANSMISSION\n")
    shader += cast(string, RayScene.ShaderSource)
    shader += cast(string, ScreenSource)
    shader += """
        uvec4 probeVolumeTexel(uint index) { return uvec4(0u); }
        vec4 probeParams() { return vec4(0.0); }
        vec2 probeCascadeSpacing(uint cascade) { return vec2(1.0); }
        """
    shader += cast(string, SurfaceSource)
    shader += """
        layout(local_size_x = 1) in;
        void main()
        {
            const uint previous = (5u << 8u) | 9u;
            gatherCell(0u) = uvec4(11u, previous, 0u, 0u);
            gatherCell(1u) = uvec4(12u, previous, 0u, 0u);
            gatherCell(GatherCells) = uvec4(GatherClaims - 1u, 0u, 0u, 0u);

            TraceSurface surface;
            surface.position = vec3(1.0, 2.0, 3.0);
            surface.normal = vec3(0.0, 0.0, 1.0);
            surface.geometric = surface.normal;
            gatherClaim(0u, gatherCell(0u), 9.0, surface);
            gatherClaim(1u, gatherCell(1u), 9.0, surface);

            uint cell;
            TraceSurface admitted;
            bool queued = gatherClaimed(GatherClaims - 1u, cell, admitted);
            gatherCell(2u) = floatBitsToUint(vec4(queued && cell == 0u ? 1.0 : 0.0,
                float(gatherCellAge(gatherCell(0u).y)), float(gatherCellAge(gatherCell(1u).y)),
                float(gatherCell(1u).y & 255u)));
        }
        """
    let pipeline = expect gpu.createComputePipeline({shaders: {glslCompute: shader, name: "test.gatherClaim"},
                                                       pushConstantBytes: cast(u32, #sizeof(ClaimConstants))})
    defer gpu.destroyPipeline(pipeline)

    var constants: ClaimConstants
    constants.extra[1] = entry.index
    constants.extra[2] = 8
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(cache, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(cache, .ShaderWrite, .AnyRead))
    discard expect submitList(gpu, ref commands)

    let result = readFloats(gpu, cache, 2 * 16, 4)
    Swag.require(result[0] == 1 and result[1] == 0)
    Swag.require(result[2] == 3 and result[3] == 9, "an unqueued gather cell lost its refresh age")
}
