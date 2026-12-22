#global namespace Usd

using Core, Core.Math

// Identifiers of the surface shaders the importer reads, without the version suffix some have.
private const PreviewSurfaceId  = "UsdPreviewSurface"
private const PreviewMaterialX  = "ND_UsdPreviewSurface_surfaceshader"
private const StandardSurfaceId = "ND_standard_surface_surfaceshader"
private const OpenPbrId         = "ND_open_pbr_surface_surfaceshader"
private const GltfPbrId         = "ND_gltf_pbr_surfaceshader"

// The look of a material as its shader network states it, before textures are placed in slots.
//
// Colors are linear, and scalars are in component zero. The default is the look of a surface
// whose shader is unknown: a white dielectric that the display color tints.
struct Surface
{
    baseColor:          Signal = {offset: [1, 1, 1, 1]}
    opacity:            Signal = {offset: [1, 1, 1, 1]}
    metallic:           Signal
    roughness:          Signal = {offset: [0.5, 0.5, 0.5, 1]}
    emissive:           Signal
    normal:             Signal     // Not authored for the normal of the geometry.
    occlusion:          Signal = {offset: [1, 1, 1, 1]}
    reflectance:        Signal     // Color at normal incidence, for the specular workflow.
    specular:           Signal = {offset: [1, 1, 1, 1]}
    specularColor:      Signal = {offset: [1, 1, 1, 1]}
    clearcoat:          Signal
    clearcoatRoughness: Signal
    clearcoatNormal:    Signal
    sheenColor:         Signal
    sheenRoughness:     Signal
    transmission:       Signal
    isSpecularWorkflow: bool
    opacityThreshold:   f32     // Cutoff of a masked surface, zero to blend it.
    ior:                f32    = 1.5
    emissiveStrength:   f32    = 1
    anisotropy:         f32
    dispersion:         f32
    volume:             VolumeParameters
    iridescence:        IridescenceParameters
}

impl Surface
{
    func canRead(id: string)->bool => id == PreviewSurfaceId or
                                      id == PreviewMaterialX or
                                      id == StandardSurfaceId or
                                      id == GltfPbrId or
                                      id == OpenPbrId

    // Reads the inputs of the surface shader `prim`, whose identifier is one that `canRead` accepts.
    func read(graph: *ShaderGraph, prim: u32, id: string)->Surface
    {
        switch id
        {
        case StandardSurfaceId: return readStandardSurface(graph, prim)
        case OpenPbrId:         return readOpenPbr(graph, prim)
        case GltfPbrId:         return readGltfPbr(graph, prim)
        default:                return readPreviewSurface(graph, prim)
        }
    }

    private func readPreviewSurface(graph: *ShaderGraph, prim: u32)->Surface
    {
        var result: #returntype
        result.baseColor = graph.colorInput(prim, "diffuseColor", {0.18, 0.18, 0.18})
        result.emissive  = graph.colorInput(prim, "emissiveColor", {})
        result.isSpecularWorkflow = graph.inputNumber(prim, "useSpecularWorkflow", 0) != 0
        if result.isSpecularWorkflow
        {
            result.reflectance = graph.colorInput(prim, "specularColor", {})
        }
        else
        {
            result.metallic = graph.scalarInput(prim, "metallic", 0)
        }

        result.roughness          = graph.scalarInput(prim, "roughness", 0.5)
        result.clearcoat          = graph.scalarInput(prim, "clearcoat", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "clearcoatRoughness", 0.01)
        result.opacity            = graph.scalarInput(prim, "opacity", 1)
        result.opacityThreshold   = cast(f32, graph.inputNumber(prim, "opacityThreshold", 0))
        result.ior                = cast(f32, graph.inputNumber(prim, "ior", 1.5))
        result.normal             = graph.input(prim, "normal")
        result.occlusion          = graph.scalarInput(prim, "occlusion", 1)
        return result
    }

    private func readStandardSurface(graph: *ShaderGraph, prim: u32)->Surface
    {
        var result: #returntype
        let base     = graph.scalarInput(prim, "base", 1)
        let emission = graph.scalarInput(prim, "emission", 0)
        let sheen    = graph.scalarInput(prim, "sheen", 0)
        result.baseColor          = graph.weighted(base, graph.colorInput(prim, "base_color", {0.8, 0.8, 0.8}))
        result.emissive           = graph.weighted(emission, graph.colorInput(prim, "emission_color", {1, 1, 1}))
        result.sheenColor         = graph.weighted(sheen, graph.colorInput(prim, "sheen_color", {1, 1, 1}))
        result.sheenRoughness     = graph.scalarInput(prim, "sheen_roughness", 0.3)
        result.metallic           = graph.scalarInput(prim, "metalness", 0)
        result.roughness          = graph.scalarInput(prim, "specular_roughness", 0.2)
        result.specular           = graph.scalarInput(prim, "specular", 1)
        result.specularColor      = graph.colorInput(prim, "specular_color", {1, 1, 1})
        result.ior                = cast(f32, graph.inputNumber(prim, "specular_IOR", 1.5))
        result.anisotropy         = cast(f32, graph.inputNumber(prim, "specular_anisotropy", 0))
        result.transmission       = graph.scalarInput(prim, "transmission", 0)
        result.clearcoat          = graph.scalarInput(prim, "coat", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "coat_roughness", 0.1)
        result.clearcoatNormal    = graph.input(prim, "coat_normal")
        result.normal             = graph.input(prim, "normal")
        result.opacity            = graph.scalarInput(prim, "opacity", 1)

        let film = cast(f32, graph.inputNumber(prim, "thin_film_thickness", 0))
        if film > 0
        {
            result.iridescence = {1, cast(f32, graph.inputNumber(prim, "thin_film_IOR", 1.5)), film, film}
        }

        return result
    }

