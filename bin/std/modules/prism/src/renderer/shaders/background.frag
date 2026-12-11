// Draws the environment where no surface covers the scene color: the mirror level of the
// prefiltered specular cube, seen through each pixel, pre-exposed. Inserted after the prelude and
// the image-based lighting chunk.

out vec4 fragment;

void main()
{
    vec2 ndc       = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    vec4 far       = inverseViewProjection * vec4(ndc, 1.0, 1.0);
    vec3 direction = normalize(far.xyz / far.w - cameraPosition.xyz);
    vec3 radiance  = textureLod(environmentSpecularMap, iblEnvironmentDirection(direction), 0.0).rgb * environmentParams.x;
    fragment = vec4(radiance * exposure.x, 1.0);
}
