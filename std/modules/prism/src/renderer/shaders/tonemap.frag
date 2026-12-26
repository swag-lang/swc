#version 450

// The push constants of the pass, as Prism.OutputConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  background;     // Display color shown where nothing was drawn.
    ivec4 options;        // Tone mapper, grain strength and frame phase packed in X; bloom levels in Y; local grid in ZW.
    uvec4 resources;      // Bloom chain, first bloom texel, exposure state and local map entries.
    vec4  post;           // Bloom intensity, width and height of level zero, saturation minus one.
    uint contrast;
    float sourceWidth, sourceHeight, spacing;
    uvec2 sceneColorEntries;     // Texture and sampler table entries of the scene color.
    float shadowRange;
    uint grade[8];               // Three gain/power pairs per range, then film controls.
    uint effects;                // Dither mode in bits 0–1, dispersion in bits 2–15, vignette coefficient as float16 above.
};

PRISM_BUFFER(BloomChain) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(bloomChains);
PRISM_BUFFER(ExposureState) { vec4 state; } PRISM_BUFFER_INSTANCE(exposureStates);
PRISM_BUFFER(LocalExposure) { vec4 cells[]; } PRISM_BUFFER_INSTANCE(localExposureMaps);

// Resolved scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
#define sceneColor prismTexture2D(none, sceneColorEntries.x, sceneColorEntries.y)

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
vec3 toneMapAgx(vec3 color, bool punchy)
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
    // The Punchy look of Blender's AgX: an ASC CDL power of 1.35 and saturation of 1.4 on the
    // encoded curve, around its Rec. 709 luminance.
    if (punchy)
    {
        float luma = dot(curve, vec3(0.2126, 0.7152, 0.0722));
        curve = pow(max(curve, vec3(0.0)), vec3(1.35));
        curve = luma + 1.4 * (curve - luma);
    }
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

vec4 localCell(ivec2 cell)
{
    ivec2 size = options.zw;
    cell = clamp(cell, ivec2(0), size - 1);
    uint index = uint(cell.y * size.x + cell.x);
    return prismBuffer(localExposureMaps, resources.w).cells[index];
}

// Reconstructs local adaptation at this pixel without blending across a strong luminance edge.
float localLuminance(vec2 fragment, float pixelLog)
{
    vec2 outputSize = vec2(textureSize(sceneColor, 0));
    vec2 sourcePosition = fragment * vec2(sourceWidth, sourceHeight) / outputSize;
    // A partial last cell samples the last texel instead of its nominal center.
    vec2 first = vec2(floor(spacing * 0.5) + 0.5);
    ivec2 base = ivec2(floor((sourcePosition - first) / spacing));
    vec2 lower = first + vec2(base) * spacing;
    vec2 upper = min(lower + spacing, vec2(sourceWidth, sourceHeight) - 0.5);
    vec2 f = clamp((sourcePosition - lower) / max(upper - lower, vec2(1.0)), 0.0, 1.0);
    vec4 cells[4] = vec4[4](localCell(base), localCell(base + ivec2(1, 0)),
                            localCell(base + ivec2(0, 1)), localCell(base + ivec2(1, 1)));
    vec4 spatial = vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y),
                        (1.0 - f.x) * f.y, f.x * f.y);
    float sum = 0.0;
    float total = 0.0;
    for (int i = 0; i < 4; ++i)
    {
        float edge = exp2(-abs(cells[i].x - pixelLog) * 2.0);
        float weight = spatial[i] * edge;
        sum += cells[i].y * weight;
        total += weight;
    }

    return total > 1e-30 ? sum / total : prismBuffer(exposureStates, resources.z).state.z;
}

