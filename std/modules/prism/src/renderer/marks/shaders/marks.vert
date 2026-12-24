#version 450
#extension GL_EXT_nonuniform_qualifier : require

// Expands each point into a square and each segment into a quad that face the screen, from the
// vertices of a storage buffer: a position, and a color packed in eight bits per channel.
layout(push_constant) uniform MarkPush
{
    mat4  toClip;       // Local space of the marks to clip space.
    vec4  baseColor;    // Exposed base color, opacity in W.
    vec4  emission;     // Exposed emission; in W, the alpha below which a masked mark is cut.
    vec4  view;         // Width and height in pixels, view depth where segments are clipped, depth added toward the camera.
    float size;         // Size in pixels, or its product by the view depth.
    uint  vertices;     // Buffer table entry of the vertices.
    uint  flags;
    uint  instance;     // Slot of the instance, for the picking pass.
} pc;

layout(std430, set = 0, binding = 2) readonly buffer MarkVertices
{
    uvec4 data[];
} markVertices[];

const uint LinesFlag   = 1u;
const uint SceneFlag   = 2u;     // The size shrinks with the view depth.
const uint OpaqueFlag  = 4u;
const uint PickingFlag = 16u;

// Pixels added to the size of a mark where it is picked.
const float PickingMargin = 6.0;

layout(location = 0) out vec4 vColor;
layout(location = 1) noperspective out vec2 vOffset;     // From the middle of the mark, in pixels; X is zero for a line.
layout(location = 2) noperspective out float vSize;      // Size of the mark, in pixels.

// Returns the color of `vertex`, stored as its square root.
vec4 markColor(uvec4 vertex)
{
    vec4 stored = unpackUnorm4x8(vertex.w);
    vec4 color  = vec4(stored.rgb * stored.rgb, stored.a) * pc.baseColor;
    return vec4(color.rgb + pc.emission.rgb, (pc.flags & OpaqueFlag) != 0u && pc.emission.w == 0.0 ? 1.0 : color.a);
}

float pixelSize(float viewDepth)
{
    float size = (pc.flags & SceneFlag) != 0u ? pc.size / viewDepth : pc.size;
    return (pc.flags & PickingFlag) != 0u ? size + PickingMargin : size;
}

void main()
{
    uint  record  = uint(gl_VertexIndex) / 6u;
    uint  corner  = uint(gl_VertexIndex) - record * 6u;
    vec2  halfs   = pc.view.xy * 0.5;
    bool  right   = corner == 1u || corner == 2u || corner == 4u;
    bool  top     = corner == 2u || corner == 4u || corner == 5u;
    vec4  clip;

    // Clip W is the view depth, or one for an orthographic camera.
    if ((pc.flags & LinesFlag) == 0u)
    {
        uvec4 vertex = markVertices[pc.vertices].data[record];
        clip         = pc.toClip * vec4(uintBitsToFloat(vertex.xyz), 1.0);
        vColor       = markColor(vertex);
        vOffset      = vec2(0.0);
        vSize        = 0.0;
        if (clip.w < pc.view.z)
        {
            gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
            return;
        }

        // A pixel more on each side keeps every pixel the round edge reaches.
        vSize    = pixelSize(clip.w);
        vOffset  = vec2(right ? 1.0 : -1.0, top ? 1.0 : -1.0) * (max(vSize, 1.0) * 0.5 + 1.0);
        clip.xy += vOffset / halfs * clip.w;
    }
    else
    {
        uvec4 first  = markVertices[pc.vertices].data[record * 2u];
        uvec4 second = markVertices[pc.vertices].data[record * 2u + 1u];
        vec4  clipA  = pc.toClip * vec4(uintBitsToFloat(first.xyz), 1.0);
        vec4  clipB  = pc.toClip * vec4(uintBitsToFloat(second.xyz), 1.0);
        vec4  colorA = markColor(first);
        vec4  colorB = markColor(second);
        vColor       = colorA;
        vOffset      = vec2(0.0);
        vSize        = 0.0;
        if (clipA.w < pc.view.z && clipB.w < pc.view.z)
        {
            gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
            return;
        }

        // Keep the part of the segment in front of the camera.
        if (clipA.w < pc.view.z)
        {
            float t = (pc.view.z - clipA.w) / (clipB.w - clipA.w);
            clipA   = mix(clipA, clipB, t);
            colorA  = mix(colorA, colorB, t);
        }
        else if (clipB.w < pc.view.z)
        {
            float t = (pc.view.z - clipB.w) / (clipA.w - clipB.w);
            clipB   = mix(clipB, clipA, t);
            colorB  = mix(colorB, colorA, t);
        }

        vec2  along  = clipB.xy / clipB.w * halfs - clipA.xy / clipA.w * halfs;
        float len    = length(along);
        vec2  dir    = len > 1e-4 ? along / len : vec2(1.0, 0.0);
        vec2  normal = vec2(-dir.y, dir.x);

        // The sides keep a pixel for the antialiased edge, and the ends reach half the width past
        // the vertices, so segments that meet leave no gap.
        clip          = right ? clipB : clipA;
        vColor        = right ? colorB : colorA;
        vSize         = pixelSize(clip.w);
        float cap     = max(vSize, 1.0) * 0.5;
        vOffset       = vec2(0.0, (top ? 1.0 : -1.0) * (cap + 1.0));
        clip.xy      += (normal * vOffset.y + dir * (right ? cap : -cap)) / halfs * clip.w;
    }

    // Marks lie on the surfaces they outline: a step toward the camera keeps them in front.
    clip.z     += pc.view.w;
    gl_Position = clip;
}
