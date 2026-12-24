// Covers the inside of a glyph from the multi-channel distance field of the font atlas.
layout(location = 0) in vec2 vUv;
layout(location = 1) flat in vec4 vColor;
layout(location = 2) flat in vec3 vWorld;
layout(location = 3) flat in float vFade;
layout(location = 4) flat in float vScale;

layout(location = 0) out vec4 fragment;

void main()
{
    // The median of the three channels is the distance to the outline, positive inside: 128
    // texel units on the outline, 127 more for each spread of atlas pixels.
    vec3 texel     = texture(FONT_ATLAS, vUv).rgb;
    float median   = max(min(texel.r, texel.g), min(max(texel.r, texel.g), texel.b));
    float distance = (median * 255.0 - 128.0) / 127.0 * AtlasSpread * vScale;
    float coverage = distanceFade(clamp(distance + 0.5, 0.0, 1.0), vWorld, vFade);
    if (coverage * vColor.a <= 1.0 / 512.0)
        discard;
    fragment = storedColor(vColor, coverage);
}
