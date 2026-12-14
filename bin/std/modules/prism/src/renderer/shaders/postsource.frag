#version 450

// Halves the resolved scene color into the source of bloom and exposure metering, with the
// 13-tap filter of Jimenez 2014: five overlapping 2x2 boxes in the pattern of a 4x4 block, whose
// weights add up to one, so the average of the frame is kept and a single bright pixel does not
// flicker as the frame moves.

// The push constants of the pass: the texture and sampler table entries of the scene color.
PRISM_PUSH_CONSTANTS
{
    uvec2 sceneColorEntries;
};

// Resolved scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
#define sceneColor prismTexture2D(none, sceneColorEntries.x, sceneColorEntries.y)

out vec4 fragment;

// A linear sample at a texel corner averages the surrounding four texels.
// Clamp explicitly since the scene may be a repeating texture or a clamped target.
vec3 box(vec2 corner)
{
    vec2 size = vec2(textureSize(sceneColor, 0));
    vec2 uv = clamp(corner, vec2(0.5), size - 0.5) / size;
    return textureLod(sceneColor, uv, 0.0).rgb;
}

void main()
{
    vec2 size = vec2(textureSize(sceneColor, 0));
    vec2 c = gl_FragCoord.xy * (size / max(floor(size * 0.5), vec2(1.0)));
    vec3 result = box(c) * 0.125;
    result += (box(c + vec2(-2, -2)) + box(c + vec2(2, -2)) + box(c + vec2(-2, 2)) + box(c + vec2(2, 2))) * 0.03125;
    result += (box(c + vec2(0, -2)) + box(c + vec2(-2, 0)) + box(c + vec2(2, 0)) + box(c + vec2(0, 2))) * 0.0625;
    result += (box(c + vec2(-1, -1)) + box(c + vec2(1, -1)) + box(c + vec2(-1, 1)) + box(c + vec2(1, 1))) * 0.125;
    fragment = vec4(max(result, vec3(0.0)), 1.0);
}
