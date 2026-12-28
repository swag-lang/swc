// The fragment stage of the G-buffer pass of Prism, from `forward.frag` and `material.glsl`, whose comments explain it.
//
// One module serves every material: a specialization tells what each one has.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias U32x2  = #simd [2] u32
alias U32x4  = #simd [4] u32
alias Matrix = [4] F32x4

struct FrameRecord
{
    viewProjection, inverseViewProjection:                                        Matrix
    cameraPosition, lightDirection, lightColor, exposure, viewport:               F32x4
    screenTextures, contactShadows, emissiveLighting, indirectOcclusion, glassTextures, glassExit: U32x4
    transmissionDepth, transparentLayers, fogVolume:                              U32x4
    fogView:                                                                      F32x4
    unjitteredViewProjection, previousViewProjection, environmentRotation:        Matrix
    environmentParams:                                                            F32x4
    environmentMaps, environmentSamplers, transmissionSource, previousTransforms: U32x4
    fogProfile, fogExtra, fogRadiance, fogAmbient:                                F32x4
    fogLights:                                                                    U32x4
    lens:                                                                         F32x4
}

struct MaterialRecord
{
    baseColor, emissive, surface, dielectric, specularColor, clearcoat, sheen, volume, attenuationColor, iridescence: F32x4
    anisotropy, diffuseTransmission: F32x4
    textures: [40] F32x4
    maps:     [20] U32x2
}

struct ForwardPush
{
    lightData, drawTable, materialTable, drawIndex, materialIndex, probeVolume, probeData: u32
    levelFade, casterOffset: f32
    drawSlots, frameRecord, visibilityDraw: u32
}

struct ForwardVarying
{
    #[Swag.Shader.Smooth(0)]
    position:     F32x3
    normal:       F32x3
    tangent:      F32x4
    texCoords:    [4] F32x2
    color:        F32x4
    currentClip:  F32x4
    previousClip: F32x4
    #[Swag.Shader.Flat(14)]
    visibilityDraw: u32
}

struct GBuffer
{
    surface, motion, reflectance: F32x4
    visibility: U32x2
}

// What a material has, one bit each.
#[Swag.EnumFlags]
enum Feature: u32
{
    AlphaMask
    BaseColorMap
    OpacityMap
    NormalMap
    MetallicRoughnessMap
    EmissiveMap
    TextureTransform
    VertexColor
    Specular
    SpecularMap
    SpecularColorMap
    ViewTextures
    Dielectric
    FlatNormals
    Unlit
    Transmission
    TransmissionMap
    DiffuseTransmission
}

struct MaterialKey
{
    features:     Feature
    texCoordSets: u32
}

enum Slot: u32
{
    BaseColor           = 0
    MetallicRoughness   = 1
    Normal              = 2
    Emissive            = 4
    Transmission        = 10
    Specular            = 12
    SpecularColor       = 13
    DiffuseTransmission = 17
    Opacity             = 19
}

// What reads a material at a fragment.
struct Reader
{
    frame:     *const FrameRecord
    record:    *const MaterialRecord
    input:     *const ForwardVarying
    key:       MaterialKey
    texCoords: [4] F32x2     // The sets that the mesh has, then the first one
}

func dot2(a, b: F32x2)->f32            => a.x * b.x + a.y * b.y
func splat(x: f32)->F32x3              => [x, x, x]
func extended(v: F32x3, w: f32)->F32x4 => [v.x, v.y, v.z, w]
func clamp(x, low, high: f32)->f32     => Swag.min(Swag.max(x, low), high)
func normalize(v: F32x3)->F32x3        => v * (1 / Swag.sqrt(Swag.vecDot(v, v)))
func cross(a, b: F32x3)->F32x3         => a.yzx * b.zxy - a.zxy * b.yzx

impl Reader
{
    mtd const has(feature: Feature)->bool => (.key.features & feature) != 0

    mtd const map(slot: Slot, at: F32x2)->F32x4 => .texture(.record.maps[cast(u32, slot)].x, slot, at)

    mtd const texture(texture: u32, slot: Slot, at: F32x2)->F32x4
    {
        return Shader.sample(Shader.texture2D(0, 0, texture), Shader.sampler(0, 1, .record.maps[cast(u32, slot)].y), at, .frame.viewport.w)
    }

    // Reads a map of the shape of the reflection, which the detail of the others would alias.
    mtd const lobe(slot: Slot, at: F32x2)->F32x4
    {
        let map = .record.maps[cast(u32, slot)]
        return Shader.sample(Shader.texture2D(0, 0, map.x), Shader.sampler(0, 1, map.y), at)
    }

