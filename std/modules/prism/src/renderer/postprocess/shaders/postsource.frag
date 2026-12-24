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
// Reflect before clamping so the outer lobes preserve the mean at the border.
vec3 box(vec2 corner)
{
    vec2 size = vec2(textureSize(sceneColor, 0));
    vec2 uv = clamp(min(abs(corner), 2.0 * size - corner), vec2(0.5), size - 0.5) / size;
    return textureLod(sceneColor, uv, 0.0).rgb;
}

// For odd extents split the footprint between three source texels,
// as in bloom.comp. Fold adjacent weights into linear texture samples.
struct Kernel
{
    vec4 positions;
    vec4 weights;
};

Kernel axis(float index, float size, bool wide)
{
    if (size == 1.0)
        return Kernel(vec4(0.5), vec4(1, 0, 0, 0));
    float count = floor(size * 0.5);
    float odd = size - 2.0 * count;
    float a = (count - index * odd) / size;
    float b = count / size;
    float c = 1.0 - a - b;
    vec4 even = wide ? vec4(a, 2.0 * a + c, a + 2.0 * c, c) : vec4(a, a + c, c, 0.0);
    vec4 other = wide ? vec4(b, 2.0 * b, b, 0.0) : vec4(b, b, 0.0, 0.0);
    vec4 sum = even + other;
    vec4 positions = 2.0 * index + (wide ? -1.5 : -0.5) + vec4(0, 2, 4, 6) + other / max(sum, vec4(1e-8));
    return Kernel(positions, sum * (wide ? 0.25 : 0.5));
}

vec3 filtered(vec2 index, vec2 size, bool wide)
{
    Kernel x = axis(index.x, size.x, wide);
    Kernel y = axis(index.y, size.y, wide);
    ivec2 taps = ivec2(wide ? 3 : 2) + (ivec2(size) & 1);
    taps = min(taps, ivec2(size));
    vec3 result = vec3(0.0);
    for (int j = 0; j < taps.y; ++j)
        for (int i = 0; i < taps.x; ++i)
            result += box(vec2(x.positions[i], y.positions[j])) * (x.weights[i] * y.weights[j]);
    return result;
}

void main()
{
    vec2 size = vec2(textureSize(sceneColor, 0));
    if (any(notEqual(mod(size, 2.0), vec2(0.0))))
    {
        vec2 index = floor(gl_FragCoord.xy);
        vec3 color = (filtered(index, size, true) + filtered(index, size, false)) * 0.5;
        fragment = vec4(max(color, vec3(0.0)), 1.0);
        return;
    }
    vec2 c = gl_FragCoord.xy * (size / max(floor(size * 0.5), vec2(1.0)));
    vec3 result = box(c) * 0.125;
    result += (box(c + vec2(-2, -2)) + box(c + vec2(2, -2)) + box(c + vec2(-2, 2)) + box(c + vec2(2, 2))) * 0.03125;
    result += (box(c + vec2(0, -2)) + box(c + vec2(-2, 0)) + box(c + vec2(2, 0)) + box(c + vec2(0, 2))) * 0.0625;
    result += (box(c + vec2(-1, -1)) + box(c + vec2(1, -1)) + box(c + vec2(-1, 1)) + box(c + vec2(1, 1))) * 0.125;
    fragment = vec4(max(result, vec3(0.0)), 1.0);
}
