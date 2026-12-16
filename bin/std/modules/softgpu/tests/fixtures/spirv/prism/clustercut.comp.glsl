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

// Cuts the cluster hierarchies of a frame's instances on the GPU (Prism.GpuClusterCut), with the
// rule of Prism.MeshClusterDag.cut and Prism.MeshClusterDag.drawn.
//
// - CLUSTER_CUT_RESET: one invocation per word zeroes the counters of the output: the length of
//   the drawn list, the wanted indices of each view and the draw count of each bucket.
// - CLUSTER_CUT_TEST: one workgroup per cut view, that is per instance and view. The workgroup
//   measures every group of the instance's hierarchy, raises the groups each refined group's
//   products belong to, level by level, then tests every cluster.
//
// A group asks to be refined when the error of what it produced covers more pixels than the view
// allows at the point of its children nearest to the view; the root always is. What a group asks
// raises every group its products are children of, so the refined groups are closed toward the
// root. The level of a group is one more than the levels of the groups that produced its children,
// so that a group's value is final when its level comes. The values are those of the CPU, the
// largest of the group's own and of the groups below, written as float bits: positive floats order
// as their bits do.
//
// With residency, a group of the wanted cut stays refined while every group its products belong to
// does, and each child of it in view is resident or replaced by its refined producer, as
// Prism.MeshClusterDag.keepResident decides: the residency table holds one bit per cluster
// (Prism.GpuClusterCut). Passes over the groups remove those that fail until one removes none; the
// set they leave, the largest that holds, is the CPU's whatever the order of the removals. Whether
// the resident cut refines each group follows the values of the view.
//
// A cluster is drawn when its parent group is refined, its producing group is not, and its box
// meets the frustum. The workgroup counts the indices of the clusters the wanted cut draws, and
// appends those of the cut it draws, the resident one when the view asks for residency, to the
// drawn list as (view, cluster) pairs, or, for a view that draws, to the indexed indirect draws of
// the bucket of the cluster's chunk of the page pool, with the instance slot of each: the draw of
// entry `e` reads its instance at `e`, its first instance. Lists fill in the order of the GPU's
// atomics. Each bucket also has the arguments of one mesh task draw, which the task stage of the
// forward cluster path reads (Prism.MeshClusterTable): one task workgroup per 32 of its draws.
//
// With occlusion (Prism.RenderSettings.gpuOcclusion), the draws of a view that draws split in two
// phases, as the instances of Prism.GpuCulling do. The cut keeps for the first phase the clusters
// in view that the view's visibility bits mark visible in the frame before, every cluster when
// the bits are not those of the same instance and mesh in the frame before; it lists every cluster
// in view, with whether it drew it, for the second phase, then clears the view's bits.
// CLUSTER_CUT_OCCLUSION, once the depth pyramid of the first phase is built, tests each listed
// cluster's placed box against it as instancecull.comp tests an instance: a cluster whose nearest
// depth lies behind the farthest depth over its rectangle is hidden. It sets the bit of each
// visible cluster, and appends each visible cluster the first phase did not draw to its bucket and
// to the bucket's second list (bucket + `bucketCount`), which a second prepass draws. A draw of
// a second list names as its first instance the place of the same cluster in the first list. A
// hidden cluster lies behind depth already drawn, so leaving it out changes no pixel.
//
// The arithmetic is `precise` and in the order of the CPU code, so that no multiply fuses with an
// add and the cut is the CPU's wherever the device rounds division and square roots correctly.

layout(local_size_x = 64) in;