    private func readOpenPbr(graph: *ShaderGraph, prim: u32)->Surface
    {
        var result: #returntype
        let base  = graph.scalarInput(prim, "base_weight", 1)
        let sheen = graph.scalarInput(prim, "fuzz_weight", 0)
        result.baseColor          = graph.weighted(base, graph.colorInput(prim, "base_color", {0.8, 0.8, 0.8}))
        result.sheenColor         = graph.weighted(sheen, graph.colorInput(prim, "fuzz_color", {1, 1, 1}))
        result.sheenRoughness     = graph.scalarInput(prim, "fuzz_roughness", 0.5)
        result.metallic           = graph.scalarInput(prim, "base_metalness", 0)
        result.roughness          = graph.scalarInput(prim, "specular_roughness", 0.3)
        result.specular           = graph.scalarInput(prim, "specular_weight", 1)
        result.specularColor      = graph.colorInput(prim, "specular_color", {1, 1, 1})
        result.ior                = cast(f32, graph.inputNumber(prim, "specular_ior", 1.5))
        result.anisotropy         = cast(f32, graph.inputNumber(prim, "specular_roughness_anisotropy", 0))
        result.transmission       = graph.scalarInput(prim, "transmission_weight", 0)
        result.clearcoat          = graph.scalarInput(prim, "coat_weight", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "coat_roughness", 0)
        result.clearcoatNormal    = graph.input(prim, "geometry_coat_normal")
        result.normal             = graph.input(prim, "geometry_normal")
        result.opacity            = graph.scalarInput(prim, "geometry_opacity", 1)

        // Luminance is in nits, the unit of the emissive strength.
        result.emissiveStrength = cast(f32, graph.inputNumber(prim, "emission_luminance", 0))
        if result.emissiveStrength > 0
        {
            result.emissive = graph.colorInput(prim, "emission_color", {1, 1, 1})
        }

        // Thickness is in micrometers here, nanometers in the scene.
        let film = 1000 * cast(f32, graph.inputNumber(prim, "thin_film_thickness", 0.5))
        result.iridescence = {cast(f32, graph.inputNumber(prim, "thin_film_weight", 0)),
                              cast(f32, graph.inputNumber(prim, "thin_film_ior", 1.4)),
                              film,
                              film}
        return result
    }

    private func readGltfPbr(graph: *ShaderGraph, prim: u32)->Surface
    {
        var result: #returntype
        result.baseColor          = graph.colorInput(prim, "base_color", {1, 1, 1})
        result.metallic           = graph.scalarInput(prim, "metallic", 1)
        result.roughness          = graph.scalarInput(prim, "roughness", 1)
        result.normal             = graph.input(prim, "normal")
        result.occlusion          = graph.scalarInput(prim, "occlusion", 1)
        result.emissive           = graph.colorInput(prim, "emissive", {})
        result.emissiveStrength   = cast(f32, graph.inputNumber(prim, "emissive_strength", 1))
        result.ior                = cast(f32, graph.inputNumber(prim, "ior", 1.5))
        result.specular           = graph.scalarInput(prim, "specular", 1)
        result.specularColor      = graph.colorInput(prim, "specular_color", {1, 1, 1})
        result.sheenColor         = graph.colorInput(prim, "sheen_color", {})
        result.sheenRoughness     = graph.scalarInput(prim, "sheen_roughness", 0)
        result.clearcoat          = graph.scalarInput(prim, "clearcoat", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "clearcoat_roughness", 0)
        result.clearcoatNormal    = graph.input(prim, "clearcoat_normal")
        result.transmission       = graph.scalarInput(prim, "transmission", 0)
        result.anisotropy         = cast(f32, graph.inputNumber(prim, "anisotropy_strength", 0))
        result.dispersion         = cast(f32, graph.inputNumber(prim, "dispersion", 0))

        // The alpha is ignored in mode 0, cut in mode 1 and blended in mode 2.
        let alphaMode = graph.inputNumber(prim, "alpha_mode", 0)
        if alphaMode == 1 or alphaMode == 2
        {
            result.opacity = graph.scalarInput(prim, "alpha", 1)
        }

        if alphaMode == 1
        {
            result.opacityThreshold = cast(f32, graph.inputNumber(prim, "alpha_cutoff", 0.5))
        }

        let distance = cast(f32, graph.inputNumber(prim, "attenuation_distance", 0))
        let color    = graph.colorInput(prim, "attenuation_color", {1, 1, 1})
        result.volume.thickness = cast(f32, graph.inputNumber(prim, "thickness", 0))
        if not color.isTextured()
        {
            result.volume.attenuationColor = color.color()
        }

        if distance > 0
        {
            result.volume.attenuationDistance = distance
        }

        let film = cast(f32, graph.inputNumber(prim, "iridescence_thickness", 100))
        result.iridescence = {cast(f32, graph.inputNumber(prim, "iridescence", 0)),
                              cast(f32, graph.inputNumber(prim, "iridescence_ior", 1.3)),
                              film,
                              film}
        return result
    }
}

// Returns the surface shader identifier `id` without its version, such as the `_100` of some files.
func surfaceIdentifier(id: string)->string
{
    var end = id.count
    while end > 0 and id[end - 1] >= '0' and id[end - 1] <= '9'
    {
        end -= 1
    }

    let isVersioned = end < id.count and end > 0 and id[end - 1] == '_'
    return isVersioned ? id[0 until end - 1] : id
}
