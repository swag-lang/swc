#global internal

using Core, Core.Math

// Push constants of the debug views of the probe volume: see `shaders/probedebug.glsl`.
struct ProbeDebugConstants
{
    viewProjection: Matrix4x4
    volume:         u32
    view:           u32
    exposure:       f32
    radius:         f32
    bounds:         u32
}

// Draws the debug view of [[GlobalIlluminationSettings.debugView]] over the opaque scene: the
// spheres shaded by probe irradiance or state, an atlas stretched over the frame, or the bounds
// of the software instance hierarchy. Its colors go through the tone mapping of the frame.
//
// One pipeline draws every view, tested against depth and writing it: the atlases lie at the near
// plane, so their depth also keeps the transparent pass, which runs after this one, from drawing
// over them. A pipeline without the depth test writes no depth, and the transparent surfaces
// then cover the atlases.
#[Swag.NoCopy]
struct ProbeDebug
{
    pipeline:  PipelineHandle     // Tested against depth: the atlases are drawn at the near plane.
    color:     GraphResource      // The scene color the pass draws into.
    constants: ProbeDebugConstants
    vertices:  u32
}

impl ProbeDebug
{
    private const CommonSource   = #run shaderText(#include("shaders/probedebug.glsl"))
    private const ProbesSource   = #run shaderText(#include("shaders/probes.glsl"))
    private const VertexSource   = #run shaderText(#include("shaders/probedebug.vert"))
    private const FragmentSource = #run shaderText(#include("shaders/probedebug.frag"))

    // Vertices of a probe's sphere: ProbeDebugVertices of `shaders/probedebug.glsl`.
    const SphereVertices = 8_u32 * 6 * 6

    // Fraction of a cascade's spacing a probe's sphere spans as its radius.
    const SphereRadius = 0.15_f32

    // Releases the pipeline.
    mtd release(device: IDevice)
    {
        if .pipeline.isValid()
        {
            device.destroyPipeline(.pipeline)
        }

        .pipeline = {}
    }

    // Adds the pass that draws `view` of the volume of `probes` over `color` to `graph`, with the
    // view of `viewProjection` and the colors scaled by `exposure`. The pass reads the resources
    // `read` of the volume. Compiles the pipeline on `device` the first time.
    mtd declare(device: IDevice, graph: *RenderGraph, recorders: *Array!{IRenderPass}, probes: *const GlobalIllumination, read: ProbeResources, view: ProbeDebugView, color: GraphResource, viewProjection: Matrix4x4, exposure: f32, scene: *const RayScene) fail
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        if view == .None or not probes.active
        {
            return
        }

        if view == .InstanceBvh and (not scene.tlasNodeArray.buffer.isValid() or scene.instances.isEmpty())
        {
            return
        }

        if not .pipeline.isValid()
        {
            var vertex = String.from("#version 450\n")
            vertex += CommonSource
            vertex += ProbesSource
            var fragment = vertex
            vertex    += VertexSource
            fragment  += FragmentSource
            .pipeline = try device.createPipeline({shaders: {vertex, fragment, name: "probedebug.frag"}, cullMode: .None, pushConstantBytes: cast(u32, #sizeof(ProbeDebugConstants))})
        }

        .color     = color
        .constants = {viewProjection: viewProjection, volume: probes.probeVolumeIndex(), view: cast(u32, view), exposure: exposure, radius: SphereRadius}
        .vertices  = 3
        if view == .Probes or view == .ProbeState
        {
            .vertices = probes.volume.probeCount() * SphereVertices
        }

        let pass = graph.addPass("probe debug")
        graph.read(pass, color)
        graph.write(pass, color)
        if view == .InstanceBvh
        {
            .constants.bounds = scene.tlasNodeArray.descriptor.index
            .vertices         = cast(u32, scene.tlasNodes.count) * 36
            let bounds = graph.importBuffer("debug instance bounds", scene.tlasNodeArray.buffer)
            graph.read(pass, bounds)
        }
        else
        {
            graph.read(pass, read.irradiance)
            graph.read(pass, read.visibility)
            graph.read(pass, read.data)
        }

        recorders.add(me)
    }
}

impl IRenderPass for ProbeDebug
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.resumePass(graph.target(.color))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(.constants)
        commands.draw(.vertices)
        commands.endPass()
    }
}
