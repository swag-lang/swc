#version 450

// Robust contrast-adaptive sharpening of the upscaled or anti-aliased scene color (the RCAS of
// AMD FidelityFX Super Resolution), drawn into the output color the passes after the upscale read
// and draw over (std.prism.034).
//
// The pass draws texel for texel. Each texel is sharpened by a negative lobe of its four
// neighbors, as strong as `sharpness` asks but no stronger than keeps the result within the range
// of those neighbors, so that edges gain contrast without ringing and flat regions stay flat. The
// scene color is linear radiance of any range: the filter works on it mapped into the unit range
// by a reversible curve and maps the result back. Coverage, in alpha, is kept as it is.

layout(std140) uniform Sharpen
{
    vec4 settings;     // Sharpening strength in X, from 0 for none to 1.
};

// Upscaled scene color: pre-exposed linear radiance, premultiplied by the coverage in alpha.
uniform sampler2D sceneColor;

out vec4 fragment;

// Maps linear radiance into the unit range, and back.
vec3 compress(vec3 c)
{
    return c / (1.0 + max(c.r, max(c.g, c.b)));
}

vec3 expand(vec3 c)
{
    return c / max(1.0 - max(c.r, max(c.g, c.b)), 1e-4);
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
    vec3 c = compress(max(e.rgb, vec3(0.0)));

    // The strongest lobe that keeps the result within the neighbors' range, per channel.
    vec3  low     = min(min(b, d), min(f, h));
    vec3  high    = max(max(b, d), max(f, h));
    vec3  hitLow  = low / max(4.0 * high, vec3(1e-5));
    vec3  hitHigh = (1.0 - high) / min(4.0 * low - 4.0, vec3(-1e-5));
    vec3  lobes   = max(-hitLow, hitHigh);
    const float Limit = 0.25 - 1.0 / 16.0;
    float lobe    = max(-Limit, min(max(lobes.r, max(lobes.g, lobes.b)), 0.0)) * strength;

    vec3 sharpened = (lobe * (b + d + f + h) + c) / (4.0 * lobe + 1.0);
    fragment = vec4(expand(clamp(sharpened, vec3(0.0), vec3(0.999))), e.a);
}