PRISM_PUSH_CONSTANTS
{
    uint tables;       // Buffer table entry of the hierarchies: meshes, groups, parents, clusters.
    uint residency;    // Of the residency bit of each group.
    uint views;        // Of the frame's cut views.
    uint outputs;      // Of the frame's cut buffer.
    uint viewCount;    // Views, one workgroup each; words the reset zeroes.
    uint listBase;     // Word of the output where the drawn list starts.
    uint listCapacity; // Pairs the drawn list holds.
    uint bucketTable;  // Word of the views where the bucket table starts: count, arguments, slots and capacity of each bucket.
    uint resetWords;   // Words the reset zeroes: the header, the wanted indices, the bucket counts and their mesh task arguments.
    uint meshRecords;  // Word of the output where the mesh task arguments of each bucket start, three words each.
    uint occlusion;    // One when the draws split in two phases.
    uint visibility;   // Buffer table entry of the visibility words of the views.
    uint visibilityTable; // Word of the views where the first visibility word of each view starts, then the rows of the camera's transform to clip.
    uint stamp;        // Of this frame; the bits of the frame before carry `stamp - 1`.
    uint testBase;     // Word of the output where the clusters listed for the second phase start, two words each.
    uint testCapacity; // Clusters that list holds; its length is header word 1.
    uint bucketCount;  // Buckets of the first lists; the second lists follow.
    uint pyramid;      // Texture table entry of the depth pyramid, read by the second phase,
    uint samplerIndex; // and the sampler table entry it is read with.
    uint levels;       // Levels of the pyramid.
    uint viewWidth;    // Pixels of the depth the pyramid reduces.
    uint viewHeight;
    uint pyramidWidth; // Texels of its first level.
    uint pyramidHeight;
} push;

PRISM_BUFFER(ClusterCutWords) { uint words[]; } PRISM_BUFFER_INSTANCE(prismClusterCutWords);

#define WORD(table, index) prismBuffer(prismClusterCutWords, table).words[index]
#define FLOAT(table, index) uintBitsToFloat(WORD(table, index))

// Words of the output before the counts of each view: the length of the drawn list, the length of
// the list the second phase of occlusion tests, then spare.
const uint HeaderWords = 4u;

// Words of the visibility of a view before its bits: instance slot, mesh and stamp.
const uint VisibilityHeader = 3u;

// Appends a draw of `indexCount` indices from index `first` of instance `instance` to bucket
// `bucketIndex`, with its mesh task arguments, and returns its place in the bucket, `NoDraw` when
// the bucket is full. Its first instance is `named`, its place when `named` is `NoDraw`: a draw of
// a second list names the place of the same cluster in the first list, whose slot and identifier
// in the visibility buffer the indexed draws take. After the slots of the bucket, `offset` is the
// distance the draw's caster moves away from the light, which only the shadow views read.
const uint NoDraw = 0xFFFFFFFFu;

uint appendDraw(uint bucketIndex, uint indexCount, uint first, uint instance, uint named, float offset)
{
    uint bucket   = push.bucketTable + bucketIndex * 4u;
    uint capacity = WORD(push.views, bucket + 3u);
    uint draw     = atomicAdd(WORD(push.outputs, WORD(push.views, bucket)), 1u);
    if (draw >= capacity)
        return NoDraw;

    uint arguments = WORD(push.views, bucket + 1u) + draw * 5u;
    WORD(push.outputs, arguments)      = indexCount;
    WORD(push.outputs, arguments + 1u) = 1u;
    WORD(push.outputs, arguments + 2u) = first;
    WORD(push.outputs, arguments + 3u) = 0u;
    WORD(push.outputs, arguments + 4u) = named == NoDraw ? draw : named;
    WORD(push.outputs, WORD(push.views, bucket + 2u) + draw) = instance;
    WORD(push.outputs, WORD(push.views, bucket + 2u) + capacity + draw) = floatBitsToUint(offset);

    // The first draw of each run of 32 adds a task workgroup.
    if (draw % 32u == 0u)
    {
        uint record = push.meshRecords + bucketIndex * 3u;
        atomicMax(WORD(push.outputs, record), draw / 32u + 1u);
        WORD(push.outputs, record + 1u) = 1u;
        WORD(push.outputs, record + 2u) = 1u;
    }

    return draw;
}

