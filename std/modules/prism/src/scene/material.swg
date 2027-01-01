#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A texture index that names no texture.
const NoTexture = Swag.U32.Max

// How a material's opacity controls coverage.
enum AlphaMode
{
    Opaque     // Alpha is ignored and the surface is fully opaque.
    Mask       // The surface is opaque where alpha reaches the cutoff and absent elsewhere.
    Blend      // Alpha blends the surface over what lies behind it.
}

// Names one texture input of a [[Prism.Material]], an index in [[Prism.Material.textures]].
//
// Each slot reads fixed channels of its texture. Color slots hold sRGB values; every other
// slot holds linear data.
enum TextureSlot: u32
{
    BaseColor                    // sRGB base color in RGB, opacity in A.
    MetallicRoughness            // Roughness in G, metalness in B, optional parallax height in R.
    Normal                       // Tangent-space normal in RGB.
    Occlusion                    // Ambient occlusion in R.
    Emissive                     // sRGB emitted color in RGB.
    Clearcoat                    // Clearcoat intensity in R.
    ClearcoatRoughness           // Clearcoat roughness in G.
    ClearcoatNormal              // Tangent-space clearcoat normal in RGB.
    SheenColor                   // sRGB sheen color in RGB.
    SheenRoughness               // Sheen roughness in A.
    Transmission                 // Transmission factor in R.
    Thickness                    // Volume thickness in G.
    Specular                     // Specular strength in A.
    SpecularColor                // sRGB specular color in RGB.
    Iridescence                  // Iridescence intensity in R.
    IridescenceThickness         // Thin-film thickness in G, between the minimum and maximum.
    Anisotropy                   // Anisotropy direction in RG, strength in B.
    DiffuseTransmission          // Diffuse transmission factor in A.
    DiffuseTransmissionColor     // sRGB diffuse transmission color in RGB.
    Opacity                      // Opacity in R, multiplied with base color alpha in raster passes.
    Reflection                   // sRGB radiance in RGB, read by world-space reflection direction with the panorama convention of Prism environments.
    ShaderColor0                 // First sRGB texture sampled by the material shader.
    ShaderColor1                 // Second sRGB texture sampled by the material shader.
    ShaderData0                  // First linear texture sampled by the material shader.
    ShaderData1                  // Second linear texture sampled by the material shader.
    ShaderColor2                 // Third sRGB texture sampled by the material shader.
    ShaderColor3                 // Fourth sRGB texture sampled by the material shader.
    ShaderData2                  // Third linear texture sampled by the material shader.
    ShaderData3                  // Fourth linear texture sampled by the material shader.
    ShaderData4                  // Fifth linear texture sampled by the material shader.
    ShaderData5                  // Sixth linear texture sampled by the material shader.
    ShaderData6                  // Seventh linear texture sampled by the material shader.
}

// Number of values of [[Prism.TextureSlot]], the length of [[Prism.Material.textures]].
const TextureSlotCount = cast(u32, TextureSlot.ShaderData6) + 1

// Shading features beyond the metallic-roughness core that change a [[Prism.Material]]'s look.
//
// [[Prism.Material.features]] derives them from the parameters, so a renderer can select a
// shader permutation and size a GPU material record from them alone.
#[Swag.EnumFlags]
enum MaterialFeatures: u32
{
    None                = 0
    Unlit               = 1 << 0      // Shading is replaced by the base color.
    Ior                 = 1 << 1      // The index of refraction differs from 1.5.
    Specular            = 1 << 2      // The dielectric specular layer differs from its default.
    Clearcoat           = 1 << 3      // A clear coating layer covers the surface.
    Sheen               = 1 << 4      // A sheen layer, as on cloth, covers the surface.
    Transmission        = 1 << 5      // Light passes through the surface.
    Volume              = 1 << 6      // The surface bounds a volume that refracts and absorbs light.
    Iridescence         = 1 << 7      // A thin film makes colors change with the view angle.
    Anisotropy          = 1 << 8      // Highlights stretch along a direction of the surface.
    Dispersion          = 1 << 9      // Refraction splits light by wavelength.
    DiffuseTransmission = 1 << 10     // Diffuse light scatters through a thin surface.
    TextureTransform    = 1 << 11     // At least one texture reads transformed coordinates.
    Subsurface          = 1 << 12     // Light spreads within a solid surface.
    Fiber               = 1 << 13     // The surface shades as dielectric fibers.
}