// Join two tangent curves in log exposure space at a linear segment.
// Anchor the toe at 18 percent gray and reserve 4 percent white headroom.
vec3 filmResponse(vec3 rgb, float slope, float toe, float shoulder)
{
    float low = clamp(1.0 - toe, 0.18, 1.0);
    float high = clamp(shoulder, 0.18, 1.0);
    float width = 1.04 - high;
    float pivot = low * atanh(0.18 / low - 1.0);
    vec3 x = slope * log2(max(rgb, vec3(1e-20)) / 0.18) * 0.30102999566 + (low + pivot);
    vec3 dark = low * (1.0 + tanh(min(x / low - 1.0, vec3(0.0)))) + max(x - low, vec3(0.0));
    vec3 bright = high + width * tanh(max((x - high) / width, vec3(0.0))) + min(x - high, vec3(0.0));
    if (high >= low)
        return mix(dark, bright, step(vec3(low), x));
    return mix(dark, bright, smoothstep(vec3(high), vec3(low), x));
}

vec3 toneMap(vec3 color)
{
    int mapper = options.x & 255;
    if (resources.z != 0u)
    {
        vec2 r = unpackHalf2x16(grade[0]);
        vec2 g = unpackHalf2x16(grade[1]);
        vec2 b = unpackHalf2x16(grade[2]);
        vec3 powers = vec3(r.y, g.y, b.y);
        vec3 inputColor = color;
        if (any(notEqual(powers, vec3(1.0))))
            color = pow(color, powers);
        color *= vec3(r.x, g.x, b.x);
        if (shadowRange > 0.0)
        {
            float luma = dot(inputColor, vec3(0.2126, 0.7152, 0.0722));
            vec2 dr = unpackHalf2x16(grade[3]);
            vec2 dg = unpackHalf2x16(grade[4]);
            vec2 db = unpackHalf2x16(grade[5]);
            vec3 shadows = pow(inputColor, vec3(dr.y, dg.y, db.y)) * vec3(dr.x, dg.x, db.x);
            color = mix(shadows, color, smoothstep(0.0, shadowRange, luma));
        }
        if (post.w != 0.0)
            color = max(vec3(0.0), color + post.w * (color - dot(color, vec3(0.2126, 0.7152, 0.0722))));
        vec2 film = unpackHalf2x16(grade[6]);
        if (mapper == 0 && film.x > 0.0)
            return filmResponse(color, film.x, film.y, unpackHalf2x16(grade[7]).x);
    }
    if (mapper == 1)
        return toneMapAces(color);
    if (mapper == 2)
        return color;
    if (mapper >= 3)
        return toneMapAgx(color, mapper == 4);
    return toneMapPbrNeutral(color);
}

// Triangular noise from -1 to 1. The fixed phase spreads display quantization without flicker,
// and the grain uses a separate phase for each frame.
float triangularNoise(uvec2 p, uint phase)
{
    uint h = p.x * 1597334677u ^ p.y * 3812015801u ^ phase * 1013904223u;
    h = h * 747796405u + 2891336453u;
    h = ((h >> ((h >> 28u) + 4u)) ^ h) * 277803737u;
    h ^= h >> 22u;
    return (float(h & 0xFFFFu) + float(h >> 16u)) / 65535.0 - 1.0;
}

