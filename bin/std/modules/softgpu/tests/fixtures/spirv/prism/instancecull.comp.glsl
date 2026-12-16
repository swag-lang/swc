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

// Culls the instances of a frame against the view frustum into the instance lists of its buckets
// (Prism.GpuCulling), and, in two phases, against the depth of what the frame drew first.
//
// - INSTANCE_CULL_RESET: one invocation per word copies the indexed indirect arguments of the
//   buckets, with no instance, from the culling input into the culled buffer.
// - INSTANCE_CULL_TEST: one invocation per instance slot of the draw table tests the slot as
//   Prism.RenderWorld.cull does, with the same inputs: an instance whose world box lies past one
//   plane is skipped; one that crosses a plane and places several primitives tests the local box
//   of each, carried by its transform. Each visible primitive with a bucket takes the next entry
//   of the bucket's list and counts one more instance in the bucket's arguments, which the opaque
//   passes draw. Deformed instances are left to the CPU. The arithmetic is `precise`, in the order
//   of the CPU test, so that no multiply fuses with an add.
//
// With occlusion, `phase` splits the test in two (std.prism.012). The first phase keeps only the
// instances the visibility words mark visible in the frame before, which the depth prepass draws.
// The second phase, once the depth pyramid of that prepass is built, tests the box of every
// instance in the frustum against it: an instance whose nearest depth lies behind the farthest
// depth the pyramid holds over its rectangle is hidden, every other one is visible. It writes the
// visibility word of each slot, and appends each visible instance the first phase did not draw to
// its bucket's list, after the first phase's entries, and to the bucket's second list, which a
// second prepass draws. The test is conservative: a hidden instance lies behind depth already
// drawn, so leaving it out changes no pixel. A visibility word holds the generation bits of the
// slot's flags with the low bit set, so that an instance that reuses a slot starts hidden.
//
// With `phase` 3, the pass culls the casters of several shadow views at once (Prism.ShadowCulling):
// row `y` of the dispatch tests every slot against the planes of view `y`, and appends each kept
// primitive to the view's list of its bucket, which the view's shadow pass draws. The test is
// that of the frustum alone, the one Prism.ShadowMaps.cull applies to the casters.
//
// Words of the culling input: the arguments of each bucket, five words each, then, with
// occlusion, those of its second list, or, for the shadow views, the arguments of each bucket for
// each view in turn; then the word of the culled buffer where each list starts, in the same
// order; then the bucket of each primitive, unmirrored then mirrored, or none; then, from word
// `frustum`, the six inward planes, normal then distance, and the rows of the transform from
// world to clip, or the six planes of each shadow view in turn. The culled buffer holds the
// arguments, then the lists.

layout(local_size_x = 64) in;

PRISM_PUSH_CONSTANTS
{
    uint  drawTable;       // Buffer table entry of the draw records.
    uint  cullTable;       // Of the culling record of each slot: box center and mesh, half extents and flags.
    uint  boxes;           // Of the local box of each primitive: center, then half extents.
    uint  meshes;          // Of the first primitive of each mesh, then the primitive count, as words.
    uint  inputs;          // Of the frame's culling input, as words.
    uint  outputs;         // Of its culled buffer, as words.
    uint  slotCount;       // Slots culled; words copied by the reset.
    uint  bucketCount;
    uint  frustum;         // Word of the input where the planes and the transform start.
    uint  visibility;      // Buffer table entry of the visibility word of each slot.
    uint  phase;           // 0 for the frustum alone, 1 and 2 for the phases of occlusion.
    uint  history;         // Whether the visibility words hold the frame before's; if not, the first phase keeps every instance.
    uint  pyramid;         // Texture table entry of the depth pyramid, read by the second phase.
    uint  samplerIndex;    // Sampler table entry it is read with.
    uint  levels;          // Levels of the pyramid.
    uint  viewCount;       // Shadow views of phase 3, one row of the dispatch each.
    uvec2 viewSize;        // Pixels of the depth the pyramid reduces.
    uvec2 pyramidSize;     // Texels of its first level.
} push;

PRISM_BUFFER(CullElements) { vec4 elements[]; } PRISM_BUFFER_INSTANCE(prismCullElements);
PRISM_BUFFER(CullWords) { uint words[]; } PRISM_BUFFER_INSTANCE(prismCullWords);

#define ELEMENT(table, index) prismBuffer(prismCullElements, table).elements[index]
#define WORD(table, index) prismBuffer(prismCullWords, table).words[index]

