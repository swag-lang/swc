#global #[Swag.StrictSafety]
#global namespace Gltf

using Core, Core.Math

// An absent index in the document. It equals `NoMesh`, `NoMaterial` and `NoTexture`.
const Missing = Swag.U32.Max

// Topologies of a primitive, the values of its `mode`.
const PointsMode        = 0_u32
const LinesMode         = 1_u32
const LineLoopMode      = 2_u32
const LineStripMode     = 3_u32
const TrianglesMode     = 4_u32
const TriangleStripMode = 5_u32
const TriangleFanMode   = 6_u32

// Texture coordinate sets the importer reads, `TEXCOORD_0` to `TEXCOORD_3`. A vertex format has
// a fixed attribute budget, and no published sample uses more than two sets.
const MaxTexCoordSets = 4_u32

// Joint influence sets the importer reads, `JOINTS_0` and `WEIGHTS_0` to `JOINTS_3` and
// `WEIGHTS_3`: sixteen joints per vertex.
const MaxInfluenceSets = 4_u32

// Marks an extension object that has no property of its own, such as `KHR_materials_unlit`:
// the decoder reads it field by field and then records that it was present.
struct PresenceEntry
{
    present: bool
}

impl Serialization.ISerialize for PresenceEntry
{
    mtd impl read(_: Serialization.IDecoder)->bool                                                  => false
    mtd impl write(_: Serialization.IEncoder)->bool                                                 => false
    mtd impl readElement(_: Swag.TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool        => false
    mtd impl writeElement(_: Swag.TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool => false

    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder)
    {
        .present = true
    }
}

// The subset of the glTF 2.0 schema the importer reads. Unknown properties are skipped.
struct Asset
{
    version:    String
    minVersion: String
}

struct SceneEntry
{
    nodes: Array!{u32}
}

struct NodeLightEntry
{
    light: u32 = Missing
}

struct InstancingAttributes
{
    #[Serialization.Key("TRANSLATION")]
    translation: u32 = Missing
    #[Serialization.Key("ROTATION")]
    rotation: u32 = Missing
    #[Serialization.Key("SCALE")]
    scale: u32 = Missing
}

struct InstancingEntry
{
    attributes: InstancingAttributes
}

struct VisibilityEntry
{
    visible: bool = true
}

struct NodeExtensions
{
    KHR_lights_punctual:     NodeLightEntry
    EXT_mesh_gpu_instancing: InstancingEntry
    KHR_node_visibility:     VisibilityEntry
}

struct NodeEntry
{
    name:        String
    children:    Array!{u32}
    mesh:        u32 = Missing
    camera:      u32 = Missing
    skin:        u32 = Missing
    weights:     Array!{f32}
    translation: Array!{f32}
    rotation:    Array!{f32}
    scale:       Array!{f32}
    matrix:      Array!{f32}
    extensions:  NodeExtensions
}

// The attributes of a primitive, or the attribute identifiers of a compressed primitive.
struct Attributes
{
    #[Serialization.Key("POSITION")]
    position: u32 = Missing
    #[Serialization.Key("NORMAL")]
    normal: u32 = Missing
    #[Serialization.Key("TANGENT")]
    tangent: u32 = Missing
    #[Serialization.Key("TEXCOORD_0")]
    texCoord0: u32 = Missing
    #[Serialization.Key("TEXCOORD_1")]
    texCoord1: u32 = Missing
    #[Serialization.Key("TEXCOORD_2")]
    texCoord2: u32 = Missing
    #[Serialization.Key("TEXCOORD_3")]
    texCoord3: u32 = Missing
    #[Serialization.Key("COLOR_0")]
    color0: u32 = Missing
    #[Serialization.Key("JOINTS_0")]
    joints0: u32 = Missing
    #[Serialization.Key("JOINTS_1")]
    joints1: u32 = Missing
    #[Serialization.Key("JOINTS_2")]
    joints2: u32 = Missing
    #[Serialization.Key("JOINTS_3")]
    joints3: u32 = Missing
    #[Serialization.Key("JOINTS_4")]
    joints4: u32 = Missing     // Only detected, to say that the sets beyond the fourth are not read.
    #[Serialization.Key("WEIGHTS_0")]
    weights0: u32 = Missing
    #[Serialization.Key("WEIGHTS_1")]
    weights1: u32 = Missing
    #[Serialization.Key("WEIGHTS_2")]
    weights2: u32 = Missing
    #[Serialization.Key("WEIGHTS_3")]
    weights3: u32 = Missing
}

impl Attributes
{
    // Returns the accessor of texture coordinate set `set`, below `MaxTexCoordSets`.
    mtd const texCoord(set: u32)->u32
    {
        switch set
        {
        case 0:  return .texCoord0
        case 1:  return .texCoord1
        case 2:  return .texCoord2
        default: return .texCoord3
        }
    }

