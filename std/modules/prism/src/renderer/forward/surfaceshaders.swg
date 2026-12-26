#global internal

using Core

#assert(Shading.SurfaceKey.FeatureShift == ShaderKey.FeatureShift)
#assert(Shading.SurfaceKey.AlphaShift == ShaderKey.AlphaShift)
#assert(Shading.SurfaceKey.VertexColor == ShaderKey.VertexColorBit)
#assert(Shading.SurfaceKey.ExtraSetShift == ShaderKey.TexCoordShift)
#assert(Shading.SurfaceKey.AlphaToCoverage == ShaderKey.MultisampleBit)
#assert(Shading.SurfaceKey.FlatNormals == ShaderKey.FlatNormalBit)
#assert(Shading.SurfaceKey.LevelFade == ShaderKey.LevelFadeBit)
#assert(Shading.SurfaceKey.Dielectric == ShaderKey.DielectricBit)
#assert(Shading.SurfaceKey.SharedOcclusion == ShaderKey.SharedOcclusionRoughnessBit)
#assert(Shading.SurfaceKey.ViewTextures == ShaderKey.ViewTexturesBit)
#assert(Shading.SurfaceKey.SurfaceLayers == ShaderKey.SurfaceLayersBit)
#assert(Shading.SurfaceKey.Fiber == ShaderKey.FiberBit)
#assert(Shading.SurfaceKey.CapturesVisibility == ShaderKey.VisibilityBit)
#assert(cast(u32, Shading.SurfaceMap.Opacity) == cast(u32, TextureSlot.Opacity))
#assert(cast(u64, Shading.SurfacePass.VisibilityResolve) == cast(u64, ShadingPass.VisibilityResolve))
#assert(cast(u32, Shading.SurfaceAlpha.Blend) == cast(u32, AlphaMode.Blend))
#assert(#sizeof(Shading.MaterialConstants) == #sizeof(MaterialRecord))
#assert(#sizeof(Shading.DrawConstants) == #sizeof(DrawRecord))
#assert(#sizeof(Shading.PagedPush) == #sizeof(PagedConstants))
#assert(#sizeof(Shading.DeformedPush) == #sizeof(DeformedConstants))
#assert(#sizeof(Shading.MeshletPush) == #sizeof(MeshForwardConstants))
#assert(#sizeof(Shading.MeshCluster) == #sizeof(MeshClusterRecord))
#assert(Shading.TaskClusters == MeshClusterTable.TaskClusters)

// The files of the forward passes in Swag.
const SwagSurface = #run surfaceFiles()
const TerrainMacroSource = #run shaderText(#include("../shaders/terrainmacro.glsl"))