#if defined(INSTANCE_CULL_RESET)
void main()
{
    uint word = gl_GlobalInvocationID.x;
    if (word < push.slotCount)
        WORD(push.outputs, word) = WORD(push.inputs, word);
}
#else
const uint NoMesh     = 0xFFFFFFFFu;
const uint NoBucket   = 0xFFFFFFFFu;
const uint Mirrored   = 1u;
const uint Deformed   = 2u;
const uint Generation = 0xFFFFFF00u;

const uint ShadowViews = 3u;

// Word of the frustum where the planes of the invocation's view start, and its first block of
// arguments: those of its shadow view, zero otherwise.
uint planeBase = 0u;
uint blockBase = 0u;

const uint Outside = 0u;
const uint Partial = 1u;
const uint Inside  = 2u;

// Depth an instance must lie behind the pyramid to be hidden, for the rounding of its projection
// against the rasterized depth.
const float DepthMargin = 1e-6;

// Returns the float at word `index` of the frustum in the culling input.
float frustumFloat(uint index)
{
    return uintBitsToFloat(WORD(push.inputs, push.frustum + index));
}

// Returns the four floats from word `index` of the frustum in the culling input.
vec4 frustumVector(uint index)
{
    return vec4(frustumFloat(index), frustumFloat(index + 1u), frustumFloat(index + 2u), frustumFloat(index + 3u));
}

// Returns how the box of `center` and half extents `extent` lies against the planes.
uint classify(vec3 center, vec3 extent)
{
    if (extent.x < 0.0)
        return Outside;

    bool partial = false;
    for (uint i = 0u; i < 6u; ++i)
    {
        vec4 plane = frustumVector(planeBase + i * 4u);
        precise float reach  = abs(plane.x) * extent.x + abs(plane.y) * extent.y + abs(plane.z) * extent.z;
        precise float offset = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w;
        precise float nearest  = offset + reach;
        precise float farthest = offset - reach;
        if (nearest < 0.0)
            return Outside;
        if (farthest < 0.0)
            partial = true;
    }

    return partial ? Partial : Inside;
}

// Reports whether the box of `center` and half extents `extent` lies wholly behind the depth the
// pyramid holds: the nearest depth of its corners is farther than the farthest depth over the
// pixels its projection may cover, widened by one pixel. A box that reaches the near plane or
// behind the eye is never hidden.
bool occluded(vec3 center, vec3 extent)
{
    // The rows of the transform from world to clip, for row vectors.
    vec4  rows[4] = vec4[4](frustumVector(24u), frustumVector(28u), frustumVector(32u), frustumVector(36u));
    vec2  low     = vec2(1.0);
    vec2  high    = vec2(-1.0);
    float nearest = 1.0;
    for (uint corner = 0u; corner < 8u; ++corner)
    {
        vec3 offset = vec3((corner & 1u) != 0u ? extent.x : -extent.x,
                           (corner & 2u) != 0u ? extent.y : -extent.y,
                           (corner & 4u) != 0u ? extent.z : -extent.z);
        vec3 p    = center + offset;
        vec4 clip = p.x * rows[0] + p.y * rows[1] + p.z * rows[2] + rows[3];
        if (clip.w <= 0.0 || clip.z <= -clip.w)
            return false;

        vec3 ndc = clip.xyz / clip.w;
        low     = min(low, ndc.xy);
        high    = max(high, ndc.xy);
        nearest = min(nearest, ndc.z * 0.5 + 0.5);
    }

    // The pixels whose centers the projection may cover, with one pixel more on each side. Row
    // zero is clip y -1.
    vec2  size  = vec2(push.viewSize);
    ivec2 last  = ivec2(push.viewSize) - 1;
    ivec2 first = clamp(ivec2(floor((low * 0.5 + 0.5) * size)) - 1, ivec2(0), last);
    ivec2 end   = clamp(ivec2(floor((high * 0.5 + 0.5) * size)) + 1, ivec2(0), last);

    // The finest level where the pixels span at most two texels along each axis: texel `c` of
    // level `l` covers the pixels `c * 2^(l+1)` to `(c + 1) * 2^(l+1) - 1`. The last level has
    // one texel.
    int level = 0;
    while (level + 1 < int(push.levels) && any(greaterThan((end >> (level + 1)) - (first >> (level + 1)), ivec2(1))))
        ++level;

    ivec2 texels   = max(ivec2(push.pyramidSize) >> level, ivec2(1)) - 1;
    ivec2 from     = min(first >> (level + 1), texels);
    ivec2 to       = min(end >> (level + 1), texels);
    float farthest = 0.0;
    for (int y = from.y; y <= to.y; ++y)
        for (int x = from.x; x <= to.x; ++x)
            farthest = max(farthest, texelFetch(prismTexture2D(none, push.pyramid, push.samplerIndex), ivec2(x, y), level).y);

    return nearest > farthest + DepthMargin;
}

