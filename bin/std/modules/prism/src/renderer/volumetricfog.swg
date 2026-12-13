#global internal

using Core, Core.Math

// Push constants of `shaders/volumetricfog.comp`.
struct VolumetricFogConstants
{
    view:           u32
    depth:          u32
    destination:    u32
    history:        u32
    size:           [2] u32
    historyValid:   u32
    steps:          u32
    density:        f32
    baseHeight:     f32
    heightFalloff:  f32
    anisotropy:     f32
    maxDistance:    f32
    noiseStrength:  f32
    temporalBlend:  f32
    padding:        u32
    sunDirection:   Vector4
    sunRadiance:    Vector4
}

// Push constants of `shaders/fogcompose.comp`.
struct FogCompositeConstants
{
    sceneColor: u32
    fog:        u32
    destination:u32
    depth:      u32
    view:       u32
    padding:    u32
    size:       [2] u32
}

#assert(#sizeof(VolumetricFogConstants) == 96)
#assert(#sizeof(FogCompositeConstants) == 32)

const VolumetricFogSource = #include("shaders/volumetricfog.comp")
const FogCompositeSource  = #include("shaders/fogcompose.comp")

impl ScreenSpaceLighting
{
    // Integrates participating media at a reduced resolution and temporally reconstructs the
    // scattering and transmittance before compositing it over the linear scene color.
    mtd declareVolumetricFog(graph: *RenderGraph, sceneColor: GraphResource, gbuffer: GraphResource,
                             settings: VolumetricFogSettings, sunDirection, sunRadiance: Vector4,
                             width, height: u32, historyValid: bool,
                             recorders: *Array!{IRenderPass})->GraphResource
    {
        if not settings.enabled or not gbuffer.isValid()
        {
            return sceneColor
        }

        let divisor = settings.resolution == .Quarter ? 4_u32 : settings.resolution == .Half ? 2_u32 : 1_u32
        let fogWidth  = Math.max((width + divisor - 1) / divisor, 1_u32)
        let fogHeight = Math.max((height + divisor - 1) / divisor, 1_u32)
        let history   = graph.createHistory("volumetric fog", {width: fogWidth, height: fogHeight,
                                                                 format: .Rgba16Float, mipmaps: false,
                                                                 storage: true})
        let valid = historyValid and graph.isHistoryValid(history.previous)
        let fogConstants = VolumetricFogConstants{view: .viewDescriptor.index,
                                                  size: [fogWidth, fogHeight],
                                                  historyValid: cast(u32, valid),
                                                  steps: Math.clamp(settings.steps, 8_u32, 96_u32),
                                                  density: Math.max(settings.density, 0),
                                                  baseHeight: settings.baseHeight,
                                                  heightFalloff: Math.max(settings.heightFalloff, 0),
                                                  anisotropy: Math.clamp(settings.anisotropy, -0.95, 0.95),
                                                  maxDistance: Math.max(settings.maxDistance, 0.01),
                                                  noiseStrength: Math.clamp(settings.noiseStrength, 0, 1),
                                                  temporalBlend: Math.clamp(settings.temporalBlend, 0, 1),
                                                  sunDirection: sunDirection,
                                                  sunRadiance: sunRadiance}
        .volumetricDispatch = ScreenDispatch.of(.volumetricPipeline, fogConstants, fogWidth, fogHeight)
        .volumetricDispatch.bind(#offsetof(VolumetricFogConstants.depth), gbuffer, .Depth)
        .volumetricDispatch.bind(#offsetof(VolumetricFogConstants.destination), history.current, .Storage)
        if valid
        {
            .volumetricDispatch.bind(#offsetof(VolumetricFogConstants.history), history.previous, .Texture)
        }

        let integrate = graph.addPass("volumetric fog", .Compute)
        graph.read(integrate, gbuffer)
        graph.use(integrate, gbuffer, .DepthRead)
        if valid
        {
            graph.read(integrate, history.previous)
        }

        graph.write(integrate, history.current)
        recorders.add(ref .volumetricDispatch)

        let fogged = graph.createTexture("volumetric fog composite", {width: width, height: height,
                                                                      format: .Rgba16Float, mipmaps: false,
                                                                      storage: true})
        let composite = FogCompositeConstants{view: .viewDescriptor.index, size: [width, height]}
        .fogCompositeDispatch = ScreenDispatch.of(.fogCompositePipeline, composite, width, height)
        .fogCompositeDispatch.bind(#offsetof(FogCompositeConstants.sceneColor), sceneColor, .Color)
        .fogCompositeDispatch.bind(#offsetof(FogCompositeConstants.fog), history.current, .Texture)
        .fogCompositeDispatch.bind(#offsetof(FogCompositeConstants.destination), fogged, .Storage)
        .fogCompositeDispatch.bind(#offsetof(FogCompositeConstants.depth), gbuffer, .Depth)
        let compositePass = graph.addPass("volumetric fog composite", .Compute)
        graph.read(compositePass, sceneColor)
        graph.read(compositePass, history.current)
        graph.read(compositePass, gbuffer)
        graph.use(compositePass, gbuffer, .DepthRead)
        graph.write(compositePass, fogged)
        recorders.add(ref .fogCompositeDispatch)
        return fogged
    }
}