#if defined(CLUSTER_CUT_RESET)
void main()
{
    uint word = gl_GlobalInvocationID.x;
    if (word < push.resetWords)
        WORD(push.outputs, word) = 0u;
}
#elif defined(CLUSTER_CUT_OCCLUSION)
const uint MeshWords    = 8u;
const uint ClusterWords = 12u;
const uint ViewWords    = 56u;
const uint NoChunk      = 0xFFFFFFFFu;
const uint EarlyBit     = 0x80000000u;

// Depth a cluster must lie behind the pyramid to be hidden, for the rounding of its projection
// against the rasterized depth, as instancecull.comp.
const float DepthMargin = 1e-6;

// Reports whether the box of `low` and `high`, placed by the rows `model` and projected by the
// camera's transform, lies wholly behind the depth the pyramid holds, as instancecull.comp
// decides for an instance. A box that reaches the near plane or behind the eye is never hidden.
bool occluded(vec3 low, vec3 high, vec4 model[4])
{
    uint  base     = push.visibilityTable + push.viewCount;
    vec4  rows[4];
    for (uint i = 0u; i < 4u; ++i)
        rows[i] = vec4(FLOAT(push.views, base + i * 4u), FLOAT(push.views, base + i * 4u + 1u),
                       FLOAT(push.views, base + i * 4u + 2u), FLOAT(push.views, base + i * 4u + 3u));

    vec2  first2  = vec2(1.0);
    vec2  last2   = vec2(-1.0);
    float nearest = 1.0;
    for (uint corner = 0u; corner < 8u; ++corner)
    {
        vec3 p     = vec3((corner & 1u) != 0u ? high.x : low.x, (corner & 2u) != 0u ? high.y : low.y, (corner & 4u) != 0u ? high.z : low.z);
        vec4 world = vec4((p.x * model[0] + p.y * model[1] + p.z * model[2] + model[3]).xyz, 1.0);
        vec4 clip  = world.x * rows[0] + world.y * rows[1] + world.z * rows[2] + world.w * rows[3];
        if (clip.w <= 0.0 || clip.z <= -clip.w)
            return false;

        vec3 ndc = clip.xyz / clip.w;
        first2  = min(first2, ndc.xy);
        last2   = max(last2, ndc.xy);
        nearest = min(nearest, ndc.z * 0.5 + 0.5);
    }

    // The pixels whose centers the projection may cover, with one pixel more on each side. Row
    // zero is clip y -1.
    vec2  size  = vec2(push.viewWidth, push.viewHeight);
    ivec2 last  = ivec2(push.viewWidth, push.viewHeight) - 1;
    ivec2 first = clamp(ivec2(floor((first2 * 0.5 + 0.5) * size)) - 1, ivec2(0), last);
    ivec2 end   = clamp(ivec2(floor((last2 * 0.5 + 0.5) * size)) + 1, ivec2(0), last);

    // The finest level where the pixels span at most two texels along each axis.
    int level = 0;
    while (level + 1 < int(push.levels) && any(greaterThan((end >> (level + 1)) - (first >> (level + 1)), ivec2(1))))
        ++level;

    ivec2 texels   = max(ivec2(push.pyramidWidth, push.pyramidHeight) >> level, ivec2(1)) - 1;
    ivec2 from     = min(first >> (level + 1), texels);
    ivec2 to       = min(end >> (level + 1), texels);
    float farthest = 0.0;
    for (int y = from.y; y <= to.y; ++y)
        for (int x = from.x; x <= to.x; ++x)
            farthest = max(farthest, texelFetch(prismTexture2D(none, push.pyramid, push.samplerIndex), ivec2(x, y), level).y);

    return nearest > farthest + DepthMargin;
}

