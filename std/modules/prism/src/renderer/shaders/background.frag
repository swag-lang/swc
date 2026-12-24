// Draws the environment where no surface covers the scene color: the mirror level of the
// prefiltered specular cube, seen through each pixel, pre-exposed. Inserted after the prelude and
// the image-based lighting chunk.

out vec4 fragment;

void main()
{
    vec2 ndc       = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    vec4 far       = inverseViewProjection * vec4(ndc, 1.0, 1.0);
    // A direction in homogeneous coordinates stays finite even when far.w rounds to zero.
    // The parallel rays of an orthographic camera all see the same one.
    vec3 direction = cameraLens.y == 0.0 ? normalize(far.xyz - cameraPosition.xyz * far.w) : -normalize(towardCamera(vec3(0.0)));
    vec3 radiance  = textureLod(environmentSpecularMap, iblEnvironmentDirection(direction), 0.0).rgb;
    fragment = vec4(min(radiance * environmentParams.x * exposure.x, vec3(65504.0)), 1.0);
}
