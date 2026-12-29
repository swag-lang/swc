#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Identifiers of the surface shaders the importer reads, without the version suffix some have.
const PreviewSurfaceId          = "UsdPreviewSurface"
private const PreviewMaterialX  = "ND_UsdPreviewSurface_surfaceshader"
private const StandardSurfaceId = "ND_standard_surface_surfaceshader"
private const OpenPbrId         = "ND_open_pbr_surface_surfaceshader"
private const GltfPbrId         = "ND_gltf_pbr_surfaceshader"

// Custom attributes of a material that hold what OpenPBR has no input for. The exporter writes them
// beside its OpenPBR network, constant or connected to a texture like the inputs of a shader.
const ThicknessAttribute        = "prism:thickness"            // Thickness of the volume, in the units of the prim.
const RefractionPlaneAttribute  = "prism:refractionPlane"      // Stops the projected transmission ray at local Z = 0.
const AttenuationColorAttribute = "prism:attenuationColor"     // Color of the volume alone, when the base color tints it too.
const AnisotropyAttribute       = "prism:anisotropy"           // Direction and strength of the highlights, as glTF stores them.
const IrisCorneaRadiusAttribute = "prism:irisCorneaRadius"
const IrisCorneaCenterAttribute = "prism:irisCorneaCenterZ"
const IrisApertureAttribute     = "prism:irisApertureRadius"
const IrisCausticAttribute      = "prism:irisCaustic"
const FiberCuticleAttribute     = "prism:fiberCuticleTilt"       // Inclination in degrees, present for the fiber model.
const FiberReflectanceAttribute = "prism:fiberUsesReflectance"   // The base color describes the appearance of the groom.
const SubsurfaceBaseAttribute   = "prism:subsurfaceUsesBase"     // The diffused light takes the sampled base color.

// The look of a material as its shader network states it, before textures are placed in slots.
//
// Colors are linear, and scalars are in component zero. The default is the look of a surface
// whose shader is unknown: a white dielectric that the display color tints.
struct Surface
{
    baseColor:                Signal  = {offset: [1, 1, 1, 1]}
    opacity:                  Signal  = {offset: [1, 1, 1, 1]}
    mask:                     Signal  = {offset: [1, 1, 1, 1]}     // Multiplies the opacity.
    metallic:                 Signal
    roughness:                Signal  = {offset: [0.5, 0.5, 0.5, 1]}
    emissive:                 Signal
    normal:                   Signal     // Not authored for the normal of the geometry.
    occlusion:                Signal  = {offset: [1, 1, 1, 1]}
    reflectance:              Signal     // Color at normal incidence, for the specular workflow.
    specular:                 Signal  = {offset: [1, 1, 1, 1]}
    specularColor:            Signal  = {offset: [1, 1, 1, 1]}
    clearcoat:                Signal
    clearcoatRoughness:       Signal
    clearcoatNormal:          Signal
    sheenColor:               Signal
    sheenRoughness:           Signal
    transmission:             Signal
    iridescence:              Signal
    filmThickness:            Signal     // In nanometers.
    thickness:                Signal     // Of the volume behind the surface, in the units of the prim.
    refractionPlane:          bool
    anisotropyMap:            Signal     // Direction in RG and strength in B, as glTF stores them.
    diffuseTransmission:      Signal
    diffuseTransmissionColor: Signal  = {offset: [1, 1, 1, 1]}
    subsurface:               SubsurfaceParameters
    isSpecularWorkflow:       bool
    opacityThreshold:         f32     // Cutoff of a masked surface, zero to blend it.
    ior:                      f32     = 1.5
    emissiveStrength:         f32     = 1
    anisotropy:               f32
    anisotropyRotation:       Angle
    dispersion:               f32
    filmIor:                  f32     = 1.3
    attenuationDistance:      f32     = Swag.F32.Inf     // In meters.
    attenuationColor:         Vector3 = {1, 1, 1}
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
        where ends graph.sampled
        where ends graph.lost
        where ends graph.unknown
    {
        switch id
        {
        case StandardSurfaceId: return readStandardSurface(graph, prim)
        case OpenPbrId:         return readOpenPbr(graph, prim)
        case GltfPbrId:         return readGltfPbr(graph, prim)
        default:                return readPreviewSurface(graph, prim)
        }
    }

