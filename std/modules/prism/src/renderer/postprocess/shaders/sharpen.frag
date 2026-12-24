#version 450

// Robust contrast-adaptive sharpening of the upscaled or anti-aliased scene color (the RCAS of
// AMD FidelityFX Super Resolution), drawn into the output color the passes after the upscale read
// and draw over (std.prism.034).
//
// The pass draws texel for texel. Each texel is sharpened by a negative lobe of its four
// neighbors, as strong as `sharpness` asks but limited by the local extrema to reduce ringing
// at high-contrast edges. Flat regions stay flat. The
// scene color is linear radiance of any range: the filter works on it mapped into the unit range
// by a reversible curve and maps the result back. Coverage, in alpha, is kept as it is.

// The push constants of the pass, as Prism.SharpenConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  settings;              // Sharpening strength in X, from 0 for none to 1.
    uvec2 sceneColorEntries;     // Texture and sampler table entries of the scene color.
};

// Upscaled scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
#define sceneColor prismTexture2D(none, sceneColorEntries.x, sceneColorEntries.y)

out vec4 fragment;

float peak(vec3 c)
{
    return max(c.r, max(c.g, c.b));
}

vec3 compress(vec3 c)
{
    return c / (1.0 + peak(c));
}

void main()
{
    ivec2 p    = ivec2(gl_FragCoord.xy);
    ivec2 last = textureSize(sceneColor, 0) - 1;
    vec4  e    = texelFetch(sceneColor, p, 0);
    float strength = clamp(settings.x, 0.0, 1.0);
    if (strength <= 0.0)
    {
        fragment = e;
        return;
    }

    //    b
    //  d e f
    //    h
    vec3 b = compress(max(texelFetch(sceneColor, clamp(p + ivec2(0, -1), ivec2(0), last), 0).rgb, vec3(0.0)));
    vec3 d = compress(max(texelFetch(sceneColor, clamp(p + ivec2(-1, 0), ivec2(0), last), 0).rgb, vec3(0.0)));
    vec3 f = compress(max(texelFetch(sceneColor, clamp(p + ivec2(1, 0), ivec2(0), last), 0).rgb, vec3(0.0)));
    vec3 h = compress(max(texelFetch(sceneColor, clamp(p + ivec2(0, 1), ivec2(0), last), 0).rgb, vec3(0.0)));
    vec3 center = max(e.rgb, vec3(0.0));
    float scale = 1.0 + peak(center);
    vec3 c = center / scale;

    // Include the center in the bounds: a bright impulse or dark hole may
    // already be outside the range of all four neighbors.
    vec3  low     = min(min(b, d), min(f, h));
    vec3  high    = max(max(b, d), max(f, h));
    vec3  hitLow  = min(low, c) / max(4.0 * high, vec3(1e-5));
    vec3  hitHigh = (1.0 - max(high, c)) / min(4.0 * low - 4.0, vec3(-1e-5));
    vec3  lobes   = max(-hitLow, hitHigh);
    const float Limit = 0.25 - 1.0 / 16.0;
    float lobe    = max(-Limit, min(max(lobes.r, max(lobes.g, lobes.b)), 0.0)) * strength;

    // Evaluate the correction relative to the original center. Scaling both
    // sides of the inverse curve by (1 + peak) keeps a flat HDR field exact
    // even near the half-float limit, where 1 - compress(c) loses precision.
    vec3 detail = (b + d) + (f + h) - 4.0 * c;
    vec3 sharpened = max(center + detail * (scale * lobe / (4.0 * lobe + 1.0)), vec3(0.0));
    float divisor = max(scale - peak(sharpened), scale / 65505.0);
    fragment = vec4(sharpened / divisor, e.a);
}