    // Returns the accessors of joint influence set `set`, below `MaxInfluenceSets`.
    mtd const influences(set: u32)->struct {joints: u32, weights: u32}
    {
        switch set
        {
        case 0:  return {.joints0, .weights0}
        case 1:  return {.joints1, .weights1}
        case 2:  return {.joints2, .weights2}
        default: return {.joints3, .weights3}
        }
    }
}

// The attributes one morph target offsets.
struct TargetAttributes
{
    #[Serialization.Key("POSITION")]
    position: u32 = Missing
    #[Serialization.Key("NORMAL")]
    normal: u32 = Missing
    #[Serialization.Key("TANGENT")]
    tangent: u32 = Missing

    // The offsets below are only detected, to say that they are not read.
    #[Serialization.Key("TEXCOORD_0")]
    texCoord0: u32 = Missing
    #[Serialization.Key("TEXCOORD_1")]
    texCoord1: u32 = Missing
    #[Serialization.Key("COLOR_0")]
    color0: u32 = Missing
}

struct VariantMappingEntry
{
    material: u32 = Missing
    variants: Array!{u32}
}

struct PrimitiveVariantsEntry
{
    mappings: Array!{VariantMappingEntry}
}

struct CompressedPrimitiveEntry
{
    bufferView: u32 = Missing
    attributes: Attributes
}

struct PrimitiveExtensions
{
    KHR_materials_variants:     PrimitiveVariantsEntry
    KHR_draco_mesh_compression: CompressedPrimitiveEntry
}

struct PrimitiveEntry
{
    attributes: Attributes
    indices:    u32 = Missing
    material:   u32 = Missing
    mode:       u32 = TrianglesMode
    targets:    Array!{TargetAttributes}
    extensions: PrimitiveExtensions
}

struct MeshWindEntry
{
    branchBend:  f32
    leafFlutter: f32
}

struct MeshExtensions
{
    PRISM_mesh_wind: MeshWindEntry
}

struct MeshEntry
{
    name:       String
    primitives: Array!{PrimitiveEntry}
    weights:    Array!{f32}
    extensions: MeshExtensions
}

struct SkinEntry
{
    name:     String
    joints:   Array!{u32}
    inverseBindMatrices: u32 = Missing
    skeleton: u32 = Missing
}

struct AnimationPointerEntry
{
    pointer: String
}

struct ChannelTargetExtensions
{
    KHR_animation_pointer: AnimationPointerEntry
}

struct ChannelTargetEntry
{
    node:       u32 = Missing
    path:       String
    extensions: ChannelTargetExtensions
}

struct ChannelEntry
{
    sampler: u32 = Missing
    target:  ChannelTargetEntry
}

struct AnimationSamplerEntry
{
    input:         u32 = Missing
    output:        u32 = Missing
    interpolation: String
}

struct AnimationEntry
{
    name:     String
    channels: Array!{ChannelEntry}
    samplers: Array!{AnimationSamplerEntry}
}

struct SparseIndices
{
    bufferView:    u32 = Missing
    byteOffset:    u64
    componentType: u32
}

struct SparseValues
{
    bufferView: u32 = Missing
    byteOffset: u64
}

struct Sparse
{
    count:   u64
    indices: SparseIndices
    values:  SparseValues
}

struct AccessorEntry
{
    bufferView:    u32 = Missing
    byteOffset:    u64
    componentType: u32
    normalized:    bool
    count:         u64
    #[Serialization.Key("type")]
    kind:   String
    sparse: Sparse
    min:    Array!{f32}
    max:    Array!{f32}
}

// The shape shared by `EXT_meshopt_compression` and `KHR_meshopt_compression`.
struct CompressedViewEntry
{
    buffer:     u32 = Missing
    byteOffset: u64
    byteLength: u64
    byteStride: u64
    count:      u64
    mode:       String
    filter:     String
}

struct BufferViewExtensions
{
    EXT_meshopt_compression: CompressedViewEntry
    KHR_meshopt_compression: CompressedViewEntry
}

struct BufferViewEntry
{
    buffer:     u32 = Missing
    byteOffset: u64
    byteLength: u64
    byteStride: u64
    extensions: BufferViewExtensions
}

struct FallbackEntry
{
    fallback: bool
}

struct BufferExtensions
{
    EXT_meshopt_compression: FallbackEntry
    KHR_meshopt_compression: FallbackEntry
}

struct BufferEntry
{
    uri:        String
    byteLength: u64
    extensions: BufferExtensions
}

struct TextureTransformEntry
{
    offset:   Array!{f32}
    rotation: f32
    scale:    Array!{f32}
    texCoord: u32 = Missing
}

struct TextureInfoExtensions
{
    KHR_texture_transform: TextureTransformEntry
}

// Every texture reference: `scale` is read for normal textures, `strength` for occlusion ones.
struct TextureInfo
{
    index:      u32 = Missing
    texCoord:   u32
    scale:      f32 = 1
    strength:   f32 = 1
    extensions: TextureInfoExtensions
}

struct MetallicRoughness
{
    baseColorFactor:          Array!{f32}
    baseColorTexture:         TextureInfo
    metallicFactor:           f32 = 1
    roughnessFactor:          f32 = 1
    metallicRoughnessTexture: TextureInfo
}

// The core of a material in the older model, which gives a reflectance and a glossiness.
struct SpecularGlossinessEntry
{
    diffuseFactor:    Array!{f32}
    diffuseTexture:   TextureInfo
    specularFactor:   Array!{f32}
    glossinessFactor: f32 = 1
    specularGlossinessTexture: TextureInfo
    #[Serialization.NoSerialize]
    present: bool
}

impl Serialization.ISerialize for SpecularGlossinessEntry
{
    mtd impl read(_: Serialization.IDecoder)->bool                                                  => false
    mtd impl write(_: Serialization.IEncoder)->bool                                                 => false
    mtd impl readElement(_: Swag.TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool        => false
    mtd impl writeElement(_: Swag.TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool => false

    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder)
    {
        .present = true
    }
}

struct EmissiveStrengthEntry
{
    emissiveStrength: f32 = 1
}

struct IorEntry
{
    ior: f32 = 1.5
}

struct SpecularEntry
{
    specularFactor:       f32 = 1
    specularTexture:      TextureInfo
    specularColorFactor:  Array!{f32}
    specularColorTexture: TextureInfo
}

struct ClearcoatEntry
{
    clearcoatFactor:           f32
    clearcoatTexture:          TextureInfo
    clearcoatRoughnessFactor:  f32
    clearcoatRoughnessTexture: TextureInfo
    clearcoatNormalTexture:    TextureInfo
}

struct SheenEntry
{
    sheenColorFactor:      Array!{f32}
    sheenColorTexture:     TextureInfo
    sheenRoughnessFactor:  f32
    sheenRoughnessTexture: TextureInfo
}

struct TransmissionEntry
{
    transmissionFactor:  f32
    transmissionTexture: TextureInfo
}

struct VolumeEntry
{
    thicknessFactor:     f32
    thicknessTexture:    TextureInfo
    attenuationDistance: f32 = Swag.F32.Inf
    attenuationColor:    Array!{f32}
}

struct IridescenceEntry
{
    iridescenceFactor:           f32
    iridescenceTexture:          TextureInfo
    iridescenceIor:              f32 = 1.3
    iridescenceThicknessMinimum: f32 = 100
    iridescenceThicknessMaximum: f32 = 400
    iridescenceThicknessTexture: TextureInfo
}

struct AnisotropyEntry
{
    anisotropyStrength: f32
    anisotropyRotation: f32
    anisotropyTexture:  TextureInfo
}

struct DispersionEntry
{
    dispersion: f32
}

struct DiffuseTransmissionEntry
{
    diffuseTransmissionFactor:       f32
    diffuseTransmissionTexture:      TextureInfo
    diffuseTransmissionColorFactor:  Array!{f32}
    diffuseTransmissionColorTexture: TextureInfo
}

struct PrismDiffuseTransmissionEntry
{
    directionality: f32
}

struct MaterialExtensions
{
    PRISM_diffuse_transmission:          PrismDiffuseTransmissionEntry
    KHR_materials_emissive_strength:     EmissiveStrengthEntry
    KHR_materials_ior:                   IorEntry
    KHR_materials_specular:              SpecularEntry
    KHR_materials_clearcoat:             ClearcoatEntry
    KHR_materials_sheen:                 SheenEntry
    KHR_materials_transmission:          TransmissionEntry
    KHR_materials_volume:                VolumeEntry
    KHR_materials_iridescence:           IridescenceEntry
    KHR_materials_anisotropy:            AnisotropyEntry
    KHR_materials_dispersion:            DispersionEntry
    KHR_materials_diffuse_transmission:  DiffuseTransmissionEntry
    KHR_materials_unlit:                 PresenceEntry
    KHR_materials_pbrSpecularGlossiness: SpecularGlossinessEntry
}

struct MaterialEntry
{
    name:                 String
    pbrMetallicRoughness: MetallicRoughness
    normalTexture:        TextureInfo
    occlusionTexture:     TextureInfo
    emissiveTexture:      TextureInfo
    emissiveFactor:       Array!{f32}
    alphaMode:            String
    alphaCutoff:          f32 = 0.5
    doubleSided:          bool
    extensions:           MaterialExtensions
}

struct SamplerEntry
{
    name:      String
    magFilter: u32
    minFilter: u32
    wrapS:     u32 = 10497
    wrapT:     u32 = 10497
}

// The shape shared by every extension that gives a texture another image source.
struct TextureSourceEntry
{
    source: u32 = Missing
}

struct TextureExtensions
{
    KHR_texture_basisu: TextureSourceEntry
    EXT_texture_webp:   TextureSourceEntry
    EXT_texture_avif:   TextureSourceEntry
    MSFT_texture_dds:   TextureSourceEntry
}

struct TextureEntry
{
    name:       String
    source:     u32 = Missing
    sampler:    u32 = Missing
    extensions: TextureExtensions
}

struct PerspectiveEntry
{
    aspectRatio: f32
    yfov:        f32
    zfar:        f32
    znear:       f32
}

struct OrthographicEntry
{
    xmag:  f32
    ymag:  f32
    zfar:  f32
    znear: f32
}

struct CameraLighting
{
    compensation:   f32
    exposureLimits: Array!{f32}
}

struct CameraExtensions
{
    PRISM_lighting: CameraLighting
}

struct CameraEntry
{
    extensions: CameraExtensions
    name:       String
    #[Serialization.Key("type")]
    kind:         String
    perspective:  PerspectiveEntry
    orthographic: OrthographicEntry
}

struct SpotEntry
{
    innerConeAngle: f32
    outerConeAngle: f32 = 0.7853981634
}

struct LightEntry
{
    name:      String
    color:     Array!{f32}
    intensity: f32 = 1
    #[Serialization.Key("type")]
    kind:  String
    range: f32
    spot:  SpotEntry
}

struct LightsEntry
{
    lights: Array!{LightEntry}
}

struct VariantEntry
{
    name: String
}

struct VariantsEntry
{
    variants: Array!{VariantEntry}
}

struct RectangleEntry
{
    light:  u32 = Missing
    width:  f32
    height: f32
    visibleFraction: f32 = 1
}

struct HeightFogEntry
{
    density:       f32
    baseHeight:    f32
    heightFalloff: f32
    albedo:        f32 = 1
    anisotropy:    f32
    maxDistance:   f32 = 120
}

struct MeteringEntry
{
    min:           Array!{f32}
    max:           Array!{f32}
    blend:         f32
    exposure:      Array!{f32}
    colorGain:     Array!{f32}
    filmCurve:     Array!{f32}
    colorPower:    Array!{f32}
    shadows:       Array!{f32}
    localContrast: Array!{f32}
    saturation:    f32 = 1
}

struct LightingEntry
{
    visibleEmissionOnly: Array!{u32}
    shadowless:          Array!{u32}
    frontFaceShadow:     Array!{u32}
    sourceRadii:         Array!{f32}
    meteringVolumes:     Array!{MeteringEntry}
    exposure:            Array!{f32}
    colorGain:           Array!{f32}
    filmCurve:           Array!{f32}
    colorPower:          Array!{f32}
    shadows:             Array!{f32}
    localContrast:       Array!{f32}
    saturation:          f32 = 1
    fog:                 HeightFogEntry
    scattering:          Array!{f32}
    sky:                 Array!{f32}
    indirect:            Array!{f32}
    rectangles:          Array!{RectangleEntry}
}

struct DecalEntry
{
    facing:   f32
    material: u32 = Missing
    matrix:   Array!{f32}
}

struct DecalsEntry
{
    decals: Array!{DecalEntry}
}

struct DocumentExtensions
{
    PRISM_lighting:         LightingEntry
    PRISM_decals:           DecalsEntry
    KHR_lights_punctual:    LightsEntry
    KHR_materials_variants: VariantsEntry
}

struct ImageEntry
{
    name:       String
    uri:        String
    mimeType:   String
    bufferView: u32 = Missing
}

struct Document
{
    asset:              Asset
    extensionsUsed:     Array!{String}
    extensionsRequired: Array!{String}
    scene:              u32 = Missing
    scenes:             Array!{SceneEntry}
    nodes:              Array!{NodeEntry}
    meshes:             Array!{MeshEntry}
    accessors:          Array!{AccessorEntry}
    bufferViews:        Array!{BufferViewEntry}
    buffers:            Array!{BufferEntry}
    materials:          Array!{MaterialEntry}
    textures:           Array!{TextureEntry}
    images:             Array!{ImageEntry}
    samplers:           Array!{SamplerEntry}
    cameras:            Array!{CameraEntry}
    skins:              Array!{SkinEntry}
    animations:         Array!{AnimationEntry}
    extensions:         DocumentExtensions
}
