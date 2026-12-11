#global namespace Gltf

using Core, Core.Math

// An absent index in the document. It equals `NoMesh`, `NoMaterial` and `NoTexture`.
const Missing = Swag.U32.Max

const TrianglesMode = 4_u32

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

struct NodeEntry
{
    name:        String
    children:    Array!{u32}
    mesh:        u32 = Missing
    translation: Array!{f32}
    rotation:    Array!{f32}
    scale:       Array!{f32}
    matrix:      Array!{f32}
}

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
}

struct PrimitiveEntry
{
    attributes: Attributes
    indices:    u32 = Missing
    material:   u32 = Missing
    mode:       u32 = TrianglesMode
}

struct MeshEntry
{
    name:       String
    primitives: Array!{PrimitiveEntry}
}

struct Sparse
{
    count: u64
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
}

struct BufferViewEntry
{
    buffer:     u32 = Missing
    byteOffset: u64
    byteLength: u64
    byteStride: u64
}

struct BufferEntry
{
    uri:        String
    byteLength: u64
}

struct TextureInfo
{
    index:    u32 = Missing
    texCoord: u32
}

struct NormalTextureInfo
{
    index:    u32 = Missing
    texCoord: u32
    scale:    f32 = 1
}

struct OcclusionTextureInfo
{
    index:    u32 = Missing
    texCoord: u32
    strength: f32 = 1
}

struct MetallicRoughness
{
    baseColorFactor:          Array!{f32}
    baseColorTexture:         TextureInfo
    metallicFactor:           f32 = 1
    roughnessFactor:          f32 = 1
    metallicRoughnessTexture: TextureInfo
}

struct MaterialEntry
{
    name:                 String
    pbrMetallicRoughness: MetallicRoughness
    normalTexture:        NormalTextureInfo
    occlusionTexture:     OcclusionTextureInfo
    emissiveTexture:      TextureInfo
    emissiveFactor:       Array!{f32}
    doubleSided:          bool
}

struct TextureEntry
{
    source: u32 = Missing
}

struct ImageEntry
{
    uri:        String
    mimeType:   String
    bufferView: u32 = Missing
}

struct Document
{
    asset:              Asset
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
}
