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
#define PRISM_STORAGE_TEXTURES 1
#define PRISM_IMAGE(format, type, name) layout(set = 0, binding = 3, format) uniform type name[]
#define prismImage(name, index) name[nonuniformEXT(index)]


// Completes the joint poses of the frame's deformation array: each pose, the transform of a joint
// to the space of its instance, becomes the joint matrix by taking the inverse bind matrix of the
// joint before it, in place. A workgroup completes the joints of one instance. Mirrors
// `jointMatrixColumns` of the renderer, which tests it.
layout(local_size_x = 64) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;     // Buffer table entries of the frame array, the inverse bind matrices and the records, then the record count.
};

PRISM_BUFFER(PaletteElements) { vec4 elements[]; } PRISM_BUFFER_INSTANCE(paletteElements);
PRISM_BUFFER(PaletteRecords) { uvec4 records[]; } PRISM_BUFFER_INSTANCE(paletteRecords);    // First joint element, joint count, first inverse bind element.

void main()
{
    uint index = gl_WorkGroupID.y * 65535u + gl_WorkGroupID.x;
    if (index >= tables.w)
        return;

    uvec4 record = prismBuffer(paletteRecords, tables.z).records[index];
    for (uint joint = gl_LocalInvocationIndex; joint < record.y; joint += 64u)
    {
        // Elements hold the first three columns of row-vector matrices; the last is (0, 0, 0, 1).
        uint bind  = record.z + joint * 3u;
        vec4 bind0 = prismBuffer(paletteElements, tables.y).elements[bind];
        vec4 bind1 = prismBuffer(paletteElements, tables.y).elements[bind + 1u];
        vec4 bind2 = prismBuffer(paletteElements, tables.y).elements[bind + 2u];
        uint first = record.x + joint * 3u;
        for (uint column = 0u; column < 3u; column++)
        {
            vec4 pose = prismBuffer(paletteElements, tables.x).elements[first + column];
            prismBuffer(paletteElements, tables.x).elements[first + column] = bind0 * pose.x + bind1 * pose.y + bind2 * pose.z + vec4(0.0, 0.0, 0.0, pose.w);
        }
    }
}
