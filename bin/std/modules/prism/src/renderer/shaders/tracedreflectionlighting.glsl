// Returns the light surface `s` sends toward `wo` from everything but the punctual lights: its
// emission, and the light of further bounces from the probes, or the environment beyond them.
vec3 reflectedIndirectLight(TraceSurface s, vec3 wo)
{
    float nv        = clamp(dot(s.normal, wo), 0.0, 1.0);
    uvec2 entries   = floatBitsToUint(traceFrame.environment.zw);
    vec2  fab       = textureLod(prismTexture2D(none, entries.y, entries.x), vec2(nv, s.roughness), 0.0).rg;
    vec3 dielectric = iblGgxReflectance(nv, s.roughness, fab, vec3(0.04), s.specular);
    vec3 metal      = iblGgxReflectance(nv, s.roughness, fab, s.baseColor, 1.0);
    vec3 albedo     = (1.0 - dielectric) * s.baseColor * (1.0 - s.metallic);
    vec3  mirror    = reflect(-wo, s.normal);
    vec3  irradiance = traceEnvironmentRadiance(s.normal) * TracePi;
    vec3  radiance   = traceEnvironmentRadiance(mirror);
    if (passParams.z != 0u)
    {
        vec4 probes    = sampleProbeIrradiance(s.position, s.normal);
        vec4 reflected = sampleProbeRadiance(s.position, mirror);
        irradiance = mix(irradiance, probes.rgb, probes.a);
        radiance   = mix(radiance, reflected.rgb, reflected.a);
    }

    return s.emission + albedo * irradiance / TracePi + mix(dielectric, metal, s.metallic) * radiance;
}
