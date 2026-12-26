#if defined(PASS_TRANSPARENT) && defined(prismTexture3D) && !(defined(MATERIAL_TRANSMISSION) && !defined(ALPHA_BLEND))
#define FORWARD_FOG
// Returns `color`, the radiance a transparent surface at `position` sends toward the camera, seen
// through the volumetric fog in front of it: dimmed by the medium's transmittance, with the light
// the medium scatters added. The opaque scene behind already holds its own fog. A surface that
// only transmits shows that fogged scene through it, and keeps its color.
vec3 fogSurface(vec3 color, vec3 position)
{
    float near   = fogView.w;
    float far    = uintBitsToFloat(fogVolume.w);
    float slices = float(fogVolume.z);
    float depth  = dot(position - cameraPosition.xyz, fogView.xyz);
    float s      = min(slices * log(max(depth, near) / near) / log(far / near), slices);
    vec2  uv     = gl_FragCoord.xy / viewport.xy;
    vec4  medium = textureLod(prismTexture3D(fogVolume.x, fogVolume.y), vec3(uv, (max(s, 1.0) - 0.5) / slices), 0.0);
    if (s < 1.0)
        medium = mix(vec4(0.0, 0.0, 0.0, 1.0), medium, s);
    medium.rgb *= 256.0;
    if (prismFrame.fogExtra.w > far && depth > far)
    {
        vec3 delta = cameraLens.y == 0.0 ? position - cameraPosition.xyz : fogView.xyz * depth;
        float start = far / depth;
        medium = extendFog(medium, position - delta * (1.0 - start), normalize(delta), length(delta) * (1.0 - start), far,
                           prismFrame.fogProfile, prismFrame.fogExtra, prismFrame.fogRadiance.xyz,
                           prismFrame.fogAmbient, prismFrame.fogLights, fogVolume.y);
    }
    return color * medium.a + medium.rgb;
}
#endif