void main()
{
    uint entry = gl_GlobalInvocationID.x;
    if (entry >= min(WORD(push.outputs, 1u), push.testCapacity))
        return;

    uint packed  = WORD(push.outputs, push.testBase + entry * 2u);
    uint cluster = WORD(push.outputs, push.testBase + entry * 2u + 1u);
    uint view    = packed & ~EarlyBit;
    bool early   = (packed & EarlyBit) != 0u;
    uint record  = view * ViewWords;
    vec4 model[4];
    for (uint i = 0u; i < 4u; ++i)
        model[i] = vec4(FLOAT(push.views, record + 24u + i * 4u), FLOAT(push.views, record + 25u + i * 4u),
                        FLOAT(push.views, record + 26u + i * 4u), FLOAT(push.views, record + 27u + i * 4u));

    uint mesh       = WORD(push.views, record + 50u) * MeshWords;
    uint clusters   = WORD(push.tables, mesh + 3u);
    uint placements = WORD(push.tables, mesh + 7u);
    uint clusterRecord = clusters + cluster * ClusterWords;
    vec3 low  = vec3(FLOAT(push.tables, clusterRecord), FLOAT(push.tables, clusterRecord + 1u), FLOAT(push.tables, clusterRecord + 2u));
    vec3 high = vec3(FLOAT(push.tables, clusterRecord + 3u), FLOAT(push.tables, clusterRecord + 4u), FLOAT(push.tables, clusterRecord + 5u));
    if (occluded(low, high, model))
        return;

    uint bits = WORD(push.views, push.visibilityTable + view) + VisibilityHeader;
    atomicOr(WORD(push.visibility, bits + cluster / 32u), 1u << (cluster % 32u));
    if (early)
        return;

    uint first  = WORD(push.residency, placements + cluster * 2u);
    uint chunk  = WORD(push.residency, placements + cluster * 2u + 1u);
    uint bucket = WORD(push.views, record + 53u) + chunk;
    uint slot   = WORD(push.views, record + 54u);
    uint count  = WORD(push.tables, clusterRecord + 8u);
    uint draw = appendDraw(bucket, count, first, slot, NoDraw, 0.0);
    if (draw != NoDraw)
        appendDraw(bucket + push.bucketCount, count, first, slot, draw, 0.0);
}
#else
const uint NoGroup = 0xFFFFFFFFu;

// Words of a mesh header, a group record, a cluster record and a cut view (Prism.ClusterCutView).
const uint MeshWords    = 8u;
const uint GroupWords   = 12u;
const uint ClusterWords = 12u;
const uint ViewWords    = 56u;

const uint ShadowFlag   = 1u;
const uint ResidentFlag = 2u;
const uint DrawFlag     = 4u;
const uint MeasureFlag  = 8u;
const uint NoChunk      = 0xFFFFFFFFu;
const uint NoDemand     = 0xFFFFFFFFu;

const float RootPriority = 1e30;

shared vec4  viewPlanes[6];
shared vec4  viewRows[4];
shared vec4  viewDepth;
shared vec3  viewEye;
shared float viewPixels;
shared float viewScale;
shared float viewError;
shared uint  viewFlags;
shared uint  viewRefine;
shared uint  viewBucket;
shared uint  viewSlot;
shared uint  viewDemand;
shared uint  removedGroups;

// The fields of a mesh header.
uint meshGroups;
uint meshGroupCount;
uint meshParents;
uint meshClusters;
uint meshClusterCount;
uint meshLevels;
uint meshResidency;
uint meshPlacements;
uint meshClusterBits;

// Whether the box of `low` and `high` meets every plane of the view, as Frustum3.intersects.
bool meetsFrustum(vec3 low, vec3 high)
{
    if (!(low.x <= high.x && low.y <= high.y && low.z <= high.z))
        return false;

    precise vec3 center  = low * 0.5 + high * 0.5;
    precise vec3 extents = high * 0.5 - low * 0.5;
    for (uint i = 0u; i < 6u; ++i)
    {
        vec4 plane = viewPlanes[i];
        precise float radius = abs(plane.x) * extents.x + abs(plane.y) * extents.y + abs(plane.z) * extents.z;
        precise float signed = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w;
        precise float reach  = signed + radius;
        if (!(reach >= 0.0))
            return false;
    }

    return true;
}

