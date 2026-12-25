// Skinning and morphing of the forward vertex shader, inserted before forward.vert when the
// pipeline key has the deformed bit, so that every pass that draws a deformed instance moves its
// vertices with the same code. `deformVertex` moves a vertex first by its morph targets, then
// blends it by its joints.
//
// Deformation data lives in arrays of four-float elements, read by element index: the frame's
// deformation (every instance's joint matrices, three elements each, then its morph weights, four
// per element), the primitive's morph offsets, and the primitive's joint influences past the first
// four. All are storage buffers of the bindless buffer table, named by the entries in
// `deformBuffers`. The draw pushes them after its forward constants: the prelude declares them
// when the stage defines PRISM_DEFORMED_PUSH.
//
// - `deformRange`: a single instance's first joint element, joint count, first weight element and
//   morph target count, or the primitive's skin flag and morph count for an instanced draw.
// - `morphLayout`: vertex count, elements per vertex and target, then the element of the normal
//   and of the tangent offsets, -1 when absent; position offsets come first when present.
// - `deformBuffers`: buffer table entries of the frame's joint matrices and morph weights, then
//   of the position, normal and tangent offsets, per target, then vertex, then of the previous
//   frame's joint matrices and morph weights, then of the further influences.
// - `skinLayout`: influence sets past the first: four joints, then their four weights, set by
//   set for each vertex.
#define deformRange prismPush.deformRange
#define morphLayout prismPush.morphLayout
#define deformBuffers prismPush.deformBuffers
#define skinLayout prismPush.skinLayout

PRISM_BUFFER(DeformationElements) { vec4 elements[]; } PRISM_BUFFER_INSTANCE(prismDeformationBuffers);

layout(location = 8) in vec4 inJoints;
layout(location = 9) in vec4 inWeights;

// Beside stages in Swag, each step that places a vertex rounds once in their order (deformedvertex.swg), so that a pass in one language
// finds the depth of a pass in the other one.
#ifdef PRISM_BESIDE_SWAG
#define DEFORM_ADD(sum, weight, value) fma(value, weight, sum)
float deformDot(vec4 row, vec3 v)
{
    precise float last   = fma(row.z, v.z, row.w);
    precise float middle = fma(row.y, v.y, last);
    precise float result = fma(row.x, v.x, middle);
    return result;
}
#else
#define DEFORM_ADD(sum, weight, value) ((sum) + (weight) * (value))
float deformDot(vec4 row, vec3 v) { return dot(row, vec4(v, 1.0)); }
#endif

vec4 deformationElement(uint source, int index)
{
    return prismBuffer(prismDeformationBuffers, source).elements[index];
}

ivec4 deformationRange(DrawRecord draw)
{
    if (prismPush.drawSlots == 0u)
        return deformRange;

    ivec4 range = ivec4(draw.deformation);
    range.y *= deformRange.y;
    range.w = min(range.w, deformRange.w);
    return range;
}

float morphWeight(uint frameBuffer, int first, int target)
{
    vec4 weights = deformationElement(frameBuffer, first + target / 4);
    int lane     = target % 4;
    return lane == 0 ? weights.x : lane == 1 ? weights.y : lane == 2 ? weights.z : weights.w;
}

// Adds to the three columns the joint matrices of `joints`, counted from the element
// `firstJoint`, weighted by `weights`.
void addInfluences(uint frameBuffer, int firstJoint, vec4 joints, vec4 weights, inout vec4 column0, inout vec4 column1, inout vec4 column2)
{
    for (int influence = 0; influence < 4; ++influence)
    {
        float weight = weights[influence];
        if (weight == 0.0)
        {
            continue;
        }

        int joint = firstJoint + int(joints[influence]) * 3;
        column0 = DEFORM_ADD(column0, vec4(weight), deformationElement(frameBuffer, joint));
        column1 = DEFORM_ADD(column1, vec4(weight), deformationElement(frameBuffer, joint + 1));
        column2 = DEFORM_ADD(column2, vec4(weight), deformationElement(frameBuffer, joint + 2));
    }
}

// Moves a vertex by the joint matrices and morph weights of the frame array `frameBuffer`.
float deformVertexWith(uint frameBuffer, ivec4 range, inout vec3 position, inout vec3 normal, inout vec3 tangent)
{
    // Morph targets: the offsets of each target, scaled by its weight.
    int  stride      = morphLayout.y;
    bool hasPosition = stride > int(morphLayout.z >= 0) + int(morphLayout.w >= 0);
    for (int target = 0; target < range.w; ++target)
    {
        float weight = morphWeight(frameBuffer, range.z, target);
        if (weight == 0.0)
        {
            continue;
        }

        int first = (target * morphLayout.x + gl_VertexIndex) * stride;
        if (hasPosition)
        {
            position = DEFORM_ADD(position, vec3(weight), deformationElement(deformBuffers.y, first).xyz);
        }

        if (morphLayout.z >= 0)
        {
            normal += weight * deformationElement(deformBuffers.y, first + morphLayout.z).xyz;
        }

        if (morphLayout.w >= 0)
        {
            tangent += weight * deformationElement(deformBuffers.y, first + morphLayout.w).xyz;
        }
    }

    // Skinning: the weighted sum of the joint matrices, stored as the columns of row-vector
    // matrices, so each element dots with the position to give one coordinate.
    if (range.y > 0)
    {
        vec4 column0 = vec4(0.0);
        vec4 column1 = vec4(0.0);
        vec4 column2 = vec4(0.0);
        addInfluences(frameBuffer, range.x, inJoints, inWeights, column0, column1, column2);
        for (int set = 0; set < skinLayout.x; ++set)
        {
            int element = (gl_VertexIndex * skinLayout.x + set) * 2;
            addInfluences(frameBuffer, range.x, deformationElement(deformBuffers.w, element), deformationElement(deformBuffers.w, element + 1), column0, column1, column2);
        }

        mat3 linear = mat3(column0.x, column1.x, column2.x,
                           column0.y, column1.y, column2.y,
                           column0.z, column1.z, column2.z);
        position = vec3(deformDot(column0, position), deformDot(column1, position), deformDot(column2, position));
        // The cofactor matrix transforms oriented areas even when one axis collapses.
        mat3 cofactor = mat3(cross(linear[1], linear[2]), cross(linear[2], linear[0]), cross(linear[0], linear[1]));
        float orientation = dot(linear[0], cofactor[0]) < 0.0 ? -1.0 : 1.0;
        vec3 area = (cofactor * normal) * orientation;
        float squared = dot(area, area);
        if (squared > 1e-30)
            normal = area * inversesqrt(squared);
        else if (dot(normal, normal) == 0.0)
            normal = vec3(0.0, 0.0, 1.0);
        tangent = linear * tangent;
        return orientation;
    }
    return 1.0;
}

float deformVertex(ivec4 range, inout vec3 position, inout vec3 normal, inout vec3 tangent)
{
    return deformVertexWith(deformBuffers.x, range, position, normal, tangent);
}

void deformPreviousVertex(ivec4 range, inout vec3 position, inout vec3 normal, inout vec3 tangent)
{
    // The previous array ends before the ranges added since: their instances have no older pose.
    uint previousBuffer = range.x < skinLayout.y ? deformBuffers.z : deformBuffers.x;
    deformVertexWith(previousBuffer, range, position, normal, tangent);
}
