// Colors of the debug views of the probe volume, in linear radiance times the exposure: a probe's
// sphere reflects, as a white Lambertian surface, the irradiance the probe stores toward its
// normal, or is a plain red when the probe is inactive; the irradiance atlas shows its texels; the
// visibility atlas shows the mean distance of each texel over four of its cascade's spacings.

layout(location = 0) in vec3 debugNormal;
layout(location = 1) flat in uint debugProbe;
layout(location = 0) out vec4 fragColor;

void main()
{
    uvec4 atlases = probeAtlases();
    vec4  scale   = probeAtlasScale();
    if (push.view == 1u)
    {
        vec3 normal     = normalize(debugNormal);
        vec3 irradiance = probeSampleAtlas(atlases.x, atlases.z, probeAtlasUv(debugProbe, normal, ProbeIrradianceTexels, scale.xy)).rgb;
        vec3 color      = irradiance / ProbePi * push.exposure;
        if (probeState(debugProbe) == ProbeStateInactive)
            color = vec3(0.5, 0.0, 0.0);
        fragColor = vec4(color, 1.0);
        return;
    }

    vec2 uv = debugNormal.xy;
    if (push.view == 2u)
    {
        fragColor = vec4(probeSampleAtlas(atlases.x, atlases.z, uv).rgb / ProbePi * push.exposure, 1.0);
        return;
    }

    // The rows of the atlas hold the cascades one after the other.
    uvec4 counts  = probeCounts();
    uint  cascade = min(uint(uv.y * float(counts.w)), counts.w - 1u);
    float mean    = probeSampleAtlas(atlases.y, atlases.z, uv).r;
    float grey    = clamp(mean / (4.0 * probeCascadeSpacing(cascade).x), 0.0, 1.0);
    fragColor = vec4(vec3(grey), 1.0);
}
