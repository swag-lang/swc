#global internal

using Core, Core.Math

// Push constants of the injection variant of `shaders/volumetricfog.comp`.
struct FogInjectConstants
{
    view:         u32
    depth:        u32
    destination:  u32
    history:      u32
    size:         [2] u32
    slices:       u32
    historyValid: u32
    medium:       Vector4     // Density, base height, height falloff, anisotropy.
    sun:          Vector4     // Unit direction toward the sun, then the far depth of the volume.
    sunRadiance:  Vector4     // Scattered share of the sun's illuminance, then the noise strength.
    ambient:      Vector4     // Irradiance texture entry as bits, scattered share of its average radiance, unused, temporal blend.
    shadow:       [4] u32     // Light data buffer entry, first cascade view, cascades then directional slot in the high half, shadow atlas entry; zeros for none.
}

// Push constants of the integration variant of `shaders/volumetricfog.comp`.
struct FogIntegrateConstants
{
    view:        u32
    source:      u32
    destination: u32
    slices:      u32
    size:        [2] u32
    far:         f32
    padding:     u32
}

// Push constants of the composite variant of `shaders/volumetricfog.comp`.
struct FogComposeConstants
{
    sceneColor:  u32
    fog:         u32
    destination: u32
    depth:       u32
    view:        u32
    slices:      u32
    size:        [2] u32
    far:         f32
}

#assert(#sizeof(FogInjectConstants) == 112)
#assert(#sizeof(FogIntegrateConstants) == 32)
#assert(#sizeof(FogComposeConstants) == 36)

const VolumetricFogSource = #include("shaders/volumetricfog.comp")

// Defines of the three pipelines of `shaders/volumetricfog.comp`, in the order of
// [[ScreenSpaceLighting.fogPipelines]].
const FogVariants: [3] string = ["#define FOG_INJECT\n", "#define FOG_INTEGRATE\n", "#define FOG_COMPOSE\n"]

// The light the volumetric fog scatters: the sun, or the strongest directional light, and the sky.
struct FogLighting
{
    towardSun:   Vector3     // Unit direction toward the sun.
    sunRadiance: Vector3     // Illuminance of the sun, zero for none.
    sky:         maybe *const Environment     // Environment whose average radiance lights the medium from every side; null for none.
    shadow:      FogSunShadow
}

// The cascades of the sun's shadow in the shadow atlas, which the fog reads to shadow the sun.
// Without them, the fog tests the sun against the visible depth.
struct FogSunShadow
{
    atlas:      GraphResource     // The atlas, read after the shadow passes draw it; invalid for none.
    atlasEntry: u32     // Its entry in the texture table.
    lightData:  u32     // Entry of the light data buffer, whose shadow views place the cascades.
    firstView:  u32     // First shadow view of the sun.
    cascades:   u32     // Shadow views of the sun.
    slot:       u32     // Index of the sun among the directional lights, which gives its cascade splits.
}