private func surfaceFiles()->string
{
    var result: String
    result += SwagCommon
    result += SwagBrdf
    result += SwagIbl
    result += SwagFrame
    result += swagFile("surface.swg", #include("../shaders/surface.swg"))
    result += swagFile("windvertex.swg", #include("../shaders/windvertex.swg"))
    result += swagFile("material.swg", #include("../shaders/material.swg"))
    result += swagFile("volume.swg", #include("../shaders/volume.swg"))
    result += swagFile("forward.swg", #include("../shaders/forward.swg"))
    result += swagFile("shadowfilter.swg", #include("../shaders/shadowfilter.swg"))
    return kept(result)
}

// The files of the vertices that a shader decodes from the packed pages of clusters, and of the ones that joints and morph targets move,
// after those of [[SwagSurface]].
private const SwagPagedVertex    = #run swagFile("pagedvertex.swg", #include("../shaders/pagedvertex.swg"))
private const SwagDeformedVertex = #run swagFile("deformedvertex.swg", #include("../shaders/deformedvertex.swg"))

// The files of the task and mesh stages, after those of [[SwagSurface]].
private const SwagMeshlets = #run meshletFiles()

private func meshletFiles()->string
{
    var result: String
    result += ClusterPagePool.SwagFile
    result += SwagPagedVertex
    result += Renderer.SwagCutRecords
    result += swagFile("meshlets.swg", #include("../shaders/meshlets.swg"))
    return kept(result)
}

// The resolve of the visibility buffer, which decodes the same pages, after the files that shade the surfaces.
private const SwagResolve = #run swagFile("visibilityresolve.swg", #include("../shaders/visibilityresolve.swg"))

// The files that shade the surfaces, after those of [[SwagSurface]].
const SwagSurfaceLight = #run lightFiles()

private func lightFiles()->string
{
    var result: String
    result += SwagReflectance
    result += SwagScreenSpace
    result += SwagProbes
    result += SwagLightShadows
    result += swagFile("lighting.swg", #include("../shaders/lighting.swg"))
    result += swagFile("opaque.swg", #include("../shaders/opaque.swg"))
    result += swagFile("shading.swg", #include("../shaders/shading.swg"))
    result += swagFile("layers.swg", #include("../shaders/layers.swg"))
    result += swagFile("refraction.swg", #include("../shaders/refraction.swg"))
    result += SwagFog
    result += SwagFogTail
    result += SwagTransparentEmission
    result += SwagAlphaLayers
    result += swagFile("blended.swg", #include("../shaders/blended.swg"))
    return kept(result)
}

// Bits of a key that only choose the state of the pipeline, or a variant that the options name.
private const StateMask = ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit | (7_u64 << ShaderKey.PassShift) | ShaderKey.ProbesBit | ShaderKey.FilteredLightBit |
                          ShaderKey.PunctualOnlyBit | ShaderKey.SamplesMask | ShaderKey.PagedBit | ShaderKey.DeformedBit | ShaderKey.NeutralBit | ShaderKey.NoShadowMapsBit | ShaderKey.PointLightsOnlyBit

// Returns the stages of the variant `key` of a forward pass in Swag, empty for the opaque materials of the transparent pass, which nothing
// draws. `hasReflectance` tells whether the G-buffer has a third image, `hasLights` whether the pass reads the lights of the frame, and
// `hasStores` whether its fragments can write in a buffer.
//
// With `mesh`, a mesh stage and its task stage take the place of the vertex stage. `isDoubleSided` keeps the clusters that show their back
// faces.
func swagSurfaceStages(key: ShaderKey, hasReflectance, hasLights, hasStores, mesh, isDoubleSided: bool)->{vertex, fragment, task, mesh: String}
{
    var result: #returntype
    let pass = key.pass()
    var entry:  string
    switch pass
    {
    case .Depth, .Shadow, .TransmissionDepth:
        let isWhole = key.alphaMode() != .Mask and
                      pass != .TransmissionDepth and
                      not key.has(ShaderKey.LevelFadeBit)
        entry = isWhole ? "keepDepth" : key.has(ShaderKey.MultisampleBit) and key.alphaMode() == .Mask ? "coverDepth" : "cutDepth"

    case .GBuffer:
        entry = "recordSurface"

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

    if pass == .GBuffer and hasReflectance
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
        if key.has(ShaderKey.FilteredLightBit) or key.bits == key.fallback().bits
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

    // The keys that share a code share its text, and so its compilation.
    let bits       = key.bits & ~StateMask
    let visibility = pass == .Visibility or (pass == .GBuffer and key.has(ShaderKey.VisibilityBit)) ? ShaderKey.VisibilityBit : 0
    let vertexBits = bits & (ShaderKey.PrimitiveMask | (3_u64 << ShaderKey.AlphaShift)) | visibility
    if pass == .VisibilityResolve
    {
        result.vertex   = VisibilityTiles.PlaceTileSwag
        result.fragment = swagStage(entry, [SwagSurface, SwagSurfaceLight, ClusterPagePool.SwagFile, SwagPagedVertex, SwagVisibilityDraws, VisibilityTiles.SwagFile, SwagResolve], [bits, options])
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
        result.task = swagStage("launchMeshlets", [SwagSurface, SwagMeshlets], [taskOptions])
        result.mesh = swagStage(isNamed ? "identifyMeshlet" : "buildMeshlet", [SwagSurface, SwagMeshlets], [vertexBits, options & 15 | paged])
    }
    else if key.has(ShaderKey.PagedBit)
    {
        result.vertex = swagStage("placePagedSurface", [SwagSurface, ClusterPagePool.SwagFile, SwagPagedVertex], [vertexBits, options & 15])
    }
    else if key.has(ShaderKey.DeformedBit)
    {
        result.vertex = swagStage("placeDeformedSurface", [SwagSurface, SwagDeformedVertex], [vertexBits, options & 15 | Shading.SurfaceOptions.Deformed])
    }
    else
    {
        result.vertex = swagStage("placeSurface", [SwagSurface], [vertexBits, options & 15])
    }

    result.fragment = pass == .Opaque or pass == .Transparent or pass == .AlphaCapture ? swagStage(entry, [SwagSurface, SwagSurfaceLight], [bits, options]) : swagStage(entry, [SwagSurface], entry == "keepDepth" ? [] : [bits, options])
    return result
}