// Maps texture coordinates before a texture is read, after the glTF `KHR_texture_transform`
// extension.
//
// A coordinate is scaled, then skewed, then rotated, then offset. The default transform changes
// nothing. The extension has no skew, which comes from formats that turn an image before they scale
// it unevenly.
struct TextureTransform
{
    public
    {
        offset:   Vector2     // Offset added last, in texture units.
        rotation: Angle       // Counter-clockwise rotation in texture space.
        scale:    Vector2 = {1, 1}     // Scale applied first.
        skew:     f32         // Share of the scaled V added to U before the rotation.
    }
}

impl TextureTransform
{
    // Reports whether the transform leaves every coordinate unchanged.
    mtd const isIdentity()->bool
    {
        return .offset.x == 0 and
               .offset.y == 0 and
               .rotation.radians == 0 and
               .scale.x == 1 and
               .scale.y == 1 and
               .skew == 0
    }

    // Returns `texCoord` once transformed.
    mtd const apply(texCoord: Vector2)->Vector2
    {
        let axes = .axes()
        return {axes.u.x * texCoord.x + axes.u.y * texCoord.y + .offset.x,
                axes.v.x * texCoord.x + axes.v.y * texCoord.y + .offset.y}
    }

    // Returns the shares of U and V that give the transformed U and V, before the offset.
    internal mtd const axes()->struct {u, v: Vector2}
    {
        let cosine = .rotation.cos()
        let sine   = .rotation.sin()
        return {{cosine * .scale.x, (cosine * .skew + sine) * .scale.y},
                {-sine * .scale.x, (cosine - sine * .skew) * .scale.y}}
    }

    // Estimates mip selection from the axes of a transformed circular footprint.
    // Filtering shortens the major axis up to the sampler's anisotropy limit.
    internal mtd const mipScale(maxAnisotropy: f32)->f32
    {
        var u = cast(f64, .scale.x)
        var v = cast(f64, .scale.y)
        var shear = cast(f64, .skew) * v
        let peak = Math.max(Math.abs(shear), Math.max(Math.abs(u), Math.abs(v)))
        if peak == 0 or not Math.isFinite(peak)
        {
            return peak == 0 ? 0 : 1
        }

        // Rotation preserves the singular values. Normalize the scale and skew before
        // finding the eigenvalues of their Gram matrix.
        u /= peak
        v /= peak
        shear /= peak
        let uu    = u * u
        let vv    = v * v + shear * shear
        let uv    = u * shear
        let delta = uu - vv
        let major = Math.sqrt((uu + vv + Math.sqrt(delta * delta + 4 * uv * uv)) * 0.5)
        let minor = Math.abs(u * v) / major
        let scale = peak * Math.max(minor, major / Math.max(cast(f64, maxAnisotropy), 1))
        return cast(f32, Math.min(scale, cast(f64, Swag.F32.Max)))
    }

    // Returns the transform with these shares of U and V, and without offset. The inverse of
    // `axes`.
    internal func ofAxes(uu, uv, vu, vv: f64)->TextureTransform
    {
        var result: #returntype
        if uv == 0 and vu == 0
        {
            result.scale = {cast(f32, uu), cast(f32, vv)}
            return result
        }

        // The rotation is the turn of the U axis, or that of the V axis when U is flat.
        let onAxisU = uu != 0 or vu != 0
        let angle   = onAxisU ? Math.atan2(-vu, uu) : Math.atan2(uv, vv)
        let cosine  = Math.cos(angle)
        let sine    = Math.sin(angle)
        let scaleV  = sine * uv + cosine * vv
        let skewed  = cosine * uv - sine * vv
        result.rotation = Angle.fromRadians(cast(f32, angle))
        result.scale    = {cast(f32, cosine * uu - sine * vu), cast(f32, scaleV)}

        // Rounding leaves a trace of skew where there is none.
        let skew = scaleV != 0 ? skewed / scaleV : 0_f64
        result.skew = Math.abs(skew) > 1e-6 and Math.isFinite(skew) ? cast(f32, skew) : 0
        return result
    }
}

// Refers a material to a texture, with the coordinates it reads.
struct TextureRef
{
    public
    {
        texture:   u32 = NoTexture      // Index in [[Prism.Scene.textures]], or `NoTexture`.
        texCoord:  u32     // Texture coordinate set read, an index in [[Prism.Primitive.texCoordSets]].
        transform: TextureTransform     // Mapping applied to the coordinates before the read.
    }
}

impl TextureRef
{
    // Reports whether the reference names a texture.
    mtd const isPresent()->bool => .texture != NoTexture
}

// Parameters of the specular layer of a dielectric, after `KHR_materials_specular`.
struct SpecularParameters
{
    public
    {
        factor: f32     = 1             // Strength of the specular reflection.
        color:  Vector3 = {1, 1, 1}     // Linear color of the reflection at normal incidence.
    }
}

