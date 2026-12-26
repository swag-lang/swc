#global internal

using Core, Core.Math

// Owns the screen-space contact-shadow pipeline and declares its per-frame graph pass.
#[Swag.NoCopy]
struct ScreenContactShadows
{
    pipelines: [2] PipelineHandle
}

impl ScreenContactShadows
{
    private const CommonSource = #run shaderText(#include("shaders/screenspace.glsl"))
    private const ShadowSource = #run shaderText(#include("shaders/contactshadow.comp"))

    private const FastSwag    = #run screenShader("traceContactShadow", "contactshadow.swg", #include("shaders/contactshadow.swg"), [0])
    private const RefinedSwag = #run screenShader("traceContactShadow", "contactshadow.swg", #include("shaders/contactshadow.swg"), [1])

    // Builds the selected GLSL specialization.
    func source(refined: bool = false)->String
    {
        var source = String.from("#version 450\n")
        if refined
        {
            source += "#define REFINE_CONTACT_HITS\n"
        }
        source += #run shaderText(#include("../shaders/depthguide.glsl"))
        source += CommonSource
        source += ShadowSource
        return source
    }

    // The fast stage has no refinement code.
    func shaders(glsl: string, refined: bool = false)->ShaderSources
    {
        return {glslCompute: glsl, swagCompute: refined ? RefinedSwag : FastSwag,
                name: refined ? "contactshadow.refined.comp" : "contactshadow.comp"}
    }

    mtd const isPrepared()->bool => .pipelines[0].isValid() or .pipelines[1].isValid()

    // Creates the requested pipeline on first use.
    mtd prepare(device: IDevice, refined: bool) fail
    {
        let handle = ref .pipelines[cast(u32, refined)]
        if not handle.isValid()
        {
            let glsl     = ScreenContactShadows.source(refined)
            deref handle = try device.createComputePipeline({shaders: ScreenContactShadows.shaders(glsl, refined), pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }
    }

    // Releases every pipeline that was used by this view.
    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            if pipeline.isValid()
            {
                device.destroyPipeline(pipeline)
                deref pipeline = {}
            }
        }
    }

    // Declares a short depth ray toward `direction` and returns its visibility texture.
    // `direction` is a world-space unit vector from a surface toward the directional light.
    mtd declare(graph: *RenderGraph, gbuffer: GraphResource, settings: ContactShadowSettings, direction: Vector3, viewIndex: u32, width, height: u32, dispatches: *Array!{ScreenDispatch})->GraphResource
        where ends dispatches
        where ends graph
    {
        let pipeline = .pipelines[cast(u32, settings.refineIntersections)]
        if not pipeline.isValid() or not settings.enabled or settings.strength <= 0 or settings.maxDistance <= 0
        {
            return {}
        }

        let size       = signalSize(settings.resolution, width, height)
        let visibility = graph.createTexture("contact shadows", {width: size.width, height: size.height, format: .Rg16Float, mipmaps: false, storage: true})
        let constants  = Shading.ContactShadowPush{view: viewIndex,
                                                   viewFraction: Math.saturate(settings.viewFraction),
                                                   size: [size.width, size.height],
                                                   scale: size.scale,
                                                   samples: Math.clamp(settings.samples, 1, 24),
                                                   directionX: direction.x,
                                                   directionY: direction.y,
                                                   directionZ: direction.z,
                                                   maxDistance: settings.maxDistance,
                                                   thickness: Math.max(settings.thickness, 0.001),
                                                   strength: Math.clamp(settings.strength, 0, 1)}
        var dispatch = ScreenDispatch.of(pipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(Shading.ContactShadowPush.depth), gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.ContactShadowPush.destination), visibility, .Storage)
        let pass = graph.addPass("contact shadows", .Compute)
        graph.read(pass, gbuffer)
        graph.use(pass, gbuffer, .DepthRead)
        graph.write(pass, visibility)
        dispatches.add(dispatch)
        return visibility
    }
}
