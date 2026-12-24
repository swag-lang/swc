#version 330 core

// Converts a PQ or HLG picture to sRGB, texel for texel. Pixel.HdrDisplay is its counterpart on the
// processor, and Pixel.HdrColor states the curves.
uniform sampler2D inLuma;
uniform sampler2D inChromaB;
uniform sampler2D inChromaR;
uniform sampler2D inOpacity;

uniform vec4  levels;       // Scale and offset of luma, then of chroma, for normalized samples.
uniform float opacityScale; // Zero for an opaque picture.
uniform ivec2 halved;       // Whether chroma has half the width and half the height.
uniform mat3  toCoded;      // From luma and chroma to coded red, green and blue.
uniform mat3  toSrgb;       // From the light of the source primaries to that of sRGB, white being one.
uniform vec3  luminance;    // Luminance of the source primaries.
uniform float systemGamma;  // Exponent from scene to display light in HLG, or zero for PQ.

out vec4 color;

// Reads the chroma planes at the center of a luma sample. The nearest sample holds three quarters of
// the weight along a halved axis.
vec2 chromaAt(ivec2 place)
{
    ivec2 last = textureSize(inChromaB, 0) - 1;
    ivec2 near = ivec2(halved.x != 0 ? place.x / 2 : place.x, halved.y != 0 ? place.y / 2 : place.y);
    ivec2 far  = clamp(near + (place & 1) * 2 - 1, ivec2(0), last);
    ivec2 side = ivec2(halved.x != 0 ? far.x : near.x, halved.y != 0 ? far.y : near.y);
    vec2 a = vec2(texelFetch(inChromaB, near, 0).r, texelFetch(inChromaR, near, 0).r);
    vec2 b = vec2(texelFetch(inChromaB, ivec2(side.x, near.y), 0).r, texelFetch(inChromaR, ivec2(side.x, near.y), 0).r);
    vec2 c = vec2(texelFetch(inChromaB, ivec2(near.x, side.y), 0).r, texelFetch(inChromaR, ivec2(near.x, side.y), 0).r);
    vec2 d = vec2(texelFetch(inChromaB, side, 0).r, texelFetch(inChromaR, side, 0).r);
    return mix(mix(a, b, 0.25), mix(c, d, 0.25), 0.25);
}

vec3 pqLight(vec3 value)
{
    vec3 level = pow(value, vec3(32.0 / 2523.0));
    return 10000.0 * pow(max(level - 0.8359375, 0.0) / (18.8515625 - 18.6875 * level), vec3(16384.0 / 2610.0));
}

vec3 hlgLight(vec3 value)
{
    vec3 scene = mix((exp((value - 0.55991073) / 0.17883277) + 0.28466892) / 12.0, value * value / 3.0, lessThanEqual(value, vec3(0.5)));
    float luma = dot(scene, luminance);
    return luma > 0.0 ? scene * pow(luma, systemGamma - 1.0) : scene;
}

void main()
{
    // The planes hold their first row first, and an image its last one.
    ivec2 place = ivec2(gl_FragCoord.xy);
    place.y     = textureSize(inLuma, 0).y - 1 - place.y;

    float luma  = texelFetch(inLuma, place, 0).r * levels.x - levels.y;
    vec3  coded = clamp(toCoded * vec3(luma, chromaAt(place) * levels.z - levels.w), 0.0, 1.0);
    vec3  light = clamp(toSrgb * (systemGamma > 0.0 ? hlgLight(coded) : pqLight(coded)), 0.0, 1.0);
    vec3  shown = mix(1.055 * pow(light, vec3(1.0 / 2.4)) - 0.055, 12.92 * light, lessThanEqual(light, vec3(0.0031308)));
    float alpha = opacityScale > 0.0 ? min(texelFetch(inOpacity, place, 0).r * opacityScale, 1.0) : 1.0;
    color = vec4(shown, alpha);
}