// Parameters of a clear coating layer, after `KHR_materials_clearcoat`.
struct ClearcoatParameters
{
    public
    {
        factor:      f32         // Intensity of the layer, 0 for none.
        roughness:   f32         // Perceptual roughness of the layer.
        normalScale: f32 = 1     // Scale of the X and Y components of the layer's normal texture.
    }
}

// Parameters of a sheen layer, as on cloth, after `KHR_materials_sheen`.
struct SheenParameters
{
    public
    {
        color:     Vector3     // Linear sheen color, black for none.
        roughness: f32         // Perceptual roughness of the sheen.
    }
}

// Parameters of the volume a surface bounds, after `KHR_materials_volume`.
struct VolumeParameters
{
    public
    {
        thickness:           f32                        // Thickness in the node's units, 0 for a thin wall.
        attenuationDistance: f32     = Swag.F32.Inf     // Distance light travels before its color becomes `attenuationColor`.
        attenuationColor:    Vector3 = {1, 1, 1}        // Linear color that white light takes after `attenuationDistance`.
        refractionPlane:     bool                       // Stop the projected transmission ray at local Z = 0 if it crosses from positive Z within `thickness`.

        // The surface is the top of a liquid that reaches down to the opaque surfaces behind it, `thickness` deep at most. Its depth is
        // the one of the scene, its base color leaves the light through it alone, and the light crosses it on its way down as well.
        // `refractionPlane` is then ignored.
        fillsScene:          bool
    }
}

// A spherical corneal cap through which an opaque iris or pupil receives direct light.
struct IrisParameters
{
    public
    {
        corneaRadius:   f32     // Curvature radius in mesh units. Zero selects ordinary surface lighting.
        corneaCenterZ:  f32     // Local Z of the sphere's center. The optical axis is local +Z.
        apertureRadius: f32     // Radius of the cap at the limbus in mesh units.
        caustic:        f32     // Share of the refractive concentration of direct light, from zero to one.
    }
}

impl IrisParameters
{
    // Reports whether the parameters describe a finite cap.
    mtd const isPresent()->bool
    {
        return .corneaRadius >= 1e-6 and
               Math.isFinite(.corneaRadius) and
               Math.isFinite(.corneaCenterZ) and
               .apertureRadius > 0 and
               .apertureRadius <= .corneaRadius and
               Math.isFinite(.caustic)
    }
}

// Parameters of a thin film over the surface, after `KHR_materials_iridescence`.
struct IridescenceParameters
{
    public
    {
        factor:           f32           // Intensity of the film, 0 for none.
        ior:              f32 = 1.3     // Index of refraction of the film.
        thicknessMinimum: f32 = 100     // Film thickness in nanometers where the thickness texture reads 0.
        thicknessMaximum: f32 = 400     // Film thickness in nanometers where the thickness texture reads 1, and without texture.
    }
}

// Parameters of anisotropic highlights, after `KHR_materials_anisotropy`.
struct AnisotropyParameters
{
    public
    {
        strength: f32       // Strength, from 0 (isotropic) to 1.
        rotation: Angle     // Counter-clockwise rotation of the direction from the tangent.
    }
}

// How light crossing a thin surface contributes to its diffuse response.
enum DiffuseTransmissionModel
{
    Split               // Divide the diffuse response between reflection and transmission as in KHR_materials_diffuse_transmission.
    TwoSidedFoliage     // Retain front reflection and add wrapped backlighting with a fixed forward lobe.
}

// Parameters of light scattering through a thin surface.
struct DiffuseTransmissionParameters
{
    public
    {
        factor:         f32     // Transmitted fraction for Split or backlighting strength for TwoSidedFoliage, 0 for none.
        color:          Vector3 = {1, 1, 1}     // Linear color of the transmitted light.
        directionality: f32     // Forward scattering strength for Split, from 0 (Lambertian) to 1.
        model:          DiffuseTransmissionModel = .Split     // How transmission combines with reflection.
    }
}

// Parameters of diffuse scattering in a solid dielectric such as skin or wax.
struct SubsurfaceParameters
{
    public
    {
        factor:       f32                     // Share of the diffuse lobe that scatters, from 0 to 1.
        radius:       Vector3                 // Red, green and blue scattering lengths in world units. Zero keeps that channel local.
        color:        Vector3 = {1, 1, 1}     // Linear scattering albedo when useBaseColor is false.
        useBaseColor: bool    = true          // Tints the diffused light with the sampled base color.
    }
}

