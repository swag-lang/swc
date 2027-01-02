#global #[Swag.StrictSafety]
#global internal

using Core

#assert(Shading.SurfaceKey.FeatureShift == ShaderKey.FeatureShift)
#assert(Shading.SurfaceKey.AlphaShift == ShaderKey.AlphaShift)
#assert(Shading.SurfaceKey.Fiber == ShaderKey.FiberBit)
#assert(Shading.SurfaceKey.CapturesVisibility == ShaderKey.VisibilityBit)
#assert(cast(u32, Shading.SurfaceMap.Opacity) == cast(u32, TextureSlot.Opacity))
#assert(Shading.ReflectionMapIndex == cast(u32, TextureSlot.Reflection))
#assert(Shading.FirstShaderTexture == cast(u32, TextureSlot.ShaderColor0))
#assert(cast(u32, Shading.SurfaceMap.ShaderColor1) == cast(u32, TextureSlot.ShaderColor1))
#assert(cast(u32, Shading.SurfaceMap.ShaderData0) == cast(u32, TextureSlot.ShaderData0))
#assert(cast(u32, Shading.SurfaceMap.ShaderData1) == cast(u32, TextureSlot.ShaderData1))
#assert(Shading.MaterialTextureCount == TextureSlotCount)
#assert(cast(u64, Shading.SurfacePass.VisibilityResolve) == cast(u64, ShadingPass.VisibilityResolve))
#assert(cast(u32, Shading.SurfaceAlpha.Blend) == cast(u32, AlphaMode.Blend))
#assert(Shading.TaskClusters == MeshClusterTable.TaskClusters)

// Defaults for the host module's shared shader declarations. A stage embeds its own options.
namespace Shading
{
    const HasDrawRecordPages  = true
    const HasVirtualBaseColor = false
    const HasMaterialShader   = false
    const HasMaterialDisplacement = false
}

// The files of the forward passes.
const SwagSurface                      = #run surfaceFiles()
private const SwagDirectSurface        = #run surfaceFiles(drawPages: false)
private const SwagVirtualSurface       = #run surfaceFiles(virtualBaseColor: true)
private const SwagDirectVirtualSurface = #run surfaceFiles(drawPages: false, virtualBaseColor: true)

