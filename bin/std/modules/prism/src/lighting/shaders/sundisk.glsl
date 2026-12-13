// Only camera rays see the disk. Surfaces receive its energy from the directional light.
vec3 solarDiskRadiance(vec3 direction, vec4 sun, vec3 radiance, float edge)
{
    float alignment = dot(direction, sun.xyz);
    return radiance * smoothstep(sun.w - edge, sun.w + edge, alignment) * step(0.0, direction.y);
}
