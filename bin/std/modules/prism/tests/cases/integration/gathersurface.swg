#global private

using Core

struct ClaimConstants
{
    trace: TraceConstants
    extra: [4] u32
}

func gatherSurfaceResult(body: string, cacheBytes: u64)->Array!{f32}
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        return {}
    }

    let cache = expect gpu.createBuffer({size: cacheBytes, usage: .Storage | .CopySource}, [])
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
        uint probeLightingEdit() { return 0u; }
        vec2 probeCascadeSpacing(uint cascade) { return vec2(1.0); }
        """
    shader += cast(string, SurfaceSource)
    shader += "\nlayout(local_size_x = 1) in;\nvoid main() {\n"
    shader += body
    shader += "\n}\n"
    let pipeline = expect gpu.createComputePipeline({shaders: {glslCompute: shader, name: "test.gatherSurface"},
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

    return readFloats(gpu, cache, 2 * 16, 4)
}

// Only a cell admitted to the refresh queue advances its timestamp.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const CacheBytes = (131072 + 1 + 2 * 32768) * 16_u64
    let result = gatherSurfaceResult("""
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
        """, CacheBytes)
    if result.count == 0
    {
        return
    }

    Swag.require(result[0] == 1 and result[1] == 0)
    Swag.require(result[2] == 3 and result[3] == 9, "an unqueued gather cell lost its refresh age")
}

// Screen hits already carry the diffuse reflectance. No specular weight
// means no extra Fresnel loss, including on a fully diffuse scene hit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let result = gatherSurfaceResult("""
        TraceRandom rng = traceRandom(uvec2(0), 0u, 0u);
        TraceSurface s;
        s.diffuseTransmission = vec4(0.0);
        s.metallic = 0.0;
        s.roughness = 0.5;
        s.baseColor = vec3(0.96, 0.48, 0.24);
        s.specular = 0.0;
        vec3 diffuse = gatherScatter(s, rng);
        s.specular = 1.0;
        float full = gatherScatter(s, rng).r;
        gatherCell(2u) = floatBitsToUint(vec4(diffuse, full));
        """, 48)
    if result.count == 0
    {
        return
    }

    Swag.require(result[0] == 0.96_f32 and result[1] == 0.48_f32 and result[2] == 0.24_f32)
    Swag.require(Math.abs(result[3] - 0.96876) < 0.00001)
}

// At N.H = 1, D * pi * alpha squared must equal one, even at the
// minimum lobe width or when a normalized dot rounds one step high.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let result = gatherSurfaceResult("""
        float nh = uintBitsToFloat(floatBitsToUint(1.0) + 1u);
        float a = traceAlpha(0.0);
        float b = 0.005;
        gatherCell(2u) = floatBitsToUint(vec4(
            traceGgx(a, 1.0) * (TracePi * a * a),
            traceGgx(a, nh) * (TracePi * a * a),
            ggxDistribution(1.0, b) * (Pi * b * b),
            ggxDistribution(nh, b) * (Pi * b * b)));
        """, 48)
    if result.count == 0
    {
        return
    }

    for peak in result
    {
        Swag.require(Math.abs(peak - 1) < 0.0001)
    }
}
