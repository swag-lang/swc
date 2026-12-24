#version 450
#extension GL_EXT_nonuniform_qualifier : require

// Declarations shared by the debug draw shaders, which are written for Vulkan.
//
// The shaders pull their records from storage buffers of the bindless buffer table, at set 0 and
// binding 2, and text samples the font atlas from the texture and sampler tables, at bindings 0
// and 1; the push constants name the entries.
layout(push_constant) uniform DebugPush
{
    mat4 viewProjection;
    vec4 eye;          // Camera position in XYZ, view depth where segments are clipped in W.
    vec4 viewport;     // Width and height in pixels, alpha scale, inverse exposure.
    uvec4 buffers;     // Descriptors of the records in X, the block styles in Y, the shape edges in Z, the shape faces in W.
    uvec4 font;        // Descriptors of the glyph table in X, the atlas in Y, its sampler in Z; in W, the block style entry where the transform of a batch starts, or zero.
} pc;

layout(set = 0, binding = 0) uniform texture2D debugTextures[];
layout(set = 0, binding = 1) uniform sampler debugSamplers[];

layout(std430, set = 0, binding = 2) readonly buffer DebugTable
{
    uvec4 data[];
} debugTable[];

#define RECORD(i) debugTable[pc.buffers.x].data[i]
#define BLOCK_STYLE(i) debugTable[pc.buffers.y].data[i]
#define SHAPE_EDGE(i) debugTable[pc.buffers.z].data[i]
#define SHAPE_VERTEX(i) debugTable[pc.buffers.w].data[i]
#define GLYPH(i) debugTable[pc.font.x].data[i]
#define FONT_ATLAS sampler2D(debugTextures[pc.font.y], debugSamplers[pc.font.z])

// Em of the font atlas in texels, and the reach of its distance fields on each side of an outline.
const float AtlasEm     = 32.0;
const float AtlasSpread = 4.0;

// Clip-space Y grows toward the top of the view, as the projections of Prism make it; pixel
// offsets grow toward the bottom.
const float ClipYUp = 1.0;

// Reports whether the records of a block are placed in pixels on the view.
bool isScreen(uvec4 style)
{
    return ((style.y >> 16) & 1u) != 0u;
}

// Returns the clip position of a record's anchor: a world position, or pixels from the top left
// of the view.
vec4 anchorClip(vec3 position, bool screen)
{
    if (screen)
        return vec4(position.x / pc.viewport.x * 2.0 - 1.0, ClipYUp * (1.0 - position.y / pc.viewport.y * 2.0), 0.0, 1.0);
    return pc.viewProjection * vec4(position, 1.0);
}

// Moves `clip` by `pixels`, right and down, on the view.
vec4 offsetClip(vec4 clip, vec2 pixels)
{
    clip.xy += vec2(pixels.x, -ClipYUp * pixels.y) / (pc.viewport.xy * 0.5) * clip.w;
    return clip;
}

// Moves `clip` onto the nearest pixel corner, so that boxes drawn from it keep sharp edges.
vec4 snapClip(vec4 clip)
{
    vec2 pixel = (clip.xy / clip.w * 0.5 + 0.5) * pc.viewport.xy;
    vec2 snapped = floor(pixel + 0.5);
    clip.xy += (snapped - pixel) / (pc.viewport.xy * 0.5) * clip.w;
    return clip;
}

// A position outside the view, for a record that draws nothing.
const vec4 Culled = vec4(2.0, 2.0, 2.0, 1.0);

// Records of a block: each draw of a block starts at its first record.
const uint BlockRecords = 256u;

// Vertices of the two triangles drawn for each record.
const uint RecordVertices = 6u;

// Shapes of a block: each takes two records.
const uint BlockShapes = BlockRecords / 2u;

// One shape: the rows of its transform, its color, and the width of its edges.
struct ShapeInstance
{
    vec4 rows[3];
    vec4 color;
    float width;
};

// Returns shape `index`, counted from the first record.
ShapeInstance loadShape(uint index)
{
    ShapeInstance shape;
    shape.rows[0] = uintBitsToFloat(RECORD(index * 4u));
    shape.rows[1] = uintBitsToFloat(RECORD(index * 4u + 1u));
    shape.rows[2] = uintBitsToFloat(RECORD(index * 4u + 2u));
    uvec4 tail    = RECORD(index * 4u + 3u);
    shape.color   = unpackUnorm4x8(tail.x);
    shape.width   = max(uintBitsToFloat(tail.y), 0.0);
    return shape;
}

