// Shows one input or result of the screen-space lighting in place of the frame, as display
// values written without tone mapping or encoding, so that a readback measures them directly.

PRISM_PUSH_CONSTANTS
{
    uint  source;      // Texture shown.
    uint  mode;        // Prism.ScreenSpaceDebugView, less one.
    uint  nearest;     // Nearest clamped sampler.
    float exposure;    // Exposure scale of light shown, for the lighting results.
    vec2  size;        // Texels of the full-resolution images.
    float range;       // Texture units of motion shown at full intensity.
} pc;

layout(location = 0) out vec4 fragment;

void main()
{
    vec2 uv    = gl_FragCoord.xy / pc.size;
    vec4 texel = sampleTexture(pc.source, pc.nearest, uv, 0.0);
    vec3 shown = vec3(0.0);
    switch (pc.mode)
    {
    case 0u: // Ambient occlusion: visibility.
        shown = vec3(texel.a);
        break;
    case 1u: // Bent normals, mapped from -1..1 to 0..1.
        shown = length(texel.rgb) > 0.0 ? normalize(texel.rgb) * 0.5 + 0.5 : vec3(0.0);
        break;
    case 2u: // Reflections and indirect diffuse light: the light, tone mapped, where screen rays cover the lobe.
    case 3u:
    {
        vec3 light = texel.rgb * (pc.exposure / max(texel.a, 1e-5));
        shown = light / (1.0 + light) * texel.a;
        break;
    }
    case 4u: // Coverage of the reflection lobe by screen-space hits.
        shown = vec3(texel.a);
        break;
    case 5u: // Motion: X in red and Y in green around one half.
        shown = vec3(clamp(texel.xy / pc.range * 0.5 + 0.5, 0.0, 1.0), 0.0);
        break;
    case 6u: // G-buffer normals.
        shown = decodeOctahedral(texel.xy) * 0.5 + 0.5;
        break;
    case 8u: // Probe diagnostics already encode the three displayed quantities.
        shown = texel.rgb;
        break;
    default: // G-buffer roughness.
        shown = vec3(texel.z);
        break;
    }

    fragment = vec4(shown, 1.0);
}