// Parameters of a hair or fur surface, with mesh tangents pointing from root to tip.
//
// [[Prism.Material.baseColor]] specifies the linear transmittance of one crossing, or
// the apparent reflectance of a groom when 'usesReflectance' is set.
// [[Prism.Material.roughness]] controls the width of the fiber highlights.
struct FiberParameters
{
    public
    {
        enabled:         bool     // Uses the fiber model on a mesh with tangents.
        cuticleTilt:     Angle = Angle.fromDegrees(2)     // Tilt toward the root. The renderer clamps it to 0 through 10 degrees.
        usesReflectance: bool     // Estimates absorption from the sampled appearance color.
    }
}

// The vertex color channels that multiply a material's base color and opacity.
#[Swag.EnumFlags]
enum VertexColorChannels: u32
{
    None = 0     // The surface ignores the vertex colors.
    Rgb  = 1     // Linear RGB multiplies the base color.
    Alpha = 2    // Alpha multiplies the opacity.
    All = 3      // Both multiplications apply.
}

// Describes how a surface reflects and transmits light, after the glTF metallic-roughness model
// and its ratified material extensions.
//
// Factors are linear. Every texture input is a [[Prism.TextureRef]] in `textures`, indexed by
// [[Prism.TextureSlot]], so a renderer binds textures by walking one table. A texture value
// multiplies its factor, except for the normal and occlusion textures, which `normalScale` and
// `occlusionStrength` weaken. Every extension's parameters default to values that leave the
// metallic-roughness look unchanged, and [[Prism.Material.features]] reports the ones that do not.
//
// The layout is the one a renderer packs into GPU material records: a fixed table of texture
// references, then one small parameter block per feature. A new extension adds a block, a
// feature and slots, never a field per texture.
struct Material
{
    public
    {
        name:                String                            // Name given by the source file, possibly empty.
        materialShader:      u32 = NoMaterialShader            // Index in [[Prism.Scene.materialShaders]], or [[Prism.NoMaterialShader]].
        materialShaderParameters: Vector4                     // Values read by the shader selected in `materialShader`.
        extraShaderParameters:    Vector4                     // Additional values of the same shader, independent of the first four.
        displacementExtent:  f32                               // Maximum absolute world-space offset per axis in scene units, for culling.
        shaderTextures:      Array!{TextureRef}                // Additional linear samples addressed by index in the material shader.
        textures:            [TextureSlotCount] TextureRef     // Texture inputs, indexed by [[Prism.TextureSlot]].
        baseColor:           Vector4   = {1, 1, 1, 1}          // Linear base color and opacity.
        metallic:            f32       = 1                     // Metalness, from 0 (dielectric) to 1 (metal).
        roughness:           f32       = 1                     // Perceptual roughness, from 0 (mirror) to 1.
        parallaxDepthUv:     f32                               // Maximum apparent relief in UV0 units, from zero to 0.25, on opaque surfaces. Uses metallic-roughness R as height.
        normalScale:         f32       = 1                     // Scale of the X and Y components of the sampled normals.
        occlusionStrength:   f32       = 1                     // Share of the occlusion applied, from 0 (none) to 1 (all).
        emissive:            Vector3                           // Linear emitted color.
        visibleEmissionOnly: bool                              // Show emission to cameras and reflections without lighting other surfaces or sampling the mesh as a lamp.
        frontFaceShadow:     bool                              // Only faces oriented toward the light cast shadows.
        shadowless:          bool                              // Let direct light pass through without changing camera visibility.
        emissiveStrength:    f32       = 1                     // Multiplier of the emitted color, which may exceed 1.
        alphaMode:           AlphaMode = .Opaque               // How the base color's alpha covers the background.
        alphaCutoff:         f32       = 0.5                   // Smallest alpha drawn when `alphaMode` is `Mask`.
        doubleSided:         bool                              // Whether back faces are drawn too.
        unlit:               bool                              // Whether shading is replaced by the base color.
        ior:                 f32       = 1.5                   // Index of refraction of the dielectric part.
        specular:            SpecularParameters                // Dielectric specular layer.
        clearcoat:           ClearcoatParameters               // Clear coating layer.
        sheen:               SheenParameters                   // Sheen layer.
        transmission:        f32                               // Share of light transmitted through the surface, 0 for none.
        volume:              VolumeParameters                  // Volume bounded by the surface.
        iridescence:         IridescenceParameters             // Thin film over the surface.
        anisotropy:          AnisotropyParameters              // Anisotropic highlights.
        dispersion:          f32                               // Abbe-number based dispersion, 0 for none.
        diffuseTransmission: DiffuseTransmissionParameters     // Diffuse transmission through a thin surface.
        subsurface:          SubsurfaceParameters              // Diffuse scattering within a solid surface.
        fiber:               FiberParameters                   // Hair and fur reflectance along the mesh tangents.
        iris:                IrisParameters                    // Direct light that reaches a matte iris through its corneal cap.
        vertexColorChannels: VertexColorChannels = .All    // Channels that tint the surface; terrain keeps using all four as layer weights.
        reflectionStrength:  f32 = 1                           // Share of the environment reflection supplied by the Reflection texture, from 0 to 1.
        reflectionSphereMap: bool                              // Reads the Reflection texture as a mirror-ball projection instead of a latitude-longitude panorama.
        terrain:             TerrainMaterial                   // Layer palette read from the vertex's RGBA weights.
        wetnessResponse:     f32                               // Strength of the local wetness layer on an opaque lit surface, from 0 to 1. Zero opts out.
        ignoresDecals:       bool                              // Keeps the decals of the scene off the surface.
    }
}

