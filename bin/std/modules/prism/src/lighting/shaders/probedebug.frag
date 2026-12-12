// Colors of the debug views of the probe volume, in linear radiance times the exposure: a probe's
// sphere reflects, as a white Lambertian surface, the irradiance the probe stores toward its
// normal, or is a plain red when the probe is inactive; the irradiance atlas shows its texels; the
// visibility atlas shows the mean distance of each texel over four of its cascade's spacings.

layout(location = 0) in vec3 debugNormal;
layout(location = 1) flat in uint debugProbe;
layout(location = 0) out vec4 fragColor;

void main()
{
    if (push.view == ProbeDebugInstanceBvh)
    {
        vec2 uv = debugNormal.xy;
        if (all(greaterThan(min(uv, 1.0 - uv), 1.25 * fwidth(uv))))
            discard;
        fragColor = vec4(debugProbe == 0u ? vec3(0.03, 0.28, 0.8) : vec3(0.02, 0.65, 0.3), 1.0);
        return;
    }

    if (push.view == ProbeDebugState)
    {
        ivec3 grid = probeGridOf(debugProbe);
        uint state = probeIsCurrent(debugProbe, grid) ? probeState(debugProbe) : ProbeStateFresh;
        vec3 color = vec3(0.05, 0.3, 0.8);
        if (state == ProbeStateInactive)
            color = vec3(0.7, 0.01, 0.02);
        else if (state == ProbeStatePending || (state == ProbeStateActive && probeUpdates(debugProbe) < 2u))
            color = vec3(0.9, 0.36, 0.02);
        else if (state == ProbeStateActive)
            color = vec3(0.04, 0.65, 0.1);
        fragColor = vec4(color * (0.65 + 0.35 * max(0.0, normalize(debugNormal).y)), 1.0);
        return;
    }

    uvec4 atlases = probeAtlases();
    vec4  scale   = probeAtlasScale();
    if (push.view == ProbeDebugIrradiance)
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
    if (push.view == ProbeDebugIrradianceAtlas)
    {
        // Only the bordered irradiance maps are displayed. Stop at the last texel
        // center so linear filtering cannot pick up the history stored just below.
        float rows = float(probeCounts().z * probeCounts().w * (ProbeIrradianceTexels + 2u));
        uv.y = min(uv.y * rows, rows - 0.5) * scale.y;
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
