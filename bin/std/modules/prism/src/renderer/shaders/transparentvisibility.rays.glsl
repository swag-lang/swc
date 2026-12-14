// Integrate a few partial hits exactly. For deeper stacks, one uniform threshold gives
// the same stochastic visibility as independent alpha tests, independent of visit order.
// The exact prefix can postpone a stochastic termination by at most four partial hits.
float traceTransparentVisibility(vec3 origin, vec3 direction, float reach, float threshold)
{
    const uint exactHits = 4u;
    rayQueryEXT query;
    uint rayFlags = gl_RayFlagsTerminateOnFirstHitEXT;
    if (traceGuard.w > 0.0)
        rayFlags |= gl_RayFlagsNoOpaqueEXT;

    rayQueryInitializeEXT(query, traceStructures[traceFrame.structures.x], rayFlags, 3u,
                          origin, min(reach, 1e-6), direction, reach);
    float visibility = 1.0;
    uint partialHits = 0u;
    while (rayQueryProceedEXT(query))
    {
        if (traceCandidateGuarded(query, direction))
            continue;

        uint instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
        uint primitiveIndex = floatBitsToUint(traceInstance(instance * 7u + 6u)).x;
        uvec4 primitive = tracePrimitive(primitiveIndex);
        uint flags = traceMaterialFlags(primitive.z);
        if ((flags & TraceMaterialAlpha) == 0u)
        {
            rayQueryConfirmIntersectionEXT(query);
            continue;
        }

        uint triangle = primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false));
        uvec3 tri = traceTriangleRecord(triangle).xyz;
        vec2 w = rayQueryGetIntersectionBarycentricsEXT(query, false);
        vec2 uv = traceVertexUv(tri.x) * (1.0 - w.x - w.y) + traceVertexUv(tri.y) * w.x + traceVertexUv(tri.z) * w.y;
        vec2 coverage = traceAlphaCoverage(primitive.z, flags, uv);
        if ((flags & TraceMaterialMasked) != 0u)
        {
            if (coverage.x >= coverage.y)
                rayQueryConfirmIntersectionEXT(query);
            continue;
        }

        if (coverage.x >= 1.0)
        {
            rayQueryConfirmIntersectionEXT(query);
            continue;
        }
        if (coverage.x <= 0.0)
            continue;

        visibility *= 1.0 - coverage.x;
        ++partialHits;
        if (partialHits > exactHits && visibility <= threshold)
        {
            rayQueryTerminateEXT(query);
            return 0.0;
        }
    }

    if (rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionNoneEXT)
        return 0.0;
    return partialHits <= exactHits ? visibility : 1.0;
}
