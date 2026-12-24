// Integrate a few partial hits exactly. For deeper stacks, one uniform threshold gives
// the same stochastic visibility as independent alpha tests, independent of visit order.
// The exact prefix can postpone a stochastic termination by at most four partial hits.
float traceTransparentVisibility(vec3 origin, vec3 direction, float reach, float threshold)
{
    const uint exactHits = 4u;
    rayQueryEXT query;
    // The TLAS exposes guarded proxies as candidates. Exact opaque
    // blockers can terminate traversal without entering the shader.
    const uint rayFlags = gl_RayFlagsTerminateOnFirstHitEXT;

    rayQueryInitializeEXT(query, accelerationStructureEXT(traceFrame.topAddress), rayFlags, 3u,
                          origin, min(reach, 1e-6), direction, reach);
    float visibility = 1.0;
    uint partialHits = 0u;
    while (rayQueryProceedEXT(query))
    {
        if (traceCandidateGuarded(query, direction))
            continue;

        uint flags = traceCandidateFlags(query) & (TraceProxyBit - 1u);
        if ((flags & TraceMaterialAlpha) == 0u)
        {
            rayQueryConfirmIntersectionEXT(query);
            continue;
        }

        uint instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
        uint primitiveIndex = floatBitsToUint(traceInstance(instance * 7u + 6u)).x;
        uvec4 primitive = tracePrimitive(primitiveIndex);
        uint triangle = primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false));
        uvec3 tri = traceTriangleRecord(triangle).xyz;
        vec2 w = rayQueryGetIntersectionBarycentricsEXT(query, false);
        vec2 coverage = traceAlphaCoverage(primitive, flags, tri, w);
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
// Select two geometric receivers with one traversal. Coverage still controls whether a
// fragment exists, but partial coverage does not randomly exchange two receiving layers.
bool visibilityReceiverBefore(TraceHit candidate, TraceHit other, uvec4 candidateInfo)
{
    if (other.instance == TraceNone)
        return true;
    if (candidate.t != other.t)
        return candidate.t < other.t;

    uvec4 otherInfo = floatBitsToUint(traceInstance(other.instance * 7u + 6u));
    if (candidateInfo.y != otherInfo.y)
        return candidateInfo.y < otherInfo.y;
    return candidate.triangle < other.triangle;
}

bool sameVisibilityReceiver(TraceHit a, TraceHit b)
{
    return a.instance == b.instance && a.t == b.t;
}

// Returns false when a dense stack needs a single coverage-sampled receiver.
bool traceVisibilityReceivers(vec3 origin, vec3 direction, float farDistance, out TraceHit front,
                             out TraceHit rear, out vec2 opacity)
{
    front = TraceHit(farDistance, TraceNone, 0u, vec2(0.0));
    rear = front;
    opacity = vec2(0.0);
    float thirdDistance = farDistance;
    TraceHit sampled = front;
    bool sampledLit = false;
    rayQueryEXT query;
    rayQueryInitializeEXT(query, accelerationStructureEXT(traceFrame.topAddress), gl_RayFlagsNoneEXT, 3u,
                          origin, 1e-6, direction, front.t);
    while (rayQueryProceedEXT(query))
    {
        float distance = rayQueryGetIntersectionTEXT(query, false);
        // A hit beyond both decisions can bound traversal, including when it is a clear film.
        if (distance > max(thirdDistance, sampled.t))
        {
            rayQueryConfirmIntersectionEXT(query);
            continue;
        }

        uint flags = traceCandidateFlags(query) & (TraceProxyBit - 1u);
        if ((flags & TraceMaterialAlpha) == 0u)
        {
            rayQueryConfirmIntersectionEXT(query);
            continue;
        }

        uint instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
        uvec4 info = floatBitsToUint(traceInstance(instance * 7u + 6u));
        uvec4 primitive = tracePrimitive(info.x);
        uint triangle = primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false));
        vec2 w = rayQueryGetIntersectionBarycentricsEXT(query, false);
        uvec4 tri = traceTriangleRecord(triangle);
        if ((flags & TraceMaterialDoubleSided) == 0u && traceCameraBackFace(query, primitive))
            continue;
        vec2 coverage = traceAlphaCoverage(primitive, flags, tri.xyz, w);
        if ((flags & TraceMaterialMasked) != 0u)
        {
            if (coverage.x >= coverage.y)
                rayQueryConfirmIntersectionEXT(query);
            continue;
        }
        if (coverage.x <= 0.0)
            continue;

        TraceHit hit = TraceHit(distance, instance, triangle, w);
        bool lit = (flags & TraceMaterialUnlit) == 0u;
        if (visibilityReceiverBefore(hit, sampled, info) &&
            !traceBlendRejects(info, coverage.x, origin, direction, tri.w))
        {
            sampled = hit;
            sampledLit = lit;
        }

        if (lit && !sameVisibilityReceiver(hit, front) && !sameVisibilityReceiver(hit, rear))
        {
            if (visibilityReceiverBefore(hit, front, info))
            {
                thirdDistance = rear.t;
                rear = front;
                front = hit;
                opacity = vec2(min(coverage.x, 1.0), opacity.x);
            }
            else if (visibilityReceiverBefore(hit, rear, info))
            {
                thirdDistance = rear.t;
                rear = hit;
                opacity.y = min(coverage.x, 1.0);
            }
            else
                thirdDistance = min(thirdDistance, distance);
        }

        if (coverage.x >= 1.0 || distance == max(thirdDistance, sampled.t))
            rayQueryConfirmIntersectionEXT(query);
    }

    float limit = farDistance;
    if (rayQueryGetIntersectionTypeEXT(query, true) == gl_RayQueryCommittedIntersectionTriangleEXT)
        limit = rayQueryGetIntersectionTEXT(query, true);

    // The first two may account for very little light in a thick stack of faint films.
    // Sample a receiver by coverage there, so layers beyond the exact slots still contribute.
    if (thirdDistance < farDistance && thirdDistance <= limit)
    {
        front = sampled;
        if (!sampledLit || front.t > limit)
            front.instance = TraceNone;
        rear.instance = TraceNone;
        return false;
    }

    if (front.t > limit)
        front.instance = TraceNone;
    if (rear.t > limit)
        rear.instance = TraceNone;
    return true;
}

// Around the mirror direction, the typical reflected GGX footprint grows at twice the
// microfacet slope. Resolve emitters while that footprint fits the near field. Clamp the
// extension to four near-field lengths, even for an ideal mirror.
float reflectedEmitterReach(float nearReach, float roughness)
{
    return nearReach / clamp(2.0 * roughness * roughness, 0.25, 1.0);
}

// Reserve a ray for each substantial contributor. A layer with less than half the other
// layer's weight keeps a proportional share of the second ray across the filter's footprint.
uint frontVisibilitySamples(vec2 opacity, float jitter)
{
    float front = opacity.x;
    float rear = (1.0 - opacity.x) * opacity.y;
    float weakerShare = 2.0 * min(front, rear) / max(front, rear);
    if (jitter < weakerShare)
        return 1u;
    return front > rear ? 2u : 0u;
}