    mtd const texCoord(slot: Slot)->F32x2
    {
        let place = cast(u32, slot) * 2
        let row   = .record.textures[place]
        var uv    = .texCoords[.key.texCoordSets > 1 ? clampSet(cast(s32, row.w)) : 0]

        if .has(.TextureTransform)
        {
            let next = .record.textures[place + 1]
            uv = [dot2(row.xy, uv) + row.z, dot2(next.xy, uv) + next.z]
        }

        return uv
    }

    mtd const isView(slot: Slot)->bool => (cast(u32, .record.emissive.w) & (1_u32 << cast(u32, slot))) != 0

    mtd const viewColor(color: F32x4, slot: Slot)->F32x4
    {
        if not .has(.ViewTextures) or not .isView(slot)
        {
            return color
        }

        let rgb = color.xyz
        return extended(Swag.vecSelect(rgb > splat(0.04045), Swag.pow((rgb + 0.055) / 1.055, splat(2.4)), rgb / 12.92), color.w)
    }

    mtd const baseColor()->F32x4
    {
        var color = .record.baseColor
        if .has(.BaseColorMap)
        {
            color *= .viewColor(.map(.BaseColor, .texCoord(.BaseColor)), .BaseColor)
        }

        if .has(.OpacityMap)
        {
            color.w *= .map(.Opacity, .texCoord(.Opacity)).x
        }

        return .has(.VertexColor) ? color * .input.color : color
    }

    mtd const normalMap(uv: F32x2)->F32x3
    {
        var mapped = .map(.Normal, uv).xyz
        let depth  = cast(u32, .record.textures[cast(u32, Slot.Normal) * 2 + 1].w)
        if depth != 0 and not .isView(.Normal)
        {
            mapped.z = .texture(depth, .Normal, uv).x
        }

        if mapped.z == 0
        {
            let xy = mapped.xy * 2 - 1
            mapped.z = 0.5 + 0.5 * Swag.sqrt(Swag.max(1 - dot2(xy, xy), 0))
        }

        return mapped
    }
}

func clampSet(set: s32)->u32 => cast(u32, Swag.min(Swag.max(set, 0), 3))

func filteredRoughness(n: F32x3, roughness, slopeVariance: f32)->f32
{
    let dx       = Shader.dFdx(n)
    let dy       = Shader.dFdy(n)
    let variance = 0.15915494 * (Swag.vecDot(dx, dx) + Swag.vecDot(dy, dy))
    let kernel   = Swag.min(2 * variance + slopeVariance, 0.18)
    let alpha2   = roughness * roughness * roughness * roughness
    return Swag.sqrt(Swag.sqrt(clamp(alpha2 + kernel, 0, 1)))
}

func encodeOctahedral(normal: F32x3)->F32x2
{
    let size          = Swag.abs(normal)
    let n             = normal / (size.x + size.y + size.z)
    let folds:  F32x2 = [n.x >= 0 ? 1.0_f32 : -1.0, n.y >= 0 ? 1.0_f32 : -1.0]
    let folded: F32x2 = n.z >= 0 ? n.xy : (1 - Swag.abs(n.yx)) * folds
    return folded * 0.5 + 0.5
}

