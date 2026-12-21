// Analytic height layer beyond the volumetric grid, shared by opaque and blended surfaces.
PRISM_BUFFER(FogTailLights) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(fogTailBuffers);

float fogTailPhase(float cosine, float anisotropy)
{
    float g = clamp(anisotropy, -0.95, 0.95);
    float denominator = max(1.0 + g * g - 2.0 * g * cosine, 1e-3);
    return (1.0 - g * g) / (12.56637061436 * denominator * sqrt(denominator));
}

vec4 extendFog(vec4 medium, vec3 origin, vec3 ray, float distance, float reach,
               vec4 profile, vec4 extra, vec3 extraRadiance, vec4 ambient, uvec4 lights, uint samplerIndex)
{
    float segment = exp(-heightOpticalDepth(profile.xyz, origin.y, ray.y, distance));
    vec3 incoming = vec3(0.0);
    if (ambient.y > 0.0)
        incoming = texelFetch(prismTexture2D(none, floatBitsToUint(ambient.x), samplerIndex), ivec2(0), 0).rgb * (0.282095 * ambient.y);
    if ((lights.z & 1u) != 0u && ambient.z > 0.0)
    {
        uint count = prismBuffer(fogTailBuffers, lights.x).data[2].w;
        uint first = prismBuffer(fogTailBuffers, lights.x).data[3].x;
        for (uint slot = 0u; slot < count; ++slot)
        {
            uint base = first + prismBuffer(fogTailBuffers, lights.x).data[4u + slot].x * 6u;
            vec3 toward = -uintBitsToFloat(prismBuffer(fogTailBuffers, lights.x).data[base + 1u].xyz);
            vec3 intensity = uintBitsToFloat(prismBuffer(fogTailBuffers, lights.x).data[base + 2u].xyz);
            float transmitted = exp(-heightOpticalDepth(profile.xyz, origin.y, toward.y, reach));
            float phase = fogTailPhase(dot(ray, toward), profile.w);
            incoming += intensity * (transmitted * phase + (1.0 - transmitted) * ambient.z / 12.56637061436) * ambient.z;
        }
    }
    if (dot(extraRadiance, vec3(1.0)) > 0.0)
        incoming += extraRadiance * fogTailPhase(dot(ray, normalize(extra.xyz)), profile.w);
    return vec4(medium.rgb + medium.a * (1.0 - segment) * incoming, medium.a * segment);
}
