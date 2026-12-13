// Draws the environment where no surface covers the scene color: the mirror level of the
// prefiltered specular cube, seen through each pixel, pre-exposed. Inserted after the prelude and
// the image-based lighting chunk.

out vec4 fragment;

layout(std140) uniform SolarDisk
{
    vec4 environmentSun;
    vec4 environmentSunDisk;
};

void main()
{
    vec2 ndc       = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    vec4 far       = inverseViewProjection * vec4(ndc, 1.0, 1.0);
    // A direction in homogeneous coordinates stays finite even when far.w rounds to zero.
    vec3 direction = normalize(far.xyz - cameraPosition.xyz * far.w);
    vec3 radiance  = textureLod(environmentSpecularMap, iblEnvironmentDirection(direction), 0.0).rgb;
    float solarEdge = max(fwidth(dot(direction, environmentSun.xyz)) * 0.5, 1e-7);
    radiance += solarDiskRadiance(direction, environmentSun, environmentSunDisk.rgb, solarEdge);
    fragment = vec4(min(radiance * environmentParams.x * exposure.x, vec3(65504.0)), 1.0);
}