#[Swag.Shader.Fragment]
func fillGBuffer(input: ForwardVarying, push: ForwardPush, #[Swag.Shader.Specialize] key: MaterialKey)->GBuffer
{
    let frame  = ref Shader.readBuffer!{FrameRecord}(0, 2, push.frameRecord)[0]
    let record = ref Shader.readBuffer!{MaterialRecord}(0, 2, push.materialTable)[push.materialIndex]
    var read   = Reader{frame, record, ref input, key}
    for i in 4
    {
        read.texCoords[i] = i < key.texCoordSets ? input.texCoords[i] : input.texCoords[0]
    }

    let isFront = Shader.isFrontFacing()
    var shape   = input.normal
    if read.has(.FlatNormals)
    {
        let toward: F32x3 = frame.lens.y == 0
                            ? frame.cameraPosition.xyz - input.position
                            : -[frame.viewProjection[0].z, frame.viewProjection[1].z, frame.viewProjection[2].z]
        let face = normalize(cross(Shader.dFdx(input.position), Shader.dFdy(input.position)))
        shape = (Swag.vecDot(face, toward) < 0) == isFront ? -face : face
    }

    let baseColor = read.baseColor()
    if read.has(.AlphaMask) and baseColor.w < record.dielectric.z
    {
        Shader.demoteFragment()
    }

    var ng       = normalize(shape)
    var t        = input.tangent.xyz - ng * Swag.vecDot(ng, input.tangent.xyz)
    let hasFrame = Swag.vecDot(t, t) > 1e-12
    var b: F32x3
    if hasFrame
    {
        t = normalize(t)
        b = cross(ng, t) * (input.tangent.w < 0 ? -1.0_f32 : 1.0)
    }
    else
    {
        let axis: F32x3 = Swag.abs(ng.y) < 0.999 ? [0, 1, 0] : [1, 0, 0]
        t = normalize(cross(axis, ng))
        b = cross(ng, t)
    }

    if not isFront
    {
        ng = -ng
        t  = -t
        b  = -b
    }

    var n        = ng
    var variance = 0.0_f32
    if read.has(.NormalMap) and hasFrame
    {
        let tilted     = read.normalMap(read.texCoord(.Normal)) * 2 - 1
        let scale      = record.surface.z
        let meanLength = Swag.min(Swag.sqrt(Swag.vecDot(tilted, tilted)) + 0.0068, 1)
        variance = scale * scale * (1 - meanLength) / Swag.max(meanLength, 1e-4)
        let turned = t * (tilted.x * scale) + b * (tilted.y * scale) + ng * tilted.z
        let size   = Swag.vecDot(turned, turned)
        n = size > 1e-12 ? turned * (1 / Swag.sqrt(size)) : ng
    }

    var metallic  = read.has(.Dielectric) ? 0.0_f32 : record.surface.x
    var roughness = record.surface.y
    if read.has(.MetallicRoughnessMap)
    {
        let mapped = read.lobe(.MetallicRoughness, read.texCoord(.MetallicRoughness))
        roughness *= mapped.y
        metallic  *= mapped.z
    }

    metallic  = clamp(metallic, 0, 1)
    roughness = filteredRoughness(n, clamp(roughness, 0, 1), variance)

    let ratio  = (record.dielectric.x - 1) / (record.dielectric.x + 1)
    var f0     = splat(ratio * ratio)
    var weight = 1.0_f32
    if read.has(.Specular)
    {
        var tint = record.specularColor.xyz
        weight = record.dielectric.y
        if read.has(.SpecularMap)
        {
            weight *= read.map(.Specular, read.texCoord(.Specular)).w
        }

        if read.has(.SpecularColorMap)
        {
            tint *= read.map(.SpecularColor, read.texCoord(.SpecularColor)).xyz
        }

        f0 = Swag.min(f0 * tint, splat(1))
    }

    var emissive = record.emissive.xyz
    if read.has(.EmissiveMap)
    {
        emissive *= read.viewColor(read.map(.Emissive, read.texCoord(.Emissive)), .Emissive).xyz
    }

    var passed = 0.0_f32
    if read.has(.Transmission)
    {
        passed = record.dielectric.w
        if read.has(.TransmissionMap)
        {
            passed *= read.map(.Transmission, read.texCoord(.Transmission)).x
        }
    }

    let spread = read.has(.DiffuseTransmission) ? record.diffuseTransmission.w : 0
    var reflectance: F32x4
    if read.has(.Unlit)
    {
        roughness = 1
        metallic  = 0
    }
    else
    {
        let albedo     = baseColor.xyz * (1 - metallic) * (1 - f0 * weight) * ((1 - passed) * (1 - spread))
        let isStandard = weight == 1 and Swag.vecAll(Swag.abs(f0 - 0.04) <= splat(1e-6))
        let eligible   = ((isStandard ? 255.0_f32 : 254.0) - (spread > 0 ? 2.0_f32 : 0.0)) / 255
        reflectance = extended(albedo, Swag.vecAny(emissive > splat(0)) ? 0 : eligible)
    }

    let packed          = encodeOctahedral(n)
    let depth           = frame.lens.w == 0 ? input.previousClip.w : frame.lens.z + (input.previousClip.z * 0.5 + 0.5) * frame.lens.w
    let wasVisible      = depth > 0
    let velocity: F32x2 = wasVisible
                          ? (input.currentClip.xy / input.currentClip.w - input.previousClip.xy / input.previousClip.w) * 0.5
                          : [0, 0]
    let reactive = cast(u32, record.emissive.w) != 0 ? 0.9_f32 : 0
    return {surface: [packed.x, packed.y, roughness, metallic],
            motion: [velocity.x, velocity.y, wasVisible ? Swag.log2(depth) : -65504, reactive],
            reflectance: reflectance,
            visibility: [(input.visibilityDraw + 1) << 1 | (isFront ? 1_u32 : 0), Shader.primitiveIndex()]}
}