impl ScreenSpaceLighting
{
    // Declares the volumetric fog of a frame of `width` by `height` scene pixels: the lit cells of
    // the frustum volume, blended with their reprojected history, their front-to-back integration,
    // and its composite over `sceneColor`. Returns the fogged scene color, or `sceneColor` when the
    // fog is off.
    mtd declareVolumetricFog(device: IDevice, graph: *RenderGraph, sceneColor: GraphResource, gbuffer: GraphResource, settings: VolumetricFogSettings, lighting: FogLighting, width, height: u32, historyValid: bool, recorders: *Array!{IRenderPass})->GraphResource fail
    {
        if not settings.enabled or not gbuffer.isValid()
        {
            return sceneColor
        }

        let tile    = Math.clamp(settings.tileSize, 4_u32, 32_u32)
        let slices  = Math.clamp(settings.slices, 16_u32, 128_u32)
        let columns = Math.max((width + tile - 1) / tile, 1_u32)
        let rows    = Math.max((height + tile - 1) / tile, 1_u32)
        let far     = Math.max(settings.maxDistance, 0.01)
        let volume  = TextureDesc{width: columns, height: rows, depth: slices, dimension: .Texture3D,
                                  format: .Rgba16Float, mipmaps: false, storage: true}

        // Light scattered rather than absorbed: the albedo's share of the extinction.
        let albedo = Math.clamp(settings.albedo, 0, 1)
        let sun    = lighting.sunRadiance * albedo
        var ambient: f32
        var entry:   u32
        if let sky = lighting.sky
        {
            ambient = albedo * Math.max(settings.ambient, 0) * sky.intensity
            if ambient > 0
            {
                entry = try .fogIrradianceIndex(device, sky.irradiance)
            }
        }

        let history = graph.createHistory("volumetric fog", volume)
        let valid   = historyValid and graph.isHistoryValid(history.previous)
        var inject  = FogInjectConstants{view: .viewDescriptor.index,
                                         size: [columns, rows],
                                         slices: slices,
                                         historyValid: cast(u32, valid),
                                         medium: {Math.max(settings.density, 0), settings.baseHeight,
                                                  Math.max(settings.heightFalloff, 0), Math.clamp(settings.anisotropy, -0.95, 0.95)},
                                         sun: {lighting.towardSun.x, lighting.towardSun.y, lighting.towardSun.z, far},
                                         sunRadiance: {sun.x, sun.y, sun.z, Math.clamp(settings.noiseStrength, 0, 1)},
                                         ambient: {cast #bit (f32, entry), ambient, 0, Math.clamp(settings.temporalBlend, 0, 1)}}
        let shadow = lighting.shadow
        if shadow.atlas.isValid() and shadow.cascades
        {
            inject.shadow = [shadow.lightData, shadow.firstView, shadow.cascades | (shadow.slot << 16), shadow.atlasEntry]
        }

        .fogDispatches[0]         = ScreenDispatch.of(.fogPipelines[0], inject, columns, rows)
        .fogDispatches[0].groupsZ = slices
        .fogDispatches[0].bind(#offsetof(FogInjectConstants.depth), gbuffer, .Depth)
        .fogDispatches[0].bind(#offsetof(FogInjectConstants.destination), history.current, .Storage)
        if valid
        {
            .fogDispatches[0].bind(#offsetof(FogInjectConstants.history), history.previous, .Texture)
        }

        let injecting = graph.addPass("volumetric fog", .Compute)
        graph.read(injecting, gbuffer)
        graph.use(injecting, gbuffer, .DepthRead)
        if inject.shadow[0]
        {
            graph.read(injecting, shadow.atlas)
        }

        if valid
        {
            graph.read(injecting, history.previous)
        }

        graph.write(injecting, history.current)
        recorders.add(ref .fogDispatches[0])

        let integrated  = graph.createTexture("volumetric fog integration", volume)
        let integration = FogIntegrateConstants{view: .viewDescriptor.index, slices: slices, size: [columns, rows], far: far}
        .fogDispatches[1] = ScreenDispatch.of(.fogPipelines[1], integration, columns, rows)
        .fogDispatches[1].bind(#offsetof(FogIntegrateConstants.source), history.current, .Texture)
        .fogDispatches[1].bind(#offsetof(FogIntegrateConstants.destination), integrated, .Storage)

        let integrating = graph.addPass("volumetric fog integration", .Compute)
        graph.read(integrating, history.current)
        graph.write(integrating, integrated)
        recorders.add(ref .fogDispatches[1])

        let fogged = graph.createTexture("volumetric fog composite", {width: width, height: height,
                                                                      format: .Rgba16Float, mipmaps: false,
                                                                      storage: true})
        let composite = FogComposeConstants{view: .viewDescriptor.index, slices: slices, size: [width, height], far: far}
        .fogDispatches[2] = ScreenDispatch.of(.fogPipelines[2], composite, width, height)
        .fogDispatches[2].bind(#offsetof(FogComposeConstants.sceneColor), sceneColor, .Color)
        .fogDispatches[2].bind(#offsetof(FogComposeConstants.fog), integrated, .Texture)
        .fogDispatches[2].bind(#offsetof(FogComposeConstants.destination), fogged, .Storage)
        .fogDispatches[2].bind(#offsetof(FogComposeConstants.depth), gbuffer, .Depth)

        let composing = graph.addPass("volumetric fog composite", .Compute)
        graph.read(composing, sceneColor)
        graph.read(composing, integrated)
        graph.read(composing, gbuffer)
        graph.use(composing, gbuffer, .DepthRead)
        graph.write(composing, fogged)
        recorders.add(ref .fogDispatches[2])
        return fogged
    }

    // Returns the table entry of the irradiance texture `texture`, made once for each texture.
    private mtd fogIrradianceIndex(device: IDevice, texture: TextureHandle)->u32 fail
    {
        if .fogIrradiance.id != texture.id or not .fogIrradianceEntry.isValid()
        {
            let descriptor = try device.createTextureDescriptor(texture)
            device.destroyDescriptor(.fogIrradianceEntry)
            .fogIrradiance      = texture
            .fogIrradianceEntry = descriptor
        }

        return .fogIrradianceEntry.index
    }

    // Forgets the descriptor of the irradiance texture `texture`, before the texture is released.
    mtd forgetFogIrradiance(device: IDevice, texture: TextureHandle)
    {
        if .fogIrradiance.id == texture.id
        {
            device.destroyDescriptor(.fogIrradianceEntry)
            .fogIrradiance      = {}
            .fogIrradianceEntry = {}
        }
    }
}
