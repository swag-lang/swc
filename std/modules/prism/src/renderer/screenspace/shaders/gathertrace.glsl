// Trace the local part of a diffuse ray against this frame's G-buffer. A miss,
// an uncertain crossing or an unsupported material leaves the entire ray to
// the scene tracer. Both paths light the hit with the same world-space probes.
bool gatherScreenTrace(ScreenView view, vec3 origin, vec3 direction, out TraceSurface surface, out float distance)
{
    if (passExtra.x == 0u)
        return false;

    vec4 start = view.viewProjection * vec4(origin, 1.0);
    vec4 delta = view.viewProjection * vec4(direction, 0.0);
    float pixel = 2.0 * start.w / (abs(view.projection.y) * view.viewport.y);
    float previous = 0.0;
    float travel = 3.0 * pixel;
    for (int i = 0; i < 6; ++i)
    {
        vec4 clip = start + travel * delta;
        if (clip.w <= 0.0 || any(greaterThanEqual(abs(clip.xyz), vec3(clip.w))))
            return false;

        vec3 projected = clip.xyz / clip.w * 0.5 + 0.5;
        ivec2 p = min(ivec2(projected.xy * view.viewport.xy), ivec2(view.viewport.xy) - 1);
        float depth = fetchTexel(passTables.y, p, 0).x;
        if (projected.z < depth)
        {
            previous = travel;
            travel *= 2.0;
            continue;
        }

        // A foreground silhouette can also cross the depth ray. Intersect the
        // sampled plane, then check the depth and normal at that intersection.
        // Require an open interval before the hit to avoid the receiver itself.
        if (previous == 0.0)
            return false;
        vec3 normal = readGBuffer(passTables.z, p).normal;
        float facing = dot(normal, -direction);
        if (facing < 0.2)
            return false;
        vec3 point = worldPosition(view, texelCenter(p, view.viewport.xy), depth);
        distance = dot(origin - point, normal) / facing;
        if (!(distance >= previous && distance <= travel))
            return false;

        vec3 position = origin + distance * direction;
        vec3 hit = projectWorld(view, position);
        if (any(lessThanEqual(hit, vec3(0.0))) || any(greaterThanEqual(hit, vec3(1.0))))
            return false;
        ivec2 q = min(ivec2(hit.xy * view.viewport.xy), ivec2(view.viewport.xy) - 1);
        float d = fetchTexel(passTables.y, q, 0).x;
        if (d >= 1.0 || abs(linearDepth(view, d) - linearDepth(view, hit.z)) > 1.5 * pixel)
            return false;
        GBufferSample material = readGBuffer(passTables.z, q);
        if (dot(material.normal, normal) < 0.95 || dot(material.normal, -direction) < 0.2)
            return false;

        // Alpha excludes unlit and emissive materials. The stored reflectance
        // already includes the diffuse fraction, so apply it only once.
        vec4 reflectance = fetchTexel(passExtra.x, q, 0);
        // The compact albedo omits transmission from the far side.
        // Leave those hits to the scene tracer and its full material.
        if (reflectance.a < 253.5 / 255.0)
            return false;
        surface.position = position;
        surface.normal = material.normal;
        surface.geometric = normal;
        surface.front = true;
        surface.material = TraceNone;
        surface.baseColor = reflectance.rgb;
        surface.metallic = 0.0;
        surface.roughness = material.roughness;
        surface.specular = 0.0;
        surface.emission = vec3(0.0);
        surface.unlit = false;
        surface.diffuseTransmission = vec4(0.0);
        return true;
    }
    return false;
}