// The point `p` placed by the view's transform, as Matrix4x4.transformPoint does for row vectors.
vec3 placed(vec3 p)
{
    precise float x = viewRows[0].x * p.x + viewRows[1].x * p.y + viewRows[2].x * p.z + viewRows[3].x;
    precise float y = viewRows[0].y * p.x + viewRows[1].y * p.y + viewRows[2].y * p.z + viewRows[3].y;
    precise float z = viewRows[0].z * p.x + viewRows[1].z * p.y + viewRows[2].z * p.z + viewRows[3].z;
    precise float w = viewRows[0].w * p.x + viewRows[1].w * p.y + viewRows[2].w * p.z + viewRows[3].w;
    precise vec3 result = vec3(x / w, y / w, z / w);
    return result;
}

// The length of `v`, scaled as Vector3.length is.
float scaledLength(vec3 v)
{
    if (isnan(v.x) || isnan(v.y) || isnan(v.z))
        return uintBitsToFloat(0x7FC00000u);
    if (isinf(v.x) || isinf(v.y) || isinf(v.z))
        return uintBitsToFloat(0x7F800000u);

    float scale = max(max(abs(v.x), abs(v.y)), abs(v.z));
    if (scale == 0.0)
        return 0.0;

    precise float x   = v.x / scale;
    precise float y   = v.y / scale;
    precise float z   = v.z / scale;
    precise float sum = x * x + y * y + z * z;
    precise float result = scale * sqrt(sum);
    return result;
}

// The distance from the view of the nearest point of the box of `low` and `high` once placed, as
// MeshClusterView.nearest.
float nearestDistance(vec3 low, vec3 high)
{
    vec3 first = placed(low);
    vec3 boxLow  = first;
    vec3 boxHigh = first;
    for (uint corner = 1u; corner < 8u; ++corner)
    {
        vec3 point = placed(vec3((corner & 1u) != 0u ? high.x : low.x,
                                 (corner & 2u) != 0u ? high.y : low.y,
                                 (corner & 4u) != 0u ? high.z : low.z));
        boxLow  = min(boxLow, point);
        boxHigh = max(boxHigh, point);
    }

    if ((viewFlags & ShadowFlag) != 0u)
    {
        precise vec3 a = viewDepth.xyz * boxLow;
        precise vec3 b = viewDepth.xyz * boxHigh;
        precise float result = min(a.x, b.x) + min(a.y, b.y) + min(a.z, b.z) + viewDepth.w;
        return result;
    }

    vec3 point = max(min(viewEye, boxHigh), boxLow);
    precise vec3 offset = point - viewEye;
    return scaledLength(offset);
}

// The pixels the error of what group `group` produced covers, or zero out of view, as
// MeshClusterDag.projectedError.
float projectedError(uint group)
{
    uint record = meshGroups + group * GroupWords;
    vec3 low  = vec3(FLOAT(push.tables, record), FLOAT(push.tables, record + 1u), FLOAT(push.tables, record + 2u));
    vec3 high = vec3(FLOAT(push.tables, record + 3u), FLOAT(push.tables, record + 4u), FLOAT(push.tables, record + 5u));
    if (!meetsFrustum(low, high))
        return 0.0;

    float nearest = nearestDistance(low, high);
    precise float result = FLOAT(push.tables, record + 6u) * viewPixels * viewScale / max(nearest, 0.0001);
    return result;
}

float refineOf(uint group)
{
    return uintBitsToFloat(WORD(push.outputs, viewRefine + group));
}

// Whether the resident cut refines `group`.
bool residentRefines(uint group)
{
    return WORD(push.outputs, viewRefine + meshGroupCount + group) != 0u;
}