void main()
{
    vec4 scene    = texelFetch(sceneColor, ivec2(gl_FragCoord.xy), 0);
    float covered = clamp(scene.a, 0.0, 1.0);

    float transmission = 1.0;
    if (effects > 0xFFFFu && (covered > 0.0 || resources.x != 0u))
    {
        // cos^4 falloff of an ideal lens. Measure radius in sensor pixels for any aspect ratio.
        float vignette = unpackHalf2x16(effects).y;
        vec2 size = vec2(textureSize(sceneColor, 0));
        vec2 p = 2.0 * gl_FragCoord.xy - size;
        float radiusSquared = dot(p, p) / dot(size, size);
        float cosSquared = 1.0 / (1.0 + vignette * radiusSquared);
        transmission = cosSquared * cosSquared;
    }

    float scale = resources.z != 0u ? prismBuffer(exposureStates, resources.z).state.y : 1.0;
    vec3 glow   = vec3(0.0);
    vec3 behind = background.rgb;
    if (resources.x != 0u)
    {
        glow = bloomAt(gl_FragCoord.xy) / float(options.y) * post.x;
        if (covered < 1.0)
            behind = encodeSrgb(clamp(decodeSrgb(behind) + toneMap(glow * scale * transmission), 0.0, 1.0));
    }

    // Bloom still lights the background of pixels with no scene coverage.
    if (covered == 0.0)
    {
        fragment = vec4(behind, background.a);
        return;
    }

    vec3 color = max(scene.rgb / max(scene.a, 1e-6), vec3(0.0));

    // The global meter remains the reference for local corrections; the map only changes the
    // scene's exposure around it, before the tone curve.
    float localScale = 1.0;
    if (resources.w != 0u)
    {
        float luminance = dot(color, vec3(0.2126, 0.7152, 0.0722));
        float pixelLog = log2(max(luminance, 1e-6));
        float localLog = localLuminance(gl_FragCoord.xy, pixelLog);
        float globalLog = prismBuffer(exposureStates, resources.z).state.z;
        vec2 amounts = unpackHalf2x16(contrast);
        float detail = unpackHalf2x16(grade[7]).y;
        if (detail > 0.0)
        {
            // The camera may have reached its EV limit. Center the local
            // correction on exposed middle gray even when the histogram has not.
            float base = localLog + log2(max(scale, 1e-20) / 0.18);
            float slope = base < 0.0 ? amounts.x : amounts.y;
            localScale = exp2(base * (slope - 1.0) + (pixelLog - localLog) * (detail - 1.0));
        }
        else
            localScale = exp2(clamp(globalLog - localLog, -2.0, 2.0) * amounts.x);
    }

    uint dispersion = (effects & 0xFFFFu) >> 2u;
    if (dispersion != 0u)
    {
        vec2 size = vec2(textureSize(sceneColor, 0));
        vec2 uv = gl_FragCoord.xy / size;
        // Opposite magnification changes about the optical center give the red and blue positions.
        vec2 shift = (2.0 * uv - 1.0) * (float(dispersion) * (1.0 / 256.0) / length(size));
        vec4 red = textureLod(sceneColor, uv - shift, 0.0);
        vec4 blue = textureLod(sceneColor, uv + shift, 0.0);
        // A shifted sample can see through the scene. Fill its uncovered portion with the native channel.
        color.r = max(0.0, red.r + color.r * (1.0 - clamp(red.a, 0.0, 1.0)));
        color.b = max(0.0, blue.b + color.b * (1.0 - clamp(blue.a, 0.0, 1.0)));
    }

    // Bloom replaces a share of the frame by the average of its blurred levels.
    if (resources.x != 0u)
        color = color * (1.0 - post.x) + glow;

    // Edges blend with the background in display space, as the background is a display color.
    vec3 display = encodeSrgb(clamp(toneMap(color * scale * localScale * transmission), 0.0, 1.0));
    uvec2 pixel = uvec2(gl_FragCoord.xy);
    uint grainAmount = (uint(options.x) >> 8u) & 255u;
    if (grainAmount != 0u)
    {
        // Keep the grain strongest in the midtones and fade it to zero at black and white.
        float luma = dot(display, vec3(0.2126, 0.7152, 0.0722));
        float amplitude = luma * (1.0 - luma) * (float(grainAmount) * (0.32 / 255.0));
        uint phase = (uint(options.x) >> 16u) + 65536u;
        display = clamp(display + triangularNoise(pixel, phase) * amplitude, 0.0, 1.0);
    }

    uint ditherMode = effects & 3u;
    float dither = ditherMode == 1u ? 1.0 / 255.0 : (ditherMode == 2u ? 1.0 / 1023.0 : 0.0);
    vec3 shown = mix(behind, display, covered) + triangularNoise(pixel, 0u) * dither;
    fragment = vec4(clamp(shown, 0.0, 1.0), mix(background.a, 1.0, covered));
}
