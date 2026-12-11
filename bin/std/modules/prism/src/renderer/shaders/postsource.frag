#version 450

// Halves the resolved scene color into the source of bloom and exposure metering, with the
// 13-tap filter of Jimenez 2014: five overlapping 2x2 boxes in the pattern of a 4x4 block, whose
// weights add up to one, so the average of the frame is kept and a single bright pixel does not
// flicker as the frame moves.

// Resolved scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
uniform sampler2D sceneColor;

out vec4 fragment;

// Average of the 2x2 texels around the texel corner `corner`, clamped to the image.
vec3 box(ivec2 corner)
{
    ivec2 last = textureSize(sceneColor, 0) - 1;
    vec3 sum = texelFetch(sceneColor, clamp(corner + ivec2(-1, -1), ivec2(0), last), 0).rgb;
    sum += texelFetch(sceneColor, clamp(corner + ivec2(0, -1), ivec2(0), last), 0).rgb;
    sum += texelFetch(sceneColor, clamp(corner + ivec2(-1, 0), ivec2(0), last), 0).rgb;
    sum += texelFetch(sceneColor, clamp(corner, ivec2(0), last), 0).rgb;
    return sum * 0.25;
}

void main()
{
    ivec2 c = ivec2(gl_FragCoord.xy) * 2 + 1;
    vec3 result = box(c) * 0.125;
    result += (box(c + ivec2(-2, -2)) + box(c + ivec2(2, -2)) + box(c + ivec2(-2, 2)) + box(c + ivec2(2, 2))) * 0.03125;
    result += (box(c + ivec2(0, -2)) + box(c + ivec2(-2, 0)) + box(c + ivec2(2, 0)) + box(c + ivec2(0, 2))) * 0.0625;
    result += (box(c + ivec2(-1, -1)) + box(c + ivec2(1, -1)) + box(c + ivec2(-1, 1)) + box(c + ivec2(1, 1))) * 0.125;
    fragment = vec4(max(result, vec3(0.0)), 1.0);
}