// Returns where `shape` places the point `local` of its shape.
vec3 placeShape(ShapeInstance shape, vec3 local)
{
    vec4 point = vec4(local, 1.0);
    return vec3(dot(shape.rows[0], point), dot(shape.rows[1], point), dot(shape.rows[2], point));
}

// Returns where the transform of a batch places `local`, a position its records hold in the
// scene: three rows among the block styles, from the entry the push constants name. Positions on
// the view, and those of a batch left where it was written, stay as they are.
vec3 placeRecord(vec3 local, bool screen)
{
    uint first = pc.font.w;
    if (first == 0u || screen)
        return local;
    vec4 point = vec4(local, 1.0);
    return vec3(dot(uintBitsToFloat(BLOCK_STYLE(first)), point),
                dot(uintBitsToFloat(BLOCK_STYLE(first + 1u)), point),
                dot(uintBitsToFloat(BLOCK_STYLE(first + 2u)), point));
}

// A corner of the quad that draws a line.
struct LineCorner
{
    vec4 position;
    vec3 world;
    float across;     // Signed distance from the middle of the line, in pixels.
};

// Returns corner `corner` of the quad that draws the line from `a` to `b`, `width` pixels wide,
// facing the screen, from the part of the line in front of the camera.
LineCorner expandLine(vec3 a, vec3 b, float width, uint corner, bool screen)
{
    LineCorner result;

    // Clip W is the view depth: the segment keeps what lies past the clip depth.
    vec4 clipA = anchorClip(a, screen);
    vec4 clipB = anchorClip(b, screen);
    float near = screen ? 0.0 : pc.eye.w;
    if (clipA.w < near && clipB.w < near)
    {
        result.position = Culled;
        result.world    = a;
        result.across   = 0.0;
        return result;
    }

    if (clipA.w < near)
    {
        float t = (near - clipA.w) / (clipB.w - clipA.w);
        clipA   = mix(clipA, clipB, t);
        a       = mix(a, b, t);
    }
    else if (clipB.w < near)
    {
        float t = (near - clipB.w) / (clipA.w - clipB.w);
        clipB   = mix(clipB, clipA, t);
        b       = mix(b, a, t);
    }

    vec2 halfSize = pc.viewport.xy * 0.5;
    vec2 screenA  = clipA.xy / clipA.w * halfSize;
    vec2 screenB  = clipB.xy / clipB.w * halfSize;
    vec2 along    = screenB - screenA;
    float len     = length(along);
    vec2 dir      = len > 1e-4 ? along / len : vec2(1.0, 0.0);
    vec2 normal   = vec2(-dir.y, dir.x);

    // Corners: a-, b-, b+, a-, b+, a+. The sides keep a pixel for the antialiased edge, and the
    // ends reach half the width past the points, so lines that meet leave no gap.
    bool atB        = corner == 1u || corner == 2u || corner == 4u;
    float side      = (corner == 2u || corner == 4u || corner == 5u) ? 1.0 : -1.0;
    float extent    = max(width, 1.0) * 0.5 + 1.0;
    float cap       = max(width, 1.0) * 0.5;
    vec4 clip       = atB ? clipB : clipA;
    vec2 offset     = normal * side * extent + dir * (atB ? cap : -cap);
    clip.xy        += offset / halfSize * clip.w;
    result.position = clip;
    result.world    = atB ? b : a;
    result.across   = side * extent;
    return result;
}

// Returns the alpha of a fragment at `world` once faded with distance from the camera.
float distanceFade(float alpha, vec3 world, float fadeDistance)
{
    if (fadeDistance > 0.0)
        alpha *= 1.0 - smoothstep(fadeDistance * 0.5, fadeDistance, distance(world, pc.eye.xyz));
    return alpha;
}

// Returns the premultiplied color with its coverage, scaled for the target.
vec4 storedColor(vec4 color, float coverage)
{
    float alpha = color.a * coverage * pc.viewport.z;
    return vec4(color.rgb * pc.viewport.w * alpha, alpha);
}
