#version 450
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
#define PRISM_VULKAN 1
layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
layout(set = 0, binding = 0) uniform texture3D prismTextures3D[];
layout(set = 0, binding = 0) uniform texture2DArray prismTextures2DArray[];
layout(set = 0, binding = 0) uniform utexture2D prismUTextures2D[];
layout(set = 0, binding = 0) uniform texture2DMS prismTextures2DMS[];
layout(set = 0, binding = 1) uniform sampler prismSamplers[];
#define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
#define PRISM_TEXTURE_2D(name)
#define PRISM_TEXTURE_CUBE(name)
#define prismTexture2D(name, textureIndex, samplerIndex) sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureCube(name, textureIndex, samplerIndex) samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture2DShadow(textureIndex, samplerIndex) sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture3D(textureIndex, samplerIndex) sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureArray(textureIndex, samplerIndex) sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismUTexture2D(textureIndex) prismUTextures2D[nonuniformEXT(textureIndex)]
#define prismTexture2DMS(textureIndex) prismTextures2DMS[nonuniformEXT(textureIndex)]
#define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
#define PRISM_BUFFER_INSTANCE(name) name[]
#define prismBuffer(name, index) name[nonuniformEXT(index)]


// Vertex stage of a resolve of the visibility buffer (std.prism.028, Prism.VisibilityTiles): two
// triangles over each tile of 8 by 8 pixels in the list of the permutation the resolve shades,
// one instance per tile, which the classification counted in the resolve's indirect draw.
PRISM_PUSH_CONSTANTS
{
    layout(offset = 48) uvec4 visibility;   // Then the permutation resolved, from one (Prism.VisibilityResolveConstants).
    uvec4 tiles;                            // Buffer table entry of the tiles of each permutation, tiles a list holds, tiles a row.
    uvec4 size;                             // Width and height of the view.
} push;

PRISM_BUFFER(VisibilityTileWords) { uint values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityTileWords);

void main()
{
    uint  tile   = prismBuffer(prismVisibilityTileWords, push.tiles.x).values[(push.visibility.z - 1u) * push.tiles.y + uint(gl_InstanceIndex)];
    uvec2 cell   = uvec2(tile % push.tiles.z, tile / push.tiles.z);
    uint  vertex = uint(gl_VertexIndex);
    uvec2 corner = uvec2(vertex == 1u || vertex == 4u || vertex == 5u ? 1u : 0u, vertex == 2u || vertex == 3u || vertex == 5u ? 1u : 0u);
    vec2  size   = vec2(push.size.xy);
    vec2  pixel  = min(vec2((cell + corner) * 8u), size);
    gl_Position  = vec4(pixel / size * 2.0 - 1.0, 0.0, 1.0);
}