    // Reports whether the surface has a layer that `UsdPreviewSurface` cannot describe.
    mtd const exceedsPreview()->bool
    {
        func isPresent(signal: Signal)->bool => signal.isTextured() or signal.color() != Vector3.Zero

        return .mask.isTextured() or
               isPresent(.transmission) or
               isPresent(.sheenColor) or
               isPresent(.iridescence) or
               isPresent(.diffuseTransmission) or
               .subsurface.factor > 0 or
               .clearcoatNormal.isTextured() or
               .specular.isTextured() or
               .specular.offset[0] != 1 or
               .specularColor.isTextured() or
               .specularColor.color() != Vector3{1, 1, 1} or
               .anisotropy != 0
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
        result.anisotropyRotation = Angle.fromDegrees(cast(f32, 360 * graph.inputNumber(prim, "specular_rotation", 0)))
        result.transmission       = graph.scalarInput(prim, "transmission", 0)
        result.clearcoat          = graph.scalarInput(prim, "coat", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "coat_roughness", 0.1)
        result.clearcoatNormal    = graph.input(prim, "coat_normal")
        result.normal             = graph.input(prim, "normal")
        result.opacity            = graph.scalarInput(prim, "opacity", 1)

        let film = cast(f32, graph.inputNumber(prim, "thin_film_thickness", 0))
        if film > 0
        {
            result.iridescence   = Signal.scalar(1)
            result.filmThickness = Signal.scalar(film)
            result.filmIor       = cast(f32, graph.inputNumber(prim, "thin_film_IOR", 1.5))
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
        result.clearcoat          = graph.scalarInput(prim, "coat_weight", 0)
        result.clearcoatRoughness = graph.scalarInput(prim, "coat_roughness", 0)
        result.clearcoatNormal    = graph.input(prim, "geometry_coat_normal")
        result.normal             = graph.input(prim, "geometry_normal")

        // The scene multiplies two opacity textures, but adds nothing to their product.
        graph.factors  = true
        result.opacity = graph.scalarInput(prim, "geometry_opacity", 1)
        graph.factors  = false
        if graph.other.isAuthored
        {
            result.mask = graph.other.component(0)
            if result.opacity.offset[0] != 0
            {
                graph.ignore("ND_multiply of two textures")
            }
        }

        result.opacityThreshold = graph.cutoff

        // Luminance is in nits, the unit of the emissive strength.
        result.emissiveStrength = cast(f32, graph.inputNumber(prim, "emission_luminance", 0))
        if result.emissiveStrength > 0 or graph.varies(prim, "emission_luminance")
        {
            result.emissive = graph.colorInput(prim, "emission_color", {1, 1, 1})
        }

        // Thickness is in micrometers here, nanometers in the scene.
        result.iridescence   = graph.scalarInput(prim, "thin_film_weight", 0)
        result.filmThickness = graph.scalarInput(prim, "thin_film_thickness", 0.5).scaled(1000)
        result.filmIor       = cast(f32, graph.inputNumber(prim, "thin_film_ior", 1.4))

        readOpenPbrAnisotropy(graph, prim, ref result)
        readOpenPbrTransmission(graph, prim, ref result)
        for name in ["transmission_scatter", "coat_roughness_anisotropy", "base_diffuse_roughness"]
        {
            if graph.inputNumber(prim, name, 0) != 0
            {
                graph.lose(Format.toString("OpenPBR %", name))
            }
        }

        return result
    }

    private func readOpenPbrAnisotropy(graph: *ShaderGraph, prim: u32, result: *Surface)
    {
        // The strength is one number: a texture gives its factor, and only the map of the custom
        // attribute, which the exporter writes, has a place in the scene.
        let strength  = graph.scalarInput(prim, "specular_roughness_anisotropy", 0)
        let roughness = result.roughness
        let lobe      = AnisotropicLobe{
            roughness.isTextured() ? roughness.scale[0] : roughness.offset[0],
            strength.isTextured() ? strength.scale[0] : strength.offset[0]}
        let isLater = graph.varies(prim, "specular_roughness_anisotropy") or (strength.isTextured() and graph.isMoving())
        if lobe.anisotropy == 0 and not isLater
        {
            return
        }

        let isTextured = roughness.isTextured() or strength.isTextured()
        let gltf       = lobe.toGltf(isTextured)
        result.anisotropy = gltf.anisotropy
        if not isTextured
        {
            result.roughness = Signal.scalar(gltf.roughness)
        }

        result.anisotropyMap = graph.evaluate(graph.materialOf(prim), AnisotropyAttribute, 0)
        if strength.isTextured() and not result.anisotropyMap.isTextured()
        {
            graph.lose("OpenPBR anisotropy texture")
        }

        // The tangent turns around the normal, clockwise in MaterialX.
        let tangent = graph.connection(prim, "inputs:geometry_tangent")
        if tangent.prim != NoPrim
        {
            let degrees = graph.inputNumber(tangent.prim, "amount", 0)
            result.anisotropyRotation = Angle.fromDegrees(cast(f32, -degrees))
        }
    }

    // Reads what passes through the surface.
    //
    // OpenPBR gives transmitted light its own color: a tint of the surface without a depth, the
    // absorption of the volume over that depth with one. In a glTF material the base color is the
    // tint. The volume has no thickness, since OpenPBR leaves that to the geometry: the depth is
    // the one that gives the color its author chose. Custom attributes of the exporter give the
    // exact volume.
    private func readOpenPbrTransmission(graph: *ShaderGraph, prim: u32, result: *Surface)
    {
        let material    = graph.materialOf(prim)
        let isThin      = graph.inputNumber(prim, "geometry_thin_walled", 0) != 0
        let depth       = cast(f32, graph.inputNumber(prim, "transmission_depth", 0))
        let tint        = graph.colorInput(prim, "transmission_color", {1, 1, 1})
        let absorption  = graph.evaluate(material, AttenuationColorAttribute, 0)
        let isAbsorbing = not isThin and depth > 0
        result.transmission    = graph.scalarInput(prim, "transmission_weight", 0)
        result.thickness       = graph.evaluate(material, ThicknessAttribute, 0).component(0)
        result.refractionPlane = graph.builder.stage.prims[material].numberAt(RefractionPlaneAttribute, graph.code, 0) != 0
        if result.transmission.isTextured() or
           result.transmission.offset[0] > 0 or
           graph.varies(prim, "transmission_weight")
        {
            if not absorption.isAuthored
            {
                let white = Signal{offset: [1, 1, 1, 1]}
                result.baseColor = mixTint(result.baseColor, isAbsorbing ? white : tint, result.transmission)
            }

            if isAbsorbing
            {
                if tint.isTextured()
                {
                    graph.lose("OpenPBR transmission_color texture")
                }

                result.attenuationDistance = depth * cast(f32, graph.builder.metersPerUnit)
                result.attenuationColor    = absorption.isAuthored ? absorption.color() :
                                             tint.isTextured() ? Vector3{1, 1, 1} : tint.color()
                if not result.thickness.isAuthored
                {
                    result.thickness = Signal.scalar(depth)
                }
            }

            // Both express how the index changes with the wavelength, glTF as 20 over the number.
            let abbe  = cast(f32, graph.inputNumber(prim, "transmission_dispersion_abbe_number", 20))
            let scale = cast(f32, graph.inputNumber(prim, "transmission_dispersion_scale", 0))
            result.dispersion = abbe > 0 ? 20 * scale / abbe : 0
        }

        // A thin wall scatters light to both sides, all of it across at an anisotropy of one.
        let scatter = graph.scalarInput(prim, "subsurface_weight", 0)
        if not scatter.isTextured() and
           scatter.offset[0] == 0 and
           not graph.varies(prim, "subsurface_weight")
        {
            return
        }

        if not isThin and not result.thickness.isAuthored
        {
            let radius   = cast(f32, graph.inputNumber(prim, "subsurface_radius", 1) * graph.builder.metersPerUnit)
            let scale    = graph.colorInput(prim, "subsurface_radius_scale", {1, 0.5, 0.25})
            let tint     = graph.colorInput(prim, "subsurface_color", {0.8, 0.8, 0.8})
            let usesBase = graph.builder.stage.prims[material].numberAt(SubsurfaceBaseAttribute, graph.code, 0) != 0
            if scatter.isTextured() or
               scale.isTextured() or
               tint.isTextured() or
               graph.varies(prim, "subsurface_weight") or
               graph.varies(prim, "subsurface_radius") or
               graph.varies(prim, "subsurface_radius_scale") or
               graph.varies(prim, "subsurface_color")
            {
                graph.lose("OpenPBR varying subsurface inputs")
            }

            result.subsurface = {factor: Math.saturate(scatter.offset[0]), radius: scale.color() * radius, color: tint.color(), useBaseColor: usesBase}
            return
        }

        let forward = cast(f32, graph.inputNumber(prim, "subsurface_scatter_anisotropy", 0))
        result.diffuseTransmission      = scatter.scaled(isThin ? 0.5 + forward * 0.5 : 1)
        result.diffuseTransmissionColor = graph.colorInput(prim, "subsurface_color", {0.8, 0.8, 0.8})
    }

    // Returns the one color of a glTF material whose share `weight` is transmitted with the color
    // `tint`, and the rest reflected with the color `base`.
    private func mixTint(base, tint, weight: Signal)->Signal
    {
        if weight.isTextured()
        {
            return base
        }

        let share = Math.saturate(weight.offset[0])
        if share == 1
        {
            return tint
        }

        if base.isTextured() or tint.isTextured()
        {
            return share > 0.5 ? tint : base
        }

        let color = base.color() * (1 - share) + tint.color() * share
        return Signal.constant(color.x, color.y, color.z)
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
        result.thickness = graph.scalarInput(prim, "thickness", 0)
        if not color.isTextured()
        {
            result.attenuationColor = color.color()
        }

        if distance > 0
        {
            result.attenuationDistance = distance * cast(f32, graph.builder.metersPerUnit)
        }

        result.iridescence        = graph.scalarInput(prim, "iridescence", 0)
        result.filmThickness      = graph.scalarInput(prim, "iridescence_thickness", 100)
        result.filmIor            = cast(f32, graph.inputNumber(prim, "iridescence_ior", 1.3))
        result.anisotropyRotation = Angle.fromRadians(cast(f32, graph.inputNumber(prim, "anisotropy_rotation", 0)))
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
