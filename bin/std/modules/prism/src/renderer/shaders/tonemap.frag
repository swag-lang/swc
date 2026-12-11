#version 450

layout(std140) uniform Output
{
    vec4  background;     // Display color shown where nothing was drawn.
    ivec4 options;        // Tone mapper in X: 0 PBR Neutral, 1 ACES, 2 clamp, 3 AgX; bloom levels in Y.
    uvec4 resources;      // Bloom chain buffer entry, first texel of its upsampled level zero, exposure state entry.
    vec4  post;           // Bloom intensity, then the width and height of bloom level zero.
};

PRISM_BUFFER(BloomChain) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(bloomChains);
PRISM_BUFFER(ExposureState) { vec4 state; } PRISM_BUFFER_INSTANCE(exposureStates);

// Resolved scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
uniform sampler2D sceneColor;

out vec4 fragment;

// Khronos PBR Neutral, from the reference implementation of the Khronos 3D Commerce group.
vec3 toneMapPbrNeutral(vec3 color)
{
    const float startCompression = 0.8 - 0.04;
    const float desaturation     = 0.15;

    float x      = min(color.r, min(color.g, color.b));
    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
    color -= offset;

    float peak = max(color.r, max(color.g, color.b));
    if (peak < startCompression)
        return color;

    const float d = 1.0 - startCompression;
    float newPeak = 1.0 - d * d / (peak + d - startCompression);
    color *= newPeak / peak;

    float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0);
    return mix(color, vec3(newPeak), g);
}

// ACES filmic curve fitted by Stephen Hill, as in the glTF Sample Viewer.
vec3 toneMapAces(vec3 color)
{
    // sRGB to XYZ to D65-to-D60 to AP1 to RRT saturation, and back.
    const mat3 inputMatrix  = mat3(0.59719, 0.07600, 0.02840,
                                   0.35458, 0.90834, 0.13383,
                                   0.04823, 0.01566, 0.83777);
    const mat3 outputMatrix = mat3(1.60475, -0.10208, -0.00327,
                                   -0.53108, 1.10813, -0.07276,
                                   -0.07367, -0.00605, 1.07602);

    color = inputMatrix * color;
    vec3 a = color * (color + 0.0245786) - 0.000090537;
    vec3 b = color * (0.983729 * color + 0.4329510) + 0.238081;
    color = outputMatrix * (a / b);
    return clamp(color, 0.0, 1.0);
}

// AgX of Troy Sobotka with its default look, in the minimal form of Benjamin Wrensch: an inset
// into a wider gamut, a log2 encoding from -12.47 to +4.03 stops around middle gray, a sixth
// degree fit of the AgX sigmoid, then the outset and the 2.2 display decoding, so the result is
// linear display light like the other curves. Bright saturated colors desaturate toward white as
// film does, instead of skewing in hue.
vec3 toneMapAgx(vec3 color)
{
    const mat3 inset  = mat3(0.842479062253094, 0.0423282422610123, 0.0423756549057051,
                             0.0784335999999992, 0.878468636469772, 0.0784336,
                             0.0792237451477643, 0.0791661274605434, 0.879142973793104);
    const mat3 outset = mat3(1.19687900512017, -0.0528968517574562, -0.0529716355144438,
                             -0.0980208811401368, 1.15190312990417, -0.0980434501171241,
                             -0.0990297440797205, -0.0989611768448433, 1.15107367264116);
    const float minEv = -12.47393;
    const float maxEv = 4.026069;

    vec3 x  = clamp(log2(max(inset * color, vec3(1e-10))), minEv, maxEv);
    x       = (x - minEv) / (maxEv - minEv);
    vec3 x2 = x * x;
    vec3 x4 = x2 * x2;
    vec3 curve = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
    return pow(max(outset * curve, vec3(0.0)), vec3(2.2));
}

// Bilinear sample of the upsampled bloom level zero, at the center of the fragment.
vec3 bloomAt(vec2 fragment)
{
    ivec2 size  = ivec2(post.yz);
    vec2 p      = fragment * vec2(size) / vec2(textureSize(sceneColor, 0)) - 0.5;
    ivec2 base  = ivec2(floor(p));
    vec2 f      = p - vec2(base);
    vec3 texels[4];
    for (int i = 0; i < 4; i++)
    {
        ivec2 texel = clamp(base + ivec2(i & 1, i >> 1), ivec2(0), size - 1);
        texels[i]   = prismBuffer(bloomChains, resources.x).texels[resources.y + uint(texel.y * size.x + texel.x)].rgb;
    }

    return mix(mix(texels[0], texels[1], f.x), mix(texels[2], texels[3], f.x), f.y);
}

// Encodes linear values with the sRGB transfer function of IEC 61966-2-1.
vec3 encodeSrgb(vec3 linear)
{
    vec3 low  = linear * 12.92;
    vec3 high = 1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(vec3(0.0031308), linear));
}

// Decodes values encoded with the sRGB transfer function.
vec3 decodeSrgb(vec3 encoded)
{
    vec3 low  = encoded / 12.92;
    vec3 high = pow((encoded + 0.055) / 1.055, vec3(2.4));
    return mix(low, high, step(vec3(0.04045), encoded));
}

vec3 toneMap(vec3 color)
{
    if (options.x == 1)
        return toneMapAces(color);
    if (options.x == 2)
        return color;
    if (options.x == 3)
        return toneMapAgx(color);
    return toneMapPbrNeutral(color);
}

void main()
{
    vec4 scene    = texelFetch(sceneColor, ivec2(gl_FragCoord.xy), 0);
    float covered = clamp(scene.a, 0.0, 1.0);
    vec3 color    = max(scene.rgb / max(scene.a, 1e-6), vec3(0.0));

    // Bloom replaces a share of the frame by the average of its blurred levels, which keeps its
    // energy. The glow is light over the whole pixel: over the covered share it mixes with the
    // surface, over the rest it adds to the background.
    vec3 glow = vec3(0.0);
    if (resources.x != 0u)
    {
        glow  = bloomAt(gl_FragCoord.xy) / float(options.y) * post.x;
        color = color * (1.0 - post.x) + glow;
    }

    // The metered exposure scales what the forward pass exposed.
    float scale = resources.z != 0u ? prismBuffer(exposureStates, resources.z).state.y : 1.0;

    // Edges blend with the background in display space, as the background is a display color.
    vec3 display = encodeSrgb(clamp(toneMap(color * scale), 0.0, 1.0));
    vec3 behind  = background.rgb;
    if (resources.x != 0u && covered < 1.0)
        behind = encodeSrgb(clamp(decodeSrgb(behind) + toneMap(glow * scale), 0.0, 1.0));

    fragment = vec4(mix(behind, display, covered), mix(background.a, 1.0, covered));
}
