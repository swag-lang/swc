// Reflected samples use the low 24 bits for three five-bit radiance mantissas, a shared
// exponent and four bits of emissive coverage. The high byte still holds visibility or count.
uint packTransparentEmission(vec4 emission)
{
    float peak = max(emission.x, max(emission.y, emission.z));
    float exponent = clamp(ceil(log2(max(peak, exp2(-15.0)))), -15.0, 16.0);
    uvec3 mantissa = uvec3(round(clamp(emission.rgb * exp2(-exponent), 0.0, 1.0) * 31.0));
    uint coverage = uint(round(clamp(emission.w, 0.0, 1.0) * 15.0));
    // The exponent has no effect when all three mantissas round to zero.
    if (all(equal(mantissa, uvec3(0u))))
        return coverage << 20u;
    return mantissa.x | (mantissa.y << 5u) | (mantissa.z << 10u) |
           (uint(exponent + 15.0) << 15u) | (coverage << 20u);
}

vec4 unpackTransparentEmission(uint packed)
{
    float coverage = float((packed >> 20u) & 15u) / 15.0;
    if ((packed & 0x7fffu) == 0u)
        return vec4(0.0, 0.0, 0.0, coverage);

    vec3 mantissa = vec3(uvec3(packed, packed >> 5u, packed >> 10u) & 31u);
    float exponent = float((packed >> 15u) & 31u) - 15.0;
    return vec4(mantissa * (exp2(exponent) / 31.0), coverage);
}