// Whether the cut refines `group`, the resident one when the view asks for it.
bool refined(uint group, bool resident)
{
    return resident ? residentRefines(group) : refineOf(group) > 0.0;
}

// Whether the refined group `group` stays refined in the resident cut: whether the groups its
// products belong to do, and each child of it in view is resident or replaced by its producer.
bool keepsRefined(uint group)
{
    uint entry = meshGroups + group * GroupWords;
    uint first = WORD(push.tables, entry + 7u);
    uint count = WORD(push.tables, entry + 8u);
    for (uint parent = first; parent < first + count; ++parent)
    {
        if (!residentRefines(WORD(push.tables, meshParents + parent)))
            return false;
    }

    uint firstChild = WORD(push.tables, entry + 10u);
    uint childCount = WORD(push.tables, entry + 11u);
    for (uint cluster = firstChild; cluster < firstChild + childCount; ++cluster)
    {
        if (WORD(push.residency, meshClusterBits + cluster) != 0u)
            continue;

        uint record = meshClusters + cluster * ClusterWords;
        uint source = WORD(push.tables, record + 6u);
        if (source != NoGroup && residentRefines(source))
            continue;

        vec3 low  = vec3(FLOAT(push.tables, record), FLOAT(push.tables, record + 1u), FLOAT(push.tables, record + 2u));
        vec3 high = vec3(FLOAT(push.tables, record + 3u), FLOAT(push.tables, record + 4u), FLOAT(push.tables, record + 5u));
        if (meetsFrustum(low, high))
            return false;
    }

    return true;
}

