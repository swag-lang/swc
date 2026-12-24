void accumulateReflectedLight(TraceSurface s, vec3 wo, TraceLightSample light, inout vec3 result)
{
    vec3 value = traceEvaluate(s, wo, light.direction) * light.radiance;
    if (all(equal(value, vec3(0.0))))
        return;

    vec3 origin = traceOffset(s.position, s.geometric, light.direction);
    float reach = traceLightSegment(s.position, origin, light);
#ifdef TRACE_GLASS_REFLECTION
    result += value * traceGlassLightVisibility(origin, light.direction, reach);
#else
    if (!traceAny(origin, light.direction, reach))
        result += value;
#endif
}

// Returns the light the punctual lights of the traced scene send from surface `s` toward `wo`,
// each light's shadow traced.
vec3 reflectedDirectLight(TraceSurface s, vec3 wo, uint lightCount)
{
    vec3 result = vec3(0.0);
    for (uint i = 0u; i < lightCount; i++)
    {
        accumulateReflectedLight(s, wo, tracePunctual(i, s.position), result);
    }

    return result;
}

// Returns the light surface `s` sends toward `wo` from everything but the punctual lights: its
// emission, and the light of further bounces from the probes, or the environment beyond them.
vec3 reflectedIndirectLight(TraceSurface s, vec3 wo)
{
    float nv        = clamp(dot(s.normal, wo), 0.0, 1.0);
    uvec2 entries   = floatBitsToUint(traceFrame.environment.zw);
    vec2  fab       = textureLod(prismTexture2D(none, entries.y, entries.x), vec2(nv, s.roughness), 0.0).rg;
    vec3 dielectric = iblGgxReflectance(nv, s.roughness, fab, vec3(s.iorF0), s.specular);
    vec3 metal      = iblGgxReflectance(nv, s.roughness, fab, s.baseColor, 1.0);
    vec3 albedo     = (1.0 - dielectric) * s.baseColor * (1.0 - s.metallic);
    vec3  mirror    = reflect(-wo, s.normal);
    vec4 probes = vec4(0.0);
    vec3 reflected = vec3(0.0);
    vec4 sky = vec4(0.0);
    if (passParams.z != 0u)
    {
        // Bias visibility along the geometric normal, as for the screen hit.
        probes = sampleProbeTransport(s.position, s.geometric, s.normal, mirror, true, true, true, reflected, sky);
    }

    vec3 diffuse = probes.rgb / ProbePi;
    vec3 radiance = (reflected + sky.rgb) / ProbePi;
    if (probes.a < 1.0)
    {
        // A partially covered hit can already see a blocked sky. Match the
        // raster fallback so switching between screen and world rays does
        // not alternately light and shadow the same surface.
        float confidence = smoothstep(0.0, 0.02, probes.a);
        vec3 environment = traceEnvironmentRadiance(s.normal);
        vec3 fallback = mix(environment, min(environment, diffuse), confidence);
        diffuse = mix(fallback, diffuse, probes.a);
        float visibility = mix(1.0, clamp(sky.a, 0.0, 1.0), confidence);
        radiance = mix(traceEnvironmentRadiance(mirror) * visibility, radiance, probes.a);
    }

    return s.emission + albedo * diffuse + mix(dielectric, metal, s.metallic) * radiance;
}
