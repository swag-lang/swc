void accumulateReflectedLight(TraceSurface s, vec3 wo, TraceLightSample light, inout vec3 result)
{
    vec3 value = traceEvaluate(s, wo, light.direction) * light.radiance;
    if (all(equal(value, vec3(0.0))))
        return;

    vec3 origin = traceOffset(s.position, s.geometric, light.direction);
    float reach = light.distance * (1.0 - 1e-3);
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
    vec3 dielectric = iblGgxReflectance(nv, s.roughness, fab, vec3(traceIorF0(s.material)), s.specular);
    vec3 metal      = iblGgxReflectance(nv, s.roughness, fab, s.baseColor, 1.0);
    vec3 albedo     = (1.0 - dielectric) * s.baseColor * (1.0 - s.metallic);
    vec3  mirror    = reflect(-wo, s.normal);
    vec3  irradiance = traceEnvironmentRadiance(s.normal) * TracePi;
    vec3  radiance   = traceEnvironmentRadiance(mirror);
    if (passParams.z != 0u)
    {
        // Both directions use the same receiver, visibility and cascade weights.
        vec3 reflected;
        vec4 probes = sampleProbeLobes(s.position, s.normal, s.normal, mirror, true, true, reflected);
        irradiance = mix(irradiance, probes.rgb, probes.a);
        radiance   = mix(radiance, reflected / ProbePi, probes.a);
    }

    return s.emission + albedo * irradiance / TracePi + mix(dielectric, metal, s.metallic) * radiance;
}
