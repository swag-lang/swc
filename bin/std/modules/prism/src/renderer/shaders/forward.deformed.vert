#version 330 core

// The forward vertex shader for skinned and morphed primitives. It writes the same outputs as
// forward.vert, from a vertex first moved by its morph targets, then blended by its joints.
//
// Deformation data lives in two arrays of four-float elements, read by element index: the
// frame's deformation (every instance's joint matrices, three elements each, then its morph
// weights, four per element) and the primitive's morph offsets. Under OpenGL 3.3 both are
// RGBA32F textures of DeformationRow texels per row; a backend with storage buffers binds the
// same layout as buffers. The code avoids anything removed from later GLSL versions.

layout(std140) uniform Frame
{
    mat4 viewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;
    vec4 lightColor;
    vec4 skyColor;
    vec4 groundColor;
    vec4 exposure;
};

layout(std140) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};

layout(std140) uniform Deform
{
    ivec4 deformRange;     // First joint element, joint count, first weight element, morph target count.
    ivec4 morphLayout;     // Vertex count, elements per vertex and target, then the element of the normal and of the tangent offsets, -1 when absent; position offsets come first when present.
};

uniform sampler2D deformation;     // The frame's joint matrices and morph weights.
uniform sampler2D morphOffsets;    // Position, normal and tangent offsets, per target, then vertex.

layout(location = 0) in vec3 inPosition;
layout(location = 1) in vec3 inNormal;
layout(location = 2) in vec2 inTexCoord;
layout(location = 3) in vec4 inTangent;
layout(location = 4) in vec4 inJoints;
layout(location = 5) in vec4 inWeights;

out vec3 worldPosition;
out vec3 worldNormal;
out vec4 worldTangent;
out vec2 texCoord;

const int DeformationRow = 1024;

vec4 element(sampler2D source, int index)
{
    return texelFetch(source, ivec2(index % DeformationRow, index / DeformationRow), 0);
}

float morphWeight(int target)
{
    vec4 weights = element(deformation, deformRange.z + target / 4);
    int lane     = target % 4;
    return lane == 0 ? weights.x : lane == 1 ? weights.y : lane == 2 ? weights.z : weights.w;
}

void main()
{
    vec3 position = inPosition;
    vec3 normal   = inNormal;
    vec3 tangent  = inTangent.xyz;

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
            position += weight * element(morphOffsets, first).xyz;
        }

        if (morphLayout.z >= 0)
        {
            normal += weight * element(morphOffsets, first + morphLayout.z).xyz;
        }

        if (morphLayout.w >= 0)
        {
            tangent += weight * element(morphOffsets, first + morphLayout.w).xyz;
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
            column0 += weight * element(deformation, joint);
            column1 += weight * element(deformation, joint + 1);
            column2 += weight * element(deformation, joint + 2);
        }

        mat3 linear = mat3(column0.x, column1.x, column2.x,
                           column0.y, column1.y, column2.y,
                           column0.z, column1.z, column2.z);
        position = vec3(dot(column0, vec4(position, 1.0)), dot(column1, vec4(position, 1.0)), dot(column2, vec4(position, 1.0)));
        normal   = transpose(inverse(linear)) * normal;
        tangent  = linear * tangent;
    }

    vec4 world    = model * vec4(position, 1.0);
    worldPosition = world.xyz;
    worldNormal   = mat3(normalMatrix) * normal;
    worldTangent  = vec4(mat3(model) * tangent, inTangent.w);
    texCoord      = inTexCoord;
    gl_Position   = viewProjection * world;
}
