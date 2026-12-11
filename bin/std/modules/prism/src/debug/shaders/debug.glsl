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
    uvec4 buffers;     // Descriptor of the records in X, of the block styles in Y.
    uvec4 font;        // Descriptors of the glyph table in X, the atlas in Y, its sampler in Z.
} pc;

layout(set = 0, binding = 0) uniform texture2D debugTextures[];
layout(set = 0, binding = 1) uniform sampler debugSamplers[];

layout(std430, set = 0, binding = 2) readonly buffer DebugTable
{
    uvec4 data[];
} debugTable[];

#define RECORD(i) debugTable[pc.buffers.x].data[i]
#define BLOCK_STYLE(i) debugTable[pc.buffers.y].data[i]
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

// Returns the alpha of a fragment at `world` once faded with distance from the camera.
float distanceFade(float alpha, vec3 world, float fadeDistance)
{
    if (fadeDistance > 0.0)
        alpha *= 1.0 - smoothstep(fadeDistance * 0.5, fadeDistance, distance(world, pc.eye.xyz));
    return alpha;
}

// Returns the color stored for a display color with its coverage: premultiplied by alpha, before
// the exposure the scene color is kept with.
vec4 storedColor(vec4 color, float coverage)
{
    float alpha = color.a * coverage * pc.viewport.z;
    return vec4(color.rgb * pc.viewport.w * alpha, alpha);
}