private func surfaceFiles(drawPages = true, virtualBaseColor = false)->ShaderFiles
{
    let options = Format.toString("""
        #global internal
        #global namespace Shading
        const HasDrawRecordPages  = %
        const HasVirtualBaseColor = %
        const HasMaterialShader   = false
        const HasMaterialDisplacement = false
        """, drawPages, virtualBaseColor)

    return joined([SwagCommon,
                   SwagBrdf,
                   SwagIbl,
                   SwagAuthoredLighting,
                   SwagMaterialData,
                   SwagFrame,
                   swagGeneratedFile("surface-options.swg", options.toString()),
                   swagFile("surface.swg", #include("../shaders/surface.swg")),
                   swagFile("windvertex.swg", #include("../shaders/windvertex.swg")),
                   virtualBaseColor ? Streaming.SwagVirtualTextureSampling : [],
                   swagFile("material.swg", #include("../shaders/material.swg")),
                   swagFile("volume.swg", #include("../shaders/volume.swg")),
                   swagFile("forward.swg", #include("../shaders/forward.swg")),
                   swagFile("shadowfilter.swg", #include("../shaders/shadowfilter.swg"))])
}

// The files of the vertices that a shader decodes from the packed pages of clusters, and of the ones that joints and morph targets move,
// after those of [[SwagSurface]].
private const SwagPagedVertex    = #run swagFile("pagedvertex.swg", #include("../shaders/pagedvertex.swg"))
private const SwagDeformedVertex = #run swagFile("deformedvertex.swg", #include("../shaders/deformedvertex.swg"))

// The files of the task and mesh stages, after those of [[SwagSurface]].
private const SwagMeshlets = #run meshletFiles()

private func meshletFiles()->ShaderFiles
{
    return joined([ClusterPagePool.SwagFile,
                   SwagPagedVertex,
                   Renderer.SwagCutRecords,
                   swagFile("meshlets.swg", #include("../shaders/meshlets.swg"))])
}

// The resolve of the visibility buffer, which decodes the same pages, after the files that shade the surfaces.
private const SwagResolve = #run swagFile("visibilityresolve.swg", #include("../shaders/visibilityresolve.swg"))

// The files that shade the surfaces, after those of [[SwagSurface]].
const SwagSurfaceLight = #run lightFiles()

private func lightFiles()->ShaderFiles
{
    return joined([SwagReflectance,
                   SwagScreenSpace,
                   SwagProbes,
                   SwagLightShadows,
                   swagFile("lighting.swg", #include("../shaders/lighting.swg")),
                   swagFile("opaque.swg", #include("../shaders/opaque.swg")),
                   swagFile("shading.swg", #include("../shaders/shading.swg")),
                   swagFile("layers.swg", #include("../shaders/layers.swg")),
                   swagFile("refraction.swg", #include("../shaders/refraction.swg")),
                   SwagFog,
                   SwagFogTail,
                   SwagTransparentEmission,
                   SwagAlphaLayers,
                   swagFile("blended.swg", #include("../shaders/blended.swg"))])
}

// Returns the ordinary source of a stock geometry stage that embeds virtual base-color files.
// Match the entire body so a live edit or a custom stage still gets its own compiled recipe.
func sharedVirtualGeometry(text: string, stage: ShaderTextStage)->String
{
    if (stage != .Vertex and stage != .Task and stage != .Mesh) or not Gpu.isSwagStage(text)
    {
        return ""
    }

    let lineEnd = Utf8.indexOf(text, "\n")
    if lineEnd == Swag.U64.Max
    {
        return ""
    }

    let entryEnd = Math.min(lineEnd, Utf8.indexOf(text[until lineEnd], " ", Gpu.SwagEntryMark.count))
    let entry    = text[Gpu.SwagEntryMark.count until entryEnd]
    const PagedFiles = #run joined([ClusterPagePool.SwagFile, SwagPagedVertex])
    var last: ShaderFiles
    switch entry
    {
    case "placeSurface":         last = []
    case "placePagedSurface":    last = PagedFiles
    case "placeDeformedSurface": last = SwagDeformedVertex
    case "launchMeshlets", "identifyMeshlet", "buildMeshlet": last = SwagMeshlets
    default: return ""
    }

    let suffix = textOf(last)
    let files  = text[lineEnd + 1 until]
    if files.count < suffix.count or files[files.count - suffix.count until ] != suffix
    {
        return ""
    }

    let body = files[until files.count - suffix.count]
    if isTextOf(body, SwagVirtualSurface)
    {
        return String.join(text[until lineEnd + 1], textOf(SwagSurface), suffix)
    }

    if isTextOf(body, SwagDirectVirtualSurface)
    {
        return String.join(text[until lineEnd + 1], textOf(SwagDirectSurface), suffix)
    }

    return ""
}

// Bits of a key that only choose the state of the pipeline, or a variant that the options name.
private const StateMask = ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit | (7_u64 << ShaderKey.PassShift) | ShaderKey.ProbesBit | ShaderKey.FilteredLightBit |
                          ShaderKey.PunctualOnlyBit | ShaderKey.SamplesMask | ShaderKey.PagedBit | ShaderKey.DeformedBit | ShaderKey.NeutralBit | ShaderKey.NoShadowMapsBit | ShaderKey.PointLightsOnlyBit

// Returns the stages of the variant `key` of a forward pass, empty for the opaque materials of the transparent pass, which nothing
// draws. `hasReflectance` tells whether the G-buffer has a third image, `hasLights` whether the pass reads the lights of the frame, and
// `hasStores` whether its fragments can write in a buffer.
//
// With `mesh`, a mesh stage and its task stage take the place of the vertex stage. `isDoubleSided` keeps the clusters that show their back
// faces.
func surfaceStages(key: ShaderKey, hasReflectance, hasLights, hasStores, mesh, isDoubleSided: bool, capture = false, storedLighting = false)->ShaderTexts
{
    var result: #returntype
    let pass = key.pass()
    let surface = key.virtualBaseColor ? (key.drawPages ? SwagVirtualSurface : SwagDirectVirtualSurface) :
                                         (key.drawPages ? SwagSurface : SwagDirectSurface)
    var entry:  string
    switch pass
    {
    case .Depth, .Shadow, .TransmissionDepth:
        let isWhole = key.alphaMode() != .Mask and
                      pass != .TransmissionDepth and
                      not key.has(ShaderKey.LevelFadeBit)
        entry = isWhole ? "keepDepth" : key.has(ShaderKey.MultisampleBit) and key.alphaMode() == .Mask ? "coverDepth" : "cutDepth"

    case .GBuffer:
        entry = key.isMotionOnly() ? "recordMotion" : "recordSurface"

    case .ShadowFilter:
        entry = "filterLamp"

    case .Picking:
        entry = "pickSurface"

    case .Visibility:
        entry = "identifySurface"

    case .Opaque:
        entry = "shadeOpaque"

    case .VisibilityResolve:
        entry = "resolveSurface"

    case .Transparent:
        let isBlended = key.alphaMode() == .Blend
        if not isBlended and not (key.features() & .Transmission)
        {
            return result
        }

        entry = isBlended ? "shadeBlended" : "shadePane"

    case .AlphaCapture:
        entry = "captureSurface"
    }

    var options = cast(u64, pass)
    if key.bits == key.fallback().bits or pass == .ShadowFilter
    {
        options |= Shading.SurfaceOptions.Fallback
    }

    if key.relief
    {
        options |= Shading.SurfaceOptions.Relief
    }

    if key.wind
    {
        options |= Shading.SurfaceOptions.Wind
    }

    if pass == .GBuffer and hasReflectance and not key.isMotionOnly()
    {
        options |= Shading.SurfaceOptions.Reflectance
    }

    if hasLights
    {
        for pair in [[ShaderKey.PunctualOnlyBit, Shading.SurfaceOptions.PunctualOnly], [ShaderKey.PointLightsOnlyBit, Shading.SurfaceOptions.PointsOnly],
                     [ShaderKey.ProbesBit, Shading.SurfaceOptions.Probes], [ShaderKey.NoShadowMapsBit, Shading.SurfaceOptions.NoShadowMaps]] where key.has(pair[0])
        {
            options |= pair[1]
        }

        // The neutral variant can hide any material.
        if key.has(ShaderKey.FilteredLightBit) or (not storedLighting and key.bits == key.fallback().bits)
        {
            options |= Shading.SurfaceOptions.FilteredShadows
        }

        // No depth marks the transparent surfaces.
        if hasStores and (pass == .Transparent or pass == .AlphaCapture)
        {
            options |= Shading.SurfaceOptions.MarksPages
        }

        options |= Shading.SurfaceOptions.Lights
    }

    let maskedShadow = pass == .Shadow and key.alphaMode() == .Mask
    if key.virtualBaseColor and hasStores and (pass == .Opaque or pass == .VisibilityResolve or maskedShadow)
    {
        options |= Shading.SurfaceOptions.VirtualTextureFeedback
    }

    let sunOnly = pass == .Opaque and key.has(ShaderKey.OpaqueSunOnlyBit)
    if sunOnly
    {
        options |= Shading.SurfaceOptions.SunOnly
    }

    // The keys that share a code share its text, and so its compilation.
    let bits       = key.bits & ~(StateMask | (sunOnly ? ShaderKey.OpaqueSunOnlyBit : 0_u64))
    let visibility = pass == .Visibility or (pass == .GBuffer and key.has(ShaderKey.VisibilityBit)) ? ShaderKey.VisibilityBit : 0
    let vertexBits = bits & (ShaderKey.PrimitiveMask | (3_u64 << ShaderKey.AlphaShift)) | visibility
    if pass == .VisibilityResolve
    {
        if capture
        {
            entry = key.has(ShaderKey.GuidesBit) ? "recordVisibilitySurface" : "captureVisibilitySurface"
            if key.storesStandardSurface()
            {
                options |= Shading.SurfaceOptions.StoresLight
            }
        }
        else if storedLighting
        {
            entry = "lightVisibilitySurface"
        }

        result.vertex   = VisibilityTiles.PlaceTileSwag.wholeText()
        result.fragment = swagStage(entry, [surface, SwagSurfaceLight, ClusterPagePool.SwagFile, SwagPagedVertex, SwagVisibilityDraws, VisibilityTiles.SwagFile, SwagResolve], [storedLighting ? 0_u64 : bits, options])
        return result
    }

    if mesh
    {
        // Only some passes change what the task stage tests.
        let isTested    = pass == .Opaque or pass == .Shadow or pass == .ShadowFilter or pass == .TransmissionDepth
        let paged       = key.has(ShaderKey.PagedBit) ? Shading.SurfaceOptions.Paged : 0_u64
        let sides       = isDoubleSided and (pass == .Opaque or not isTested) ? Shading.SurfaceOptions.DoubleSided : 0_u64
        let isNamed     = pass == .Visibility or (pass == .GBuffer and key.has(ShaderKey.VisibilityBit))
        let taskOptions = cast(u64, isTested ? pass : .Depth) | (pass == .Shadow ? paged : 0) | sides
        result.task = swagStage("launchMeshlets", [surface, SwagMeshlets], [taskOptions])
        result.mesh = swagStage(isNamed ? "identifyMeshlet" : "buildMeshlet", [surface, SwagMeshlets], [vertexBits, options & 15 | paged])
    }
    else if key.has(ShaderKey.PagedBit)
    {
        result.vertex = swagStage("placePagedSurface", [surface, ClusterPagePool.SwagFile, SwagPagedVertex], [vertexBits, options & 15])
    }
    else if key.has(ShaderKey.DeformedBit)
    {
        result.vertex = swagStage("placeDeformedSurface", [surface, SwagDeformedVertex], [vertexBits, options & 15 | Shading.SurfaceOptions.Deformed])
    }
    else
    {
        result.vertex = swagStage("placeSurface", [surface], [vertexBits, options & 15])
    }

    result.fragment = pass == .Opaque or pass == .Transparent or pass == .AlphaCapture ? swagStage(entry, [surface, SwagSurfaceLight], [bits, options]) : swagStage(entry, [surface], entry == "keepDepth" ? [] : [bits, options])
    return result
}