impl Material
{
    // Returns the texture reference of `slot`.
    mtd const texture(slot: TextureSlot)->TextureRef => .textures[cast(u32, slot)]

    // Makes `slot` read `reference`.
    mtd setTexture(slot: TextureSlot, reference: TextureRef)
    {
        .textures[cast(u32, slot)] = reference
    }

    // Returns one bit per [[Prism.TextureSlot]] that names a texture, bit `n` for slot `n`.
    mtd const textureMask()->u32
    {
        var result: u32
        for reference, slot in .textures where reference.isPresent()
        {
            result |= 1 << cast(u32, slot)
        }

        return result
    }

    // Returns the features whose parameters change the material's look.
    //
    // A layer whose intensity is zero is absent whatever its texture holds, since every texture
    // multiplies its factor. A volume needs a thickness, and dispersion needs a volume.
    mtd const features()->MaterialFeatures
    {
        var result: #returntype
        if .unlit
        {
            result |= .Unlit
        }

        if .ior != 1.5
        {
            result |= .Ior
        }

        if .specular.factor != 1 or
           .specular.color != (Vector3{1, 1, 1}) or
           .texture(.Specular).isPresent() or
           .texture(.SpecularColor).isPresent()
        {
            result |= .Specular
        }

        if .clearcoat.factor > 0
        {
            result |= .Clearcoat
        }

        if .sheen.color != (Vector3{0, 0, 0})
        {
            result |= .Sheen
        }

        if .transmission > 0
        {
            result |= .Transmission
        }

        if .volume.thickness > 0
        {
            result |= .Volume
        }

        if .iridescence.factor > 0
        {
            result |= .Iridescence
        }

        if .anisotropy.strength > 0
        {
            result |= .Anisotropy
        }

        if .dispersion > 0 and .volume.thickness > 0
        {
            result |= .Dispersion
        }

        if .diffuseTransmission.factor > 0
        {
            result |= .DiffuseTransmission
        }

        let radius = .subsurface.radius
        if .subsurface.factor > 0 and (radius.x > 0 or radius.y > 0 or radius.z > 0)
        {
            result |= .Subsurface
        }

        if .fiber.enabled
        {
            result |= .Fiber
        }

        for reference, slot in .textures where slot != cast(u32, TextureSlot.Reflection) and reference.isPresent() and not reference.transform.isIdentity()
        {
            result |= .TextureTransform
            break
        }

        return result
    }

    // Reports whether shading reads the tangent frame of the surface.
    //
    // A normal texture, a clearcoat normal texture under a clearcoat layer, anisotropy and fibers orient
    // their values along the tangent, and a material shader can write a tangent-space normal; an unlit
    // material reads none. A primitive drawn with such a
    // material needs tangents, which [[Prism.Primitive.generateTangents]] provides when the source
    // file has none.
    mtd const readsTangentFrame()->bool
    {
        if .unlit
        {
            return false
        }

        return .texture(.Normal).isPresent() or
               .materialShader != NoMaterialShader or
               (.clearcoat.factor > 0 and .texture(.ClearcoatNormal).isPresent()) or
               .anisotropy.strength > 0 or
               .fiber.enabled
    }

    // Returns the texture coordinate set that orients the tangent frame.
    //
    // It is the set of the normal texture, as glTF specifies for generated tangents, else of the
    // clearcoat normal texture, else of the anisotropy texture, else set 0.
    mtd const tangentTexCoord()->u32
    {
        for slot in [TextureSlot.Normal, TextureSlot.ClearcoatNormal, TextureSlot.Anisotropy] where .texture(slot).isPresent()
        {
            return .texture(slot).texCoord
        }

        return 0
    }
}
