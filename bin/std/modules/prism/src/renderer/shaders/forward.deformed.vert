// Skinning and morphing of the forward vertex shader, inserted before forward.vert when the
// pipeline key has the deformed bit, so that every pass that draws a deformed instance moves its
// vertices with the same code. `deformVertex` moves a vertex first by its morph targets, then
// blends it by its joints.
//
// Deformation data lives in two arrays of four-float elements, read by element index: the
// frame's deformation (every instance's joint matrices, three elements each, then its morph
// weights, four per element) and the primitive's morph offsets. Under OpenGL 3.3 both are
// RGBA32F textures of DeformationRow texels per row; a backend with storage buffers binds the
// same layout as buffers.

BLOCK(2, 1) uniform Deform
{
    ivec4 deformRange;     // First joint element, joint count, first weight element, morph target count.
    ivec4 morphLayout;     // Vertex count, elements per vertex and target, then the element of the normal and of the tangent offsets, -1 when absent; position offsets come first when present.
};

SAMPLER(0, 7) uniform sampler2D deformation;      // The frame's joint matrices and morph weights.
SAMPLER(2, 2) uniform sampler2D morphOffsets;     // Position, normal and tangent offsets, per target, then vertex.

layout(location = 8) in vec4 inJoints;
layout(location = 9) in vec4 inWeights;

const int DeformationRow = 1024;

vec4 deformationElement(sampler2D source, int index)
{
    return texelFetch(source, ivec2(index % DeformationRow, index / DeformationRow), 0);
}

float morphWeight(int target)
{
    vec4 weights = deformationElement(deformation, deformRange.z + target / 4);
    int lane     = target % 4;
    return lane == 0 ? weights.x : lane == 1 ? weights.y : lane == 2 ? weights.z : weights.w;
}

void deformVertex(inout vec3 position, inout vec3 normal, inout vec3 tangent)
{
    // Morph targets: the offsets of each target, scaled by its weight.
    int  stride      = morphLayout.y;
    bool hasPosition = stride > int(morphLayout.z >= 0) + int(morphLayout.w >= 0);
    for (int target = 0; target < deformRange.w; ++target)
    {
        float weight = morphWeight(target);
        if (weight == 0.0)
        {
            continue;
        }

        int first = (target * morphLayout.x + gl_VertexID) * stride;
        if (hasPosition)
        {
            position += weight * deformationElement(morphOffsets, first).xyz;
        }

        if (morphLayout.z >= 0)
        {
            normal += weight * deformationElement(morphOffsets, first + morphLayout.z).xyz;
        }

        if (morphLayout.w >= 0)
        {
            tangent += weight * deformationElement(morphOffsets, first + morphLayout.w).xyz;
        }
    }

    // Skinning: the weighted sum of the joint matrices, stored as the columns of row-vector
    // matrices, so each element dots with the position to give one coordinate.
    if (deformRange.y > 0)
    {
        vec4 column0 = vec4(0.0);
        vec4 column1 = vec4(0.0);
        vec4 column2 = vec4(0.0);
        for (int influence = 0; influence < 4; ++influence)
        {
            float weight = inWeights[influence];
            if (weight == 0.0)
            {
                continue;
            }

            int joint = deformRange.x + int(inJoints[influence]) * 3;
            column0 += weight * deformationElement(deformation, joint);
            column1 += weight * deformationElement(deformation, joint + 1);
            column2 += weight * deformationElement(deformation, joint + 2);
        }

        mat3 linear = mat3(column0.x, column1.x, column2.x,
                           column0.y, column1.y, column2.y,
                           column0.z, column1.z, column2.z);
        position = vec3(dot(column0, vec4(position, 1.0)), dot(column1, vec4(position, 1.0)), dot(column2, vec4(position, 1.0)));
        normal   = transpose(inverse(linear)) * normal;
        tangent  = linear * tangent;
    }
}
