layout(early_fragment_tests) in;
layout(location = 0) in vec3 particlePlace;
layout(location = 1) in vec2 particleCorner;
layout(location = 2) in vec4 particleColor;
layout(location = 3) flat in vec3 particleEffect;
layout(location = 0) out vec4 particleOutput;
#ifdef PASS_ALPHA_CAPTURE
layout(location = 1) out float particleOpticalDepth;
#endif

bool particleInLayer(ivec2 pixel)
{
    if (transmissionDepth.z == 0u)
        return true;
    float nearest = texelFetch(prismTexture2D(none, transmissionDepth.z, transmissionDepth.y), pixel, 0).x;
    bool behind = nearest < 1.0 && gl_FragCoord.z >= nearest;
    uint clip = transmissionDepth.w;
    if (clip == 0u || !behind)
        return (clip == 0u) != behind;
    float rear = transparentLayers.y != 0u
        ? texelFetch(prismTexture2D(none, transparentLayers.y, transmissionDepth.y), pixel, 0).x : 1.0;
    return (rear < 1.0 && gl_FragCoord.z < rear) == (clip == 4u);
}

float particleSoftFade(ivec2 pixel)
{
    if (prismPush.materialIndex == 0u || particleEffect.y <= 0.0)
        return 1.0;
    float z = texelFetch(prismTexture2D(none, prismPush.materialIndex, transmissionDepth.y), pixel, 0).x;
    if (z >= 1.0)
        return 1.0;
    float gap = cameraLens.y != 0.0 ? (z - gl_FragCoord.z) * cameraLens.y
        : 1.0 / (inverseViewProjection[2].w * (z * 2.0 - 1.0) + inverseViewProjection[3].w) - fragmentDepth;
    return clamp(gap / particleEffect.y, 0.0, 1.0);
}

vec3 particleLighting(vec3 normal, mat2x3 footprint)
{
    if (exposure.y > 0.0)
        return vec3(1);
    vec3 ambient = iblDiffuseLight(normal);
    if (prismPush.probeVolumeIndex != 0u)
    {
        vec4 probe = sampleProbeIrradiance(particlePlace, normal);
        ambient = mix(ambient, probe.rgb / 3.14159265, probe.a);
    }

    vec3 incident = lightColor.rgb * max(dot(normal, lightDirection.xyz), 0.0);
    if (prismPush.lightDataIndex != 0u)
    {
        LightList list = lightList(particlePlace, gl_FragCoord.xy);
        uint count = list.directional + min(list.count, 8u);
        for (uint i = 0u; i < count; ++i)
        {
            SceneLight light = lightListLight(list, i);
            vec3 toward = lightPointToLight(light, particlePlace);
            float cosine = clamp(dot(normal, toward) * inversesqrt(max(dot(toward, toward), 1e-8)), 0.0, 1.0);
            if (cosine > 0.0)
            {
                vec3 visible = lightVisibility(i < list.directional, light, particlePlace, normal, footprint, list.viewDepth);
                incident += lightCenterIntensity(light, toward) * visible * cosine;
            }
        }
    }

    return ambient + incident / 3.14159265;
}

void main()
{
    mat2x3 footprint = mat2x3(dFdx(particlePlace), dFdy(particlePlace));
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    if (!particleInLayer(pixel))
        discard;
    float radius = particleEffect.z > 0.5 ? particleCorner.x * particleCorner.x : dot(particleCorner, particleCorner);
    float coverage = max(1.0 - radius, 0.0);
    float alpha = particleColor.a * coverage * coverage * particleSoftFade(pixel);
    if (alpha <= 0.0)
        discard;

    vec3 normal = normalize(towardCamera(particlePlace));
    vec3 light = particleColor.rgb * (particleLighting(normal, footprint) + particleEffect.x);
#ifdef FORWARD_FOG
    if (fogView.w > 0.0)
        light = fogSurface(light, particlePlace);
#endif
    light *= exposure.x;
#ifdef PASS_ALPHA_CAPTURE
    uint64_t key = captureAlphaLayer(uint(pixel.y) * uint(viewport.x) + uint(pixel.x), packAlphaLayer(vec4(light, alpha)));
    if (key == EmptyAlphaLayer)
        discard;
    vec4 tail = unpackAlphaLayer(key);
    float proximity = 1.0 - float(key >> 40ul) / 16777214.0;
    float weight = clamp(8.0 * proximity * proximity * proximity, 0.05, 8.0) / 1024.0;
    particleOutput = vec4(tail.rgb, 1.0) * (tail.a * weight);
    particleOpticalDepth = -log(max(1.0 - tail.a, 1e-6));
#else
    particleOutput = vec4(min(light * alpha, vec3(65504.0)), alpha);
#endif
}
