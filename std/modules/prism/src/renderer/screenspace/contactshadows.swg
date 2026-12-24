#global internal

using Core, Core.Math

// Push constants of `shaders/contactshadow.comp`.
struct ContactShadowConstants
{
    view:        u32
    depth:       u32
    destination: u32
    reserved:    u32
    size:        [2] u32
    scale:       u32
    samples:     u32
    directionX:  f32
    directionY:  f32
    directionZ:  f32
    maxDistance: f32
    thickness:   f32
    strength:    f32
}

// Owns the screen-space contact-shadow pipeline and declares its per-frame graph pass.
#[Swag.NoCopy]
struct ScreenContactShadows
{
    pipeline: PipelineHandle
    prepared: bool
}

impl ScreenContactShadows
{
    private const CommonSource = #run shaderText(#include("shaders/screenspace.glsl"))
    private const ShadowSource = #run shaderText(#include("shaders/contactshadow.comp"))

    // Returns the compute stage of the pass.
    func source()->String
    {
        var result = String.from("#version 450\n")
        result += #run shaderText(#include("../shaders/depthguide.glsl"))
        result += CommonSource
        result += ShadowSource
        return result
    }

    // Creates the compute pipeline once, on a device that supports the screen-space passes.
    mtd prepare(device: IDevice) fail
    {
        if .prepared
        {
            return
        }

        let source = ScreenContactShadows.source()
        .pipeline = try device.createComputePipeline({shaders: {glslCompute: source, name: "contactshadow.comp"}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        .prepared = true
    }

    // Releases the compute pipeline created by `prepare`.
    mtd release(device: IDevice)
    {
        if not .prepared
        {
            return
        }

        device.destroyPipeline(.pipeline)
        .prepared = false
    }

    // Declares a short depth ray toward `direction` and returns its visibility texture.
    // `direction` is a world-space unit vector from a surface toward the directional light.
    mtd declare(graph: *RenderGraph, gbuffer: GraphResource, settings: ContactShadowSettings, direction: Vector3, viewIndex: u32, width, height: u32, dispatches: *Array!{ScreenDispatch})->GraphResource
        where ends dispatches
        where ends graph
    {
        if not .prepared or not settings.enabled or settings.strength <= 0 or settings.maxDistance <= 0
        {
            return {}
        }

        let size       = signalSize(settings.resolution, width, height)
        let visibility = graph.createTexture("contact shadows", {width: size.width, height: size.height, format: .Rg16Float, mipmaps: false, storage: true})
        let constants  = ContactShadowConstants{view: viewIndex,
                                                reserved: 0,
                                                size: [size.width, size.height],
                                                scale: size.scale,
                                                samples: Math.clamp(settings.samples, 1, 24),
                                                directionX: direction.x,
                                                directionY: direction.y,
                                                directionZ: direction.z,
                                                maxDistance: settings.maxDistance,
                                                thickness: Math.max(settings.thickness, 0.001),
                                                strength: Math.clamp(settings.strength, 0, 1)}
        var dispatch = ScreenDispatch.of(.pipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(ContactShadowConstants.depth), gbuffer, .Depth)
        dispatch.bind(#offsetof(ContactShadowConstants.destination), visibility, .Storage)
        let pass = graph.addPass("contact shadows", .Compute)
        graph.read(pass, gbuffer)
        graph.use(pass, gbuffer, .DepthRead)
        graph.write(pass, visibility)
        dispatches.add(dispatch)
        return visibility
    }
}
