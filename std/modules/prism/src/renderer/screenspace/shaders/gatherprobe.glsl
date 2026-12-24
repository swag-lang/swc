// The directional atlas has one column per adaptive probe. Rows hold
// position and sample count, normal and DDGI luminance, receiver data,
// hit distances, then eight sectors of the cosine hemisphere.
ivec2 atlasCell(ivec2 tile, uint slot)
{
    return tile * ivec2(4, 13) + ivec2(int(slot), 0);
}

// Use the same receiver test for adaptive placement and reconstruction.
float planeSupport(vec3 position, vec3 normal, vec3 sourcePosition, vec3 sourceNormal, float footprint)
{
    vec3 offset = position - sourcePosition;
    float separation = max(abs(dot(normal, offset)), abs(dot(sourceNormal, offset)));
    return smoothstep(0.75, 0.99, dot(normal, sourceNormal)) *
           (1.0 - smoothstep(0.25, 2.0, separation / footprint));
}

// Adjacent receivers may be on the same plane but see opposite sides
// of a nearby blocker. Zero distance denotes a ray escaping to the sky.
float sectorSupport(vec3 direction, vec3 delta, float hit, float otherHit)
{
    if (hit == 0.0 && otherHit == 0.0)
        return 1.0;

    // Project the neighbor's hit into this receiver's cone. Bound its
    // distance by the nearer hit so distant light cannot erase contact.
    float reach = hit == 0.0 || otherHit == 0.0 ? max(hit, otherHit) : min(hit, otherHit);
    vec3 toHit = direction * reach + delta;
    float cosine = dot(toHit, direction) * inversesqrt(max(dot(toHit, toHit), 1e-12));
    return smoothstep(0.8660254, 1.0, cosine);
}

// How much of its neighbors a probe that moves on screen shares. The relief of a texture turns the
// normals of two probes of one wall apart: bound the angle under which each sees the other above
// its plane, not their distance to it.
float sharedSupport(vec3 position, vec3 normal, float footprint, float light, vec3 otherPosition, vec4 surface)
{
    if ((abs(normal.z) < 0.999) != (abs(surface.z) < 0.999) ||
        dot(tangentFrame(normal)[0], tangentFrame(surface.xyz)[0]) < 0.5)
        return 0.0;
    vec3 delta = (otherPosition - position) / footprint;
    float reach = length(delta);
    float plane = max(abs(dot(delta, normal)), abs(dot(delta, surface.xyz)));
    float change = abs(light - surface.w) / max(light + surface.w, 1e-4);
    // Give a coplanar probe two tiles away half weight. At one tile
    // the old twelve-pixel radius all but discarded the diagonal rays.
    const float radius = 32.0;
    return smoothstep(0.3, 0.7, dot(normal, surface.xyz)) *
           (1.0 - smoothstep(0.35, 0.7, plane / max(reach, 4.0))) * exp2(-reach * reach / (radius * radius)) *
           (1.0 - smoothstep(0.3, 0.8, change));
}

// Only compare sectors on the same receiver plane and tangent chart.
float probeSupport(vec3 position, vec3 normal, float footprint, float light,
                   vec3 oldPosition, vec4 surface, float radius)
{
    if ((abs(normal.z) < 0.999) != (abs(surface.z) < 0.999))
        return 0.0;
    // With nearly vertical normals the tangent frame can rotate even
    // when the normals agree. Reject sectors that no longer line up.
    if (dot(tangentFrame(normal)[0], tangentFrame(surface.xyz)[0]) < 0.95)
        return 0.0;
    vec3 delta = (oldPosition - position) / footprint;
    float plane = max(abs(dot(delta, normal)), abs(dot(delta, surface.xyz)));
    float change = abs(light - surface.w) / max(light + surface.w, 1e-4);
    return smoothstep(0.95, 0.999, dot(normal, surface.xyz)) *
           (1.0 - smoothstep(0.25, 1.0, plane)) * exp2(-dot(delta, delta) / (radius * radius)) *
           (1.0 - smoothstep(0.05, 0.25, change));
}
