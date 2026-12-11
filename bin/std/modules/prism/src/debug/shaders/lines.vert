// Expands each line record into a quad that faces the screen, `width` pixels wide, from the
// part of the segment in front of the camera.
layout(location = 0) out vec4 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) out float vAcross;          // Signed distance from the middle of the line, in pixels.
layout(location = 3) flat out float vWidth;
layout(location = 4) flat out float vFade;

void main()
{
    uint vertex  = uint(gl_VertexIndex);
    uint segment = vertex / RecordVertices;
    uint corner  = vertex - segment * RecordVertices;
    uvec4 first  = RECORD(segment * 2u);
    uvec4 second = RECORD(segment * 2u + 1u);
    vec3 a       = uintBitsToFloat(first.xyz);
    vec3 b       = uintBitsToFloat(second.xyz);
    float width  = max(uintBitsToFloat(second.w), 0.0);
    uvec4 style  = BLOCK_STYLE(segment / BlockRecords);
    bool screen  = isScreen(style);
    vFade        = uintBitsToFloat(style.x);
    vColor       = unpackUnorm4x8(first.w);
    vWidth       = width;

    // Clip W is the view depth: the segment keeps what lies past the clip depth.
    vec4 clipA = anchorClip(a, screen);
    vec4 clipB = anchorClip(b, screen);
    float near = screen ? 0.0 : pc.eye.w;
    if (clipA.w < near && clipB.w < near)
    {
        gl_Position = Culled;
        vAcross     = 0.0;
        vWorld      = a;
        return;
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
    bool atB      = corner == 1u || corner == 2u || corner == 4u;
    float side    = (corner == 2u || corner == 4u || corner == 5u) ? 1.0 : -1.0;
    float extent  = max(width, 1.0) * 0.5 + 1.0;
    float cap     = max(width, 1.0) * 0.5;
    vec4 clip     = atB ? clipB : clipA;
    vec2 offset   = normal * side * extent + dir * (atB ? cap : -cap);
    clip.xy      += offset / halfSize * clip.w;
    gl_Position   = clip;
    vAcross       = side * extent;
    vWorld        = atB ? b : a;
}