void main()
{
    uint view   = gl_WorkGroupID.x;
    uint thread = gl_LocalInvocationID.x;
    uint record = view * ViewWords;
    if (thread == 0u)
    {
        for (uint i = 0u; i < 6u; ++i)
            viewPlanes[i] = vec4(FLOAT(push.views, record + i * 4u), FLOAT(push.views, record + i * 4u + 1u),
                                 FLOAT(push.views, record + i * 4u + 2u), FLOAT(push.views, record + i * 4u + 3u));
        for (uint i = 0u; i < 4u; ++i)
            viewRows[i] = vec4(FLOAT(push.views, record + 24u + i * 4u), FLOAT(push.views, record + 25u + i * 4u),
                               FLOAT(push.views, record + 26u + i * 4u), FLOAT(push.views, record + 27u + i * 4u));
        viewDepth  = vec4(FLOAT(push.views, record + 40u), FLOAT(push.views, record + 41u),
                          FLOAT(push.views, record + 42u), FLOAT(push.views, record + 43u));
        viewEye    = vec3(FLOAT(push.views, record + 44u), FLOAT(push.views, record + 45u), FLOAT(push.views, record + 46u));
        viewPixels = FLOAT(push.views, record + 47u);
        viewScale  = FLOAT(push.views, record + 48u);
        viewError  = FLOAT(push.views, record + 49u);
        viewFlags  = WORD(push.views, record + 51u);
        viewRefine = WORD(push.views, record + 52u);
        viewBucket = WORD(push.views, record + 53u);
        viewSlot   = WORD(push.views, record + 54u);
        viewDemand = WORD(push.views, record + 55u);
    }

    barrier();

    uint mesh = WORD(push.views, record + 50u) * MeshWords;
    meshGroups       = WORD(push.tables, mesh);
    meshGroupCount   = WORD(push.tables, mesh + 1u);
    meshParents      = WORD(push.tables, mesh + 2u);
    meshClusters     = WORD(push.tables, mesh + 3u);
    meshClusterCount = WORD(push.tables, mesh + 4u);
    meshLevels       = WORD(push.tables, mesh + 5u);
    meshResidency    = WORD(push.tables, mesh + 6u);
    meshPlacements   = WORD(push.tables, mesh + 7u);
    meshClusterBits  = meshPlacements + meshClusterCount * 2u;
    uint root = meshGroupCount - 1u;

    // The visibility bits of the view hold the frame before's when their header names the same
    // instance and mesh, stamped by the frame before.
    bool viewHistory = false;
    uint viewBits    = 0u;
    bool viewOccludes = push.occlusion != 0u && (viewFlags & DrawFlag) != 0u && (viewFlags & ShadowFlag) == 0u;
    if (viewOccludes)
    {
        uint visibility = WORD(push.views, push.visibilityTable + view);
        viewBits    = visibility + VisibilityHeader;
        viewHistory = WORD(push.visibility, visibility) == viewSlot &&
                      WORD(push.visibility, visibility + 1u) == WORD(push.views, record + 50u) &&
                      WORD(push.visibility, visibility + 2u) + 1u == push.stamp;
    }

    // What each group asks for itself.
    for (uint group = thread; group < meshGroupCount; group += 64u)
    {
        float value = 0.0;
        if (group != root)
        {
            float projected = projectedError(group);
            if (projected > viewError)
                value = projected;
        }

        WORD(push.outputs, viewRefine + group) = floatBitsToUint(value);
    }

    memoryBarrierBuffer();
    barrier();

    // What a group asks raises the groups its products belong to, finest levels first.
    for (uint level = 0u; level < meshLevels; ++level)
    {
        for (uint group = thread; group < meshGroupCount; group += 64u)
        {
            uint entry = meshGroups + group * GroupWords;
            uint value = WORD(push.outputs, viewRefine + group);
            if (WORD(push.tables, entry + 9u) != level || value == 0u)
                continue;

            uint first = WORD(push.tables, entry + 7u);
            uint count = WORD(push.tables, entry + 8u);
            for (uint parent = first; parent < first + count; ++parent)
                atomicMax(WORD(push.outputs, viewRefine + WORD(push.tables, meshParents + parent)), value);
        }

        memoryBarrierBuffer();
        barrier();
    }

    if (thread == 0u)
        WORD(push.outputs, viewRefine + root) = floatBitsToUint(RootPriority);

    memoryBarrierBuffer();
    barrier();

    // The resident cut: the wanted one, less the groups that fail, until a pass removes none.
    bool resident = (viewFlags & ResidentFlag) != 0u;
    if (resident)
    {
        for (uint group = thread; group < meshGroupCount; group += 64u)
            WORD(push.outputs, viewRefine + meshGroupCount + group) = refineOf(group) > 0.0 ? 1u : 0u;

        memoryBarrierBuffer();
        barrier();
        for (;;)
        {
            if (thread == 0u)
                removedGroups = 0u;

            barrier();
            for (uint group = thread; group < meshGroupCount; group += 64u)
            {
                if (residentRefines(group) && !keepsRefined(group))
                {
                    WORD(push.outputs, viewRefine + meshGroupCount + group) = 0u;
                    atomicOr(removedGroups, 1u);
                }
            }

            memoryBarrierBuffer();
            memoryBarrierShared();
            barrier();
            bool done = removedGroups == 0u;
            barrier();
            if (done)
                break;
        }
    }

    // The clusters the view needs, as MeshClusterDag.demand lists them, each raised to the value of
    // its group: every child of the root, those the wanted cut draws, those the resident cut draws,
    // and every child of each group the wanted cut refines and the resident one does not yet, in
    // view or not.
    if (resident && viewDemand != NoDemand)
    {
        for (uint cluster = thread; cluster < meshClusterCount; cluster += 64u)
        {
            uint entry  = meshClusters + cluster * ClusterWords;
            uint source = WORD(push.tables, entry + 6u);
            uint group  = WORD(push.tables, entry + 7u);
            float value = refineOf(group);
            if (value == 0.0)
                continue;

            bool needed = group == root;
            if (!needed)
            {
                bool next = !residentRefines(group);
                bool drawsWanted   = source == NoGroup || refineOf(source) == 0.0;
                bool drawsResident = residentRefines(group) && (source == NoGroup || !residentRefines(source));
                needed = next || drawsWanted || drawsResident;
            }

            if (needed)
                atomicMax(WORD(push.outputs, viewDemand + cluster), floatBitsToUint(min(value, RootPriority)));
        }
    }

    // The clusters each cut draws.
    uint wanted   = 0u;
    for (uint cluster = thread; cluster < meshClusterCount; cluster += 64u)
    {
        uint entry  = meshClusters + cluster * ClusterWords;
        uint source = WORD(push.tables, entry + 6u);
        uint group  = WORD(push.tables, entry + 7u);
        bool wantedDraw = refined(group, false) && (source == NoGroup || !refined(source, false));
        bool drawn      = resident ? refined(group, true) && (source == NoGroup || !refined(source, true)) : wantedDraw;
        if (!wantedDraw && !drawn)
            continue;

        vec3 low  = vec3(FLOAT(push.tables, entry), FLOAT(push.tables, entry + 1u), FLOAT(push.tables, entry + 2u));
        vec3 high = vec3(FLOAT(push.tables, entry + 3u), FLOAT(push.tables, entry + 4u), FLOAT(push.tables, entry + 5u));
        if (!meetsFrustum(low, high))
            continue;

        if (wantedDraw)
            wanted += WORD(push.tables, entry + 8u);
        if (drawn && (viewFlags & DrawFlag) != 0u)
        {
            uint first = WORD(push.residency, meshPlacements + cluster * 2u);
            uint chunk = WORD(push.residency, meshPlacements + cluster * 2u + 1u);
            if (chunk == NoChunk)
                continue;

            // With occlusion, the first phase draws what was visible the frame before, and the
            // second tests every cluster in view.
            bool early = true;
            if (viewOccludes)
            {
                early = !viewHistory || (WORD(push.visibility, viewBits + cluster / 32u) & (1u << (cluster % 32u))) != 0u;
                uint test = atomicAdd(WORD(push.outputs, 1u), 1u);
                if (test < push.testCapacity)
                {
                    WORD(push.outputs, push.testBase + test * 2u)      = view | (early ? 0x80000000u : 0u);
                    WORD(push.outputs, push.testBase + test * 2u + 1u) = cluster;
                }
            }

            // A caster moves away from the light by the error of the group that produced its
            // cluster, in world units, as Prism.Renderer.addShadowDraws moves it.
            precise float offset = 0.0;
            if ((viewFlags & ShadowFlag) != 0u && source != NoGroup)
                offset = FLOAT(push.tables, meshGroups + source * GroupWords + 6u) * viewScale;
            if (early)
                appendDraw(viewBucket + chunk, WORD(push.tables, entry + 8u), first, viewSlot, NoDraw, offset);
        }
        else if (drawn && (viewFlags & MeasureFlag) == 0u)
        {
            uint slot = atomicAdd(WORD(push.outputs, 0u), 1u);
            if (slot < push.listCapacity)
            {
                WORD(push.outputs, push.listBase + slot * 2u)      = view;
                WORD(push.outputs, push.listBase + slot * 2u + 1u) = cluster;
            }
        }
    }

    if (wanted != 0u)
        atomicAdd(WORD(push.outputs, HeaderWords + view), wanted);

    // The bits the first phase read give way to those the second phase sets, under the header of
    // this frame.
    if (viewOccludes)
    {
        memoryBarrierBuffer();
        barrier();
        uint visibility = WORD(push.views, push.visibilityTable + view);
        for (uint word = thread; word < (meshClusterCount + 31u) / 32u; word += 64u)
            WORD(push.visibility, viewBits + word) = 0u;
        if (thread == 0u)
        {
            WORD(push.visibility, visibility)      = viewSlot;
            WORD(push.visibility, visibility + 1u) = WORD(push.views, record + 50u);
            WORD(push.visibility, visibility + 2u) = push.stamp;
        }
    }
}
#endif