// Appends the primitives of the instance in slot `slot` that `containment` and their own boxes
// keep to the lists of their buckets, and with `late`, to the second list of each bucket too.
void append(uint slot, uint mesh, uint flags, uint containment, bool late)
{
    uint first     = WORD(push.meshes, mesh);
    uint end       = WORD(push.meshes, mesh + 1u);
    bool testParts = containment == Partial && end - first > 1u;
    uint mirrored  = flags & Mirrored;
    uint blocks    = push.phase == 0u ? push.bucketCount : push.phase == ShadowViews ? push.bucketCount * push.viewCount : push.bucketCount * 2u;
    uint lists     = blocks * 5u;
    uint map       = lists + blocks;

    // The model transform of the draw record, its first four elements, for row vectors.
    mat4 model = mat4(1.0);
    if (testParts)
    {
        uint record = slot * 8u;
        model = mat4(ELEMENT(push.drawTable, record), ELEMENT(push.drawTable, record + 1u),
                     ELEMENT(push.drawTable, record + 2u), ELEMENT(push.drawTable, record + 3u));
    }

    for (uint primitive = first; primitive < end; ++primitive)
    {
        uint bucket = WORD(push.inputs, map + primitive * 2u + mirrored);
        if (bucket == NoBucket)
            continue;

        bucket += blockBase;

        if (testParts)
        {
            // The box that contains the local box once the transform maps it, as WorldBox.transformed.
            vec3 center = ELEMENT(push.boxes, primitive * 2u).xyz;
            vec3 size   = ELEMENT(push.boxes, primitive * 2u + 1u).xyz;
            vec3 placed = center;
            vec3 reach  = size;
            if (size.x >= 0.0)
            {
                precise vec3 moved = center.x * model[0].xyz + center.y * model[1].xyz + center.z * model[2].xyz + model[3].xyz;
                precise vec3 grown = abs(model[0].xyz) * size.x + abs(model[1].xyz) * size.y + abs(model[2].xyz) * size.z;
                placed = moved;
                reach  = grown;
            }

            if (classify(placed, reach) == Outside)
                continue;
        }

        uint entry = atomicAdd(WORD(push.outputs, bucket * 5u + 1u), 1u);
        WORD(push.outputs, WORD(push.inputs, lists + bucket) + entry) = slot;
        if (late)
        {
            uint second      = bucket + push.bucketCount;
            uint secondEntry = atomicAdd(WORD(push.outputs, second * 5u + 1u), 1u);
            WORD(push.outputs, WORD(push.inputs, lists + second) + secondEntry) = slot;
        }
    }
}

void main()
{
    uint slot = gl_GlobalInvocationID.x;
    if (slot >= push.slotCount)
        return;

    if (push.phase == ShadowViews)
    {
        planeBase = gl_GlobalInvocationID.y * 24u;
        blockBase = gl_GlobalInvocationID.y * push.bucketCount;
    }

    vec4 box         = ELEMENT(push.cullTable, slot * 2u);
    vec4 extent      = ELEMENT(push.cullTable, slot * 2u + 1u);
    uint mesh        = floatBitsToUint(box.w);
    uint flags       = floatBitsToUint(extent.w);
    bool live        = mesh != NoMesh && (flags & Deformed) == 0u;
    uint containment = live ? classify(box.xyz, extent.xyz) : Outside;

    // The first phase draws what was visible the frame before, every instance without a history.
    uint key        = (flags & Generation) | 1u;
    bool drawnFirst = push.phase == 0u || push.phase == ShadowViews || push.history == 0u || WORD(push.visibility, slot) == key;
    if (push.phase == 2u)
    {
        bool visible = containment != Outside && !occluded(box.xyz, extent.xyz);
        WORD(push.visibility, slot) = visible ? key : 0u;
        if (visible && !drawnFirst)
            append(slot, mesh, flags, containment, true);
    }
    else if (containment != Outside && drawnFirst)
    {
        append(slot, mesh, flags, containment, false);
    }
}
#endif
