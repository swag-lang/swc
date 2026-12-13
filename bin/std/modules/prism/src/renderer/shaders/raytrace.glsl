// Ray tracing of the scene of a Prism.RayScene in software, and the material and light sampling
// that the path tracer and the emissive lighting pass share. Inserted after the prelude of a
// compute stage that declares the push constants below.
//
// The scene is two levels of bounding volume hierarchies in storage buffers: one per primitive
// over its triangles in object space, built at upload, and one over the instances of the world,
// rebuilt when the world changes. `traceClosest` and `traceAny` walk them with a stack. On a
// device with ray queries, Prism.RayTracingScene builds a bottom level acceleration structure per
// primitive from the same vertices and triangle records, in record order, and a top level whose
// custom indices are the instance records; the frame constants then name its top level, and both
// functions trace it with rayQueryEXT, returning the same hits. Nothing else here changes.
//
// A streamed primitive is traced through a proxy level of detail, whose surface may lie as far
// as its instance's offset (the W of the instance's last texel) from the surface the raster
// frame draws. A ray that leaves a drawn surface sets `traceGuard` to that surface's normal and
// a positive W: a hit closer to the surface's plane than the offset of the instance it hits, on
// a face nearly parallel to it, is the traced stand-in of that surface and is skipped, as a
// caster moves away from the light by the error of its level. Faces across the surface, such as
// a wall standing on a floor, are kept, so that the guard does not open corners to light.

PRISM_PUSH_CONSTANTS
{
    uvec4 sceneTables;     // Primitive nodes, vertices, triangles, primitives.
    uvec4 worldTables;     // Instance nodes, instances, materials, frame constants.
    uvec4 lightTables;     // Emissive triangles, their alias table, punctual lights, environment alias table.
    uvec4 passTables;      // Entries and values of the pass.
    uvec4 passParams;      // Width and height of the frame, frame or sample index, flags.
};

struct TraceFrameData
{
    mat4  inverseViewProjection;
    mat4  viewProjection;
    mat4  previousViewProjection;
    mat4  environmentRotation;     // Turns world directions into environment directions.
    vec4  cameraPosition;          // Exposure scale in W.
    vec4  environment;             // Intensity, then the bits of the cube entry and its sampler entry.
    uvec4 counts;                  // Emissive triangles, punctual lights, environment grid width and height.
    uvec4 structures;              // Top level acceleration structure of the instances, zero for none.
    vec4  sun;
    vec4  sunDisk;
};

PRISM_BUFFER(TraceNodes) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceNodeBuffers);
PRISM_BUFFER(TraceVertices) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceVertexBuffers);
PRISM_BUFFER(TraceTriangles) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(traceTriangleBuffers);
PRISM_BUFFER(TracePrimitives) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(tracePrimitiveBuffers);
PRISM_BUFFER(TraceInstances) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceInstanceBuffers);
PRISM_BUFFER(TraceMaterials) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceMaterialBuffers);
PRISM_BUFFER(TraceFrame) { TraceFrameData frame; } PRISM_BUFFER_INSTANCE(traceFrameBuffers);
PRISM_BUFFER(TraceLights) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceLightBuffers);
PRISM_BUFFER(TraceAlias) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceAliasBuffers);

#define traceBlasNode(i) prismBuffer(traceNodeBuffers, sceneTables.x).data[i]
#define traceVertex(i) prismBuffer(traceVertexBuffers, sceneTables.y).data[i]
#define traceTriangleRecord(i) prismBuffer(traceTriangleBuffers, sceneTables.z).data[i]
#define tracePrimitive(i) prismBuffer(tracePrimitiveBuffers, sceneTables.w).data[i]
#define traceTlasNode(i) prismBuffer(traceNodeBuffers, worldTables.x).data[i]
#define traceInstance(i) prismBuffer(traceInstanceBuffers, worldTables.y).data[i]
#define traceMaterial(i) prismBuffer(traceMaterialBuffers, worldTables.z).data[i]
#define traceFrame prismBuffer(traceFrameBuffers, worldTables.w).frame
#define traceEmissive(i) prismBuffer(traceLightBuffers, lightTables.x).data[i]
#define traceEmissiveAlias(i) prismBuffer(traceAliasBuffers, lightTables.y).data[i]
#define tracePunctualTexel(i) prismBuffer(traceLightBuffers, lightTables.z).data[i]
#define traceEnvironmentAlias(i) prismBuffer(traceAliasBuffers, lightTables.w).data[i]

const float TracePi      = 3.14159265358979;
const uint  TraceNone    = 0xFFFFFFFFu;
const uint  TraceStack   = 40u; // One deferred sibling per level, up to BvhMaxDepth.
const float TraceEpsilon = 1e-4;

// Cosine between a guarded surface and a hit face above which the face may stand in for it.
const float TraceGuardParallel = 0.5;

// The surface a ray leaves when it is drawn by the raster frame: its normal, and W positive.
vec4 traceGuard = vec4(0.0);

// Material flags, in the bits of the W component of the material's third texel.
const uint TraceMaterialUnlit       = 1u;
const uint TraceMaterialDoubleSided = 2u;
const uint TraceMaterialMasked      = 4u;
const uint TraceDiffuseTransmission = 8u;
const uint TraceShadowFilter        = 16u;

struct TraceHit
{
    float t;              // Ray parameter of the hit; the tMax given when nothing was hit.
    uint  instance;       // Instance hit, TraceNone for none.
    uint  triangle;       // Triangle record hit.
    vec2  barycentrics;   // Weights of the second and third vertices.
};

#ifdef PROBE_TRACES
// For a probe shadow ray, retain the closest thin hit while the BVH looks for any opaque
// blocker. Neither the primary ray nor the placement rays use this state.
TraceHit probeShadowSheet;
uint probeSourceSheet = TraceNone;
#endif

// ---- Random numbers -----------------------------------------------------------------------

// PCG hash of Jarzynski and Olano 2020.
uint tracePcg(uint value)
{
    uint state = value * 747796405u + 2891336453u;
    uint word  = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

// A stream of uniform numbers in [0, 1).
struct TraceRandom
{
    uint state;
};

TraceRandom traceRandom(uvec2 pixel, uint frame, uint stream)
{
    TraceRandom result;
    result.state = tracePcg(pixel.x + tracePcg(pixel.y + tracePcg(frame + tracePcg(stream))));
    return result;
}

float traceNext(inout TraceRandom random)
{
    random.state = tracePcg(random.state);
    return float(random.state >> 8u) / 16777216.0;
}

// ---- Geometry -----------------------------------------------------------------------------

// A parallel ray on a slab boundary stays inside it. A large substitute inverse alone
// would give the ray an exit distance of zero, losing hits on the far face of a box.
bool traceBox(vec3 origin, vec3 inverse, bvec3 parallel, vec3 lo, vec3 hi, float tMax)
{
    vec3 a     = (lo - origin) * inverse;
    vec3 b     = (hi - origin) * inverse;
    vec3 near  = min(a, b);
    vec3 far   = max(a, b);
    if (any(parallel))
    {
        bvec3 inside = greaterThanEqual(min(origin - lo, hi - origin), vec3(0.0));
        near = mix(near, vec3(0.0), parallel);
        far  = mix(far, mix(vec3(-1.0), vec3(tMax), inside), parallel);
    }

    float tIn  = max(max(near.x, near.y), max(near.z, 0.0));
    float tOut = min(min(far.x, far.y), min(far.z, tMax));
    // An inverted box is the empty hierarchy of a primitive or world.
    return tIn <= tOut && all(lessThanEqual(lo, hi));
}

// The builder partitions centroids from low to high. Approximate its split axis by the
// longest box axis to visit the likely nearer child first without fetching both children.
uint traceFirstChild(vec3 extent, vec3 direction)
{
    float d = extent.y > extent.x && extent.y >= extent.z ? direction.y :
              extent.z > extent.x && extent.z > extent.y ? direction.z : direction.x;
    return d < 0.0 ? 1u : 0u;
}

// Applies the three rows of an affine transform.
vec3 traceTransformPoint(vec4 r0, vec4 r1, vec4 r2, vec3 p)
{
    return vec3(dot(r0, vec4(p, 1.0)), dot(r1, vec4(p, 1.0)), dot(r2, vec4(p, 1.0)));
}

vec3 traceTransformDirection(vec4 r0, vec4 r1, vec4 r2, vec3 d)
{
    return vec3(dot(r0.xyz, d), dot(r1.xyz, d), dot(r2.xyz, d));
}

// Material record `material`: base color, emission and flags, surface (metallic, roughness, normal
// scale, specular factor), texture entries and sampler entries of the base color,
// metallic-roughness, normal and emissive maps, the alpha cutoff, then the diffuse transmission
// color/factor and the texture and sampler pairs of its factor and its color.
vec4  traceMaterialBase(uint material)     { return traceMaterial(material * 8u); }
vec4  traceMaterialEmission(uint material) { return traceMaterial(material * 8u + 1u); }
vec4  traceMaterialSurface(uint material)  { return traceMaterial(material * 8u + 2u); }
uvec4 traceMaterialTextures(uint material) { return floatBitsToUint(traceMaterial(material * 8u + 3u)); }
uvec4 traceMaterialSamplers(uint material) { return floatBitsToUint(traceMaterial(material * 8u + 4u)); }
uint  traceMaterialFlags(uint material)    { return floatBitsToUint(traceMaterialEmission(material).w); }
float traceMaterialCutoff(uint material)   { return traceMaterial(material * 8u + 5u).x; }

vec4 traceSampleTexture(uint textureEntry, uint samplerEntry, vec2 uv)
{
    return textureLod(prismTexture2D(none, textureEntry, samplerEntry), uv, 0.0);
}

#ifdef PROBE_TRACES
vec4 traceDiffuseTransmission(uint material, vec2 uv)
{
    vec4 value = traceMaterial(material * 8u + 6u);
    uvec4 maps = floatBitsToUint(traceMaterial(material * 8u + 7u));
    if (maps.x != 0u)
        value.a *= traceSampleTexture(maps.x, maps.y, uv).a;
    if (maps.z != 0u)
        value.rgb *= traceSampleTexture(maps.z, maps.w, uv).rgb;
    return clamp(value, 0.0, 1.0);
}
#endif

// Reports whether a masked material lets the ray through at `uv`.
bool traceAlphaRejects(uint material, vec2 uv)
{
    float alpha = traceMaterialBase(material).a;
    uint textureEntry = traceMaterialTextures(material).x;
    if (textureEntry != 0u)
        alpha *= traceSampleTexture(textureEntry, traceMaterialSamplers(material).x, uv).a;
    return alpha < traceMaterialCutoff(material);
}

vec2 traceVertexUv(uint index)
{
    return vec2(traceVertex(index * 3u).w, traceVertex(index * 3u + 1u).w);
}

// Returns how far the traced surface of `instance` may lie from the drawn one, in world units:
// zero for a primitive traced as drawn.
float traceInstanceOffset(uint instance)
{
    return traceInstance(instance * 7u + 6u).z;
}

// Reports whether a guarded ray skips a hit `height` above the plane of the surface it leaves, on
// a face of object normal `objectNormal` of an instance whose inverse rows are `w0` to `w2`, and
// whose offset is `offset`.
bool traceGuardSkips(vec4 w0, vec4 w1, vec4 w2, vec3 objectNormal, float height, float offset)
{
    if (height >= offset)
        return false;
    vec3 normal = normalize(w0.xyz * objectNormal.x + w1.xyz * objectNormal.y + w2.xyz * objectNormal.z);
    return abs(dot(normal, traceGuard.xyz)) > TraceGuardParallel;
}

// Ties follow the original leaf order. A ray endpoint with no hit stays exclusive.
bool traceEarlier(uint instance, uint triangle, TraceHit hit)
{
    return hit.instance != TraceNone && (instance < hit.instance || (instance == hit.instance && triangle < hit.triangle));
}

// Intersects the triangles of the primitive of `instance`, in its object space; returns whether
// it found a hit closer than `hit.t`, which it updates.
bool traceInstanceTriangles(uint instance, vec3 worldOrigin, vec3 worldDirection, bool anyHit, inout TraceHit hit)
{
    uvec4 info = floatBitsToUint(traceInstance(instance * 7u + 6u));
#ifdef PROBE_TRACES
    // The persistent volume uses rigid occluders. The screen-space passes see the animated
    // surface, while tracing its bind geometry here would leave a second, invisible occluder.
    if (info.w != 0u)
        return false;
#endif
    vec4 w0 = traceInstance(instance * 7u + 3u);
    vec4 w1 = traceInstance(instance * 7u + 4u);
    vec4 w2 = traceInstance(instance * 7u + 5u);
    uvec4 primitive = tracePrimitive(info.x);
    vec3 origin     = traceTransformPoint(w0, w1, w2, worldOrigin);
    vec3 direction  = traceTransformDirection(w0, w1, w2, worldDirection);
    bvec3 parallel  = equal(direction, vec3(0.0));
    vec3 inverse    = 1.0 / mix(direction, vec3(1.0), parallel);
    uint flags      = traceMaterialFlags(primitive.z);
    bool masked     = (flags & TraceMaterialMasked) != 0u;
#ifdef PROBE_TRACES
    bool sheet = anyHit && (flags & TraceShadowFilter) != 0u;
    if (sheet && instance == probeSourceSheet)
        return false;
#endif
    float guarded   = traceGuard.w > 0.0 ? uintBitsToFloat(info.z) : 0.0;

    bool found = false;
    uint stack[TraceStack];
    uint top = 0u;
    uint node = primitive.x;
    while (node != TraceNone)
    {
        vec4 lo = traceBlasNode(node * 2u);
        vec4 hi = traceBlasNode(node * 2u + 1u);
        uint first = floatBitsToUint(lo.w);
        uint count = floatBitsToUint(hi.w);
        bool intersects = traceBox(origin, inverse, parallel, lo.xyz, hi.xyz, hit.t);
        if (intersects && count == 0u)
        {
            uint child   = traceFirstChild(hi.xyz - lo.xyz, direction);
            stack[top++] = first + (1u - child);
            node         = first + child;
            continue;
        }

        node = top > 0u ? stack[--top] : TraceNone;
        if (!intersects)
            continue;

        for (uint i = first; i < first + count; i++)
        {
            uvec4 tri = traceTriangleRecord(i);
            vec3 a    = traceVertex(tri.x * 3u).xyz;
            vec3 e1   = traceVertex(tri.y * 3u).xyz - a;
            vec3 e2   = traceVertex(tri.z * 3u).xyz - a;

            // Moller and Trumbore 1997, both faces.
            vec3 p    = cross(direction, e2);
            float det = dot(e1, p);
            if (abs(det) < 1e-12)
                continue;
            float inv = 1.0 / det;
            vec3 s    = origin - a;
            float u   = dot(s, p) * inv;
            if (u < 0.0 || u > 1.0)
                continue;
            vec3 q  = cross(s, e1);
            float v = dot(direction, q) * inv;
            if (v < 0.0 || u + v > 1.0)
                continue;
            float t = dot(e2, q) * inv;
            if (t <= 0.0 || t > hit.t)
                continue;
            if (t == hit.t && !traceEarlier(instance, i, hit))
                continue;

            if (guarded > 0.0 && traceGuardSkips(w0, w1, w2, cross(e1, e2), t * dot(worldDirection, traceGuard.xyz), guarded))
                continue;

            if (masked)
            {
                vec2 uv = traceVertexUv(tri.x) * (1.0 - u - v) + traceVertexUv(tri.y) * u + traceVertexUv(tri.z) * v;
                if (traceAlphaRejects(primitive.z, uv))
                    continue;
            }

#ifdef PROBE_TRACES
            if (sheet)
            {
                if (t < probeShadowSheet.t || (t == probeShadowSheet.t && traceEarlier(instance, i, probeShadowSheet)))
                    probeShadowSheet = TraceHit(t, instance, i, vec2(u, v));
                continue;
            }
#endif
            hit.t            = t;
            hit.instance     = instance;
            hit.triangle     = i;
            hit.barycentrics = vec2(u, v);
            found            = true;
            if (anyHit)
                return true;
        }
    }

    return found;
}

// Walks the instances of the world along the ray from `origin` toward `direction` (not
// necessarily unit) up to the parameter `tMax`.
TraceHit traceScene(vec3 origin, vec3 direction, float tMax, bool anyHit)
{
    TraceHit hit;
    hit.t        = tMax;
    hit.instance = TraceNone;
    hit.triangle = 0u;
    hit.barycentrics = vec2(0.0);

    bvec3 parallel = equal(direction, vec3(0.0));
    vec3 inverse   = 1.0 / mix(direction, vec3(1.0), parallel);
    uint stack[TraceStack];
    uint top = 0u;
    uint node = 0u;
    while (node != TraceNone)
    {
        vec4 lo = traceTlasNode(node * 2u);
        vec4 hi = traceTlasNode(node * 2u + 1u);
        uint first = floatBitsToUint(lo.w);
        uint count = floatBitsToUint(hi.w);
        bool intersects = traceBox(origin, inverse, parallel, lo.xyz, hi.xyz, hit.t);
        if (intersects && count == 0u)
        {
            uint child   = traceFirstChild(hi.xyz - lo.xyz, direction);
            stack[top++] = first + (1u - child);
            node         = first + child;
            continue;
        }

        node = top > 0u ? stack[--top] : TraceNone;
        if (!intersects)
            continue;

        for (uint i = first; i < first + count; i++)
        {
            if (traceInstanceTriangles(i, origin, direction, anyHit, hit) && anyHit)
                return hit;
        }
    }

    return hit;
}

#ifdef PRISM_RAY_QUERY
PRISM_ACCELERATION_STRUCTURES(traceStructures);

// Reports whether the candidate triangle of `query` is masked out at its texture coordinates.
bool traceCandidateRejected(rayQueryEXT query)
{
    uint  instance  = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
    uvec4 info      = floatBitsToUint(traceInstance(instance * 7u + 6u));
    uvec4 primitive = tracePrimitive(info.x);
    // Guarded rays also report opaque triangles. Only masked candidates need UVs.
    if ((traceMaterialFlags(primitive.z) & TraceMaterialMasked) == 0u)
        return false;

    uvec4 tri       = traceTriangleRecord(primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false)));
    vec2  w         = rayQueryGetIntersectionBarycentricsEXT(query, false);
    vec2  uv        = traceVertexUv(tri.x) * (1.0 - w.x - w.y) + traceVertexUv(tri.y) * w.x + traceVertexUv(tri.z) * w.y;
    return traceAlphaRejects(primitive.z, uv);
}

// Reports whether the guard skips the candidate triangle of `query`, traced along `direction`.
bool traceCandidateGuarded(rayQueryEXT query, vec3 direction)
{
    if (traceGuard.w <= 0.0)
        return false;
    uint  instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
    float offset   = traceInstanceOffset(instance);
    if (offset <= 0.0)
        return false;
    uvec4 info = floatBitsToUint(traceInstance(instance * 7u + 6u));
    uvec4 tri  = traceTriangleRecord(tracePrimitive(info.x).y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false)));
    vec3  a    = traceVertex(tri.x * 3u).xyz;
    vec3  e1   = traceVertex(tri.y * 3u).xyz - a;
    vec3  e2   = traceVertex(tri.z * 3u).xyz - a;
    float t    = rayQueryGetIntersectionTEXT(query, false);
    return traceGuardSkips(traceInstance(instance * 7u + 3u), traceInstance(instance * 7u + 4u), traceInstance(instance * 7u + 5u),
                           cross(e1, e2), t * dot(direction, traceGuard.xyz), offset);
}

// Traces the top level of the frame: masked primitives are not opaque, so their candidates are
// tested here; the others are committed by the traversal.
TraceHit traceHardware(vec3 origin, vec3 direction, float tMax, bool anyHit)
{
    TraceHit hit;
    hit.t            = tMax;
    hit.instance     = TraceNone;
    hit.triangle     = 0u;
    hit.barycentrics = vec2(0.0);

    // The software walk takes unnormalized directions with parameters along them; so does this.
    // A guarded ray sees every candidate, opaque or not, to test it against the guard.
    rayQueryEXT query;
    uint flags = anyHit ? gl_RayFlagsTerminateOnFirstHitEXT : gl_RayFlagsNoneEXT;
    if (traceGuard.w > 0.0)
        flags |= gl_RayFlagsNoOpaqueEXT;
    rayQueryInitializeEXT(query, traceStructures[traceFrame.structures.x], flags, 0xFFu, origin, 0.0, direction, tMax);
    while (rayQueryProceedEXT(query))
    {
        if (!traceCandidateRejected(query) && !traceCandidateGuarded(query, direction))
            rayQueryConfirmIntersectionEXT(query);
    }

    if (rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionTriangleEXT)
        return hit;

    uint instance    = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, true));
    uvec4 info       = floatBitsToUint(traceInstance(instance * 7u + 6u));
    hit.t            = rayQueryGetIntersectionTEXT(query, true);
    hit.instance     = instance;
    hit.triangle     = tracePrimitive(info.x).y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, true));
    hit.barycentrics = rayQueryGetIntersectionBarycentricsEXT(query, true);
    return hit;
}
#endif

TraceHit traceClosest(vec3 origin, vec3 direction, float tMax)
{
#ifdef PRISM_RAY_QUERY
    if (traceFrame.structures.x != 0u)
        return traceHardware(origin, direction, tMax, false);
#endif
    return traceScene(origin, direction, tMax, false);
}

// Reports whether anything lies between `origin` and `origin + direction * tMax`.
bool traceAny(vec3 origin, vec3 direction, float tMax)
{
#ifdef PRISM_RAY_QUERY
    if (traceFrame.structures.x != 0u)
        return traceHardware(origin, direction, tMax, true).instance != TraceNone;
#endif
    return traceScene(origin, direction, tMax, true).instance != TraceNone;
}

// ---- Surfaces -----------------------------------------------------------------------------

// A point of a surface, with its material evaluated.
struct TraceSurface
{
    vec3  position;
    vec3  normal;          // Shading normal, on the side the ray came from.
    vec3  geometric;       // Geometric normal, on the side the ray came from.
    bool  front;           // Whether the ray reached the side the authored normals face.
    uint  material;
    uint  light;           // Emissive triangle record of the triangle, TraceNone for none.
    vec3  baseColor;
    float metallic;
    float roughness;
    float specular;        // KHR_materials_specular factor.
    vec3  emission;        // Emitted radiance toward the ray, zero from the back of a one-sided surface.
    bool  unlit;
#ifdef PROBE_TRACES
    vec4 diffuseTransmission;
    bool backface;         // Back of a one-sided surface, rejected by the probes.
#endif
};

TraceSurface traceSurface(TraceHit hit, vec3 rayDirection, bool placement)
{
    TraceSurface s;
    vec4 o0 = traceInstance(hit.instance * 7u);
    vec4 o1 = traceInstance(hit.instance * 7u + 1u);
    vec4 o2 = traceInstance(hit.instance * 7u + 2u);
    vec4 w0 = traceInstance(hit.instance * 7u + 3u);
    vec4 w1 = traceInstance(hit.instance * 7u + 4u);
    vec4 w2 = traceInstance(hit.instance * 7u + 5u);
    uvec4 info = floatBitsToUint(traceInstance(hit.instance * 7u + 6u));
    uvec4 tri  = traceTriangleRecord(hit.triangle);
    s.material = tracePrimitive(info.x).z;
    s.light    = info.y == TraceNone ? TraceNone : info.y + tri.w;

    vec3 weights = vec3(1.0 - hit.barycentrics.x - hit.barycentrics.y, hit.barycentrics);
    vec4 a0 = traceVertex(tri.x * 3u), a1 = traceVertex(tri.x * 3u + 1u);
    vec4 b0 = traceVertex(tri.y * 3u), b1 = traceVertex(tri.y * 3u + 1u);
    vec4 c0 = traceVertex(tri.z * 3u), c1 = traceVertex(tri.z * 3u + 1u);
    vec3 objectPosition = a0.xyz * weights.x + b0.xyz * weights.y + c0.xyz * weights.z;
    vec3 objectNormal   = a1.xyz * weights.x + b1.xyz * weights.y + c1.xyz * weights.z;

    s.position = traceTransformPoint(o0, o1, o2, objectPosition);

    // Normals go to the world through the transpose of the inverse transform.
    vec3 normal  = normalize(w0.xyz * objectNormal.x + w1.xyz * objectNormal.y + w2.xyz * objectNormal.z);
    vec3 pa      = traceTransformPoint(o0, o1, o2, a0.xyz);
    vec3 geometric = normalize(cross(traceTransformPoint(o0, o1, o2, b0.xyz) - pa, traceTransformPoint(o0, o1, o2, c0.xyz) - pa));
    if (dot(geometric, normal) < 0.0)
        geometric = -geometric;

    s.front = dot(geometric, rayDirection) < 0.0;
    vec4 emission = traceMaterialEmission(s.material);
    uint flags = floatBitsToUint(emission.w);
#ifdef PROBE_TRACES
    // Fixed placement rays and rejected back faces only report signed geometric distance.
    s.backface = !s.front && (flags & TraceMaterialDoubleSided) == 0u;
    if (placement || s.backface)
        return s;
#endif
    vec4 a2 = traceVertex(tri.x * 3u + 2u), b2 = traceVertex(tri.y * 3u + 2u), c2 = traceVertex(tri.z * 3u + 2u);
    vec2 uv             = vec2(a0.w, a1.w) * weights.x + vec2(b0.w, b1.w) * weights.y + vec2(c0.w, c1.w) * weights.z;
    vec4 objectTangent  = a2 * weights.x + b2 * weights.y + c2 * weights.z;
    vec4  base      = traceMaterialBase(s.material);
    vec4  surface   = traceMaterialSurface(s.material);
    uvec4 textures  = traceMaterialTextures(s.material);
    uvec4 samplers  = traceMaterialSamplers(s.material);

    if (textures.x != 0u)
        base *= traceSampleTexture(textures.x, samplers.x, uv);
#ifdef PROBE_TRACES
    s.diffuseTransmission = (flags & TraceDiffuseTransmission) != 0u ? traceDiffuseTransmission(s.material, uv) : vec4(0.0);
#endif
    s.baseColor = base.rgb;
    s.metallic  = surface.x;
    s.roughness = surface.y;
    s.specular  = surface.w;
    if (textures.y != 0u)
    {
        vec4 mr = traceSampleTexture(textures.y, samplers.y, uv);
        s.roughness *= mr.g;
        s.metallic  *= mr.b;
    }

    if (textures.z != 0u && dot(objectTangent.xyz, objectTangent.xyz) > 0.0)
    {
        vec3 tangent   = normalize(traceTransformDirection(o0, o1, o2, objectTangent.xyz));
        tangent        = normalize(tangent - normal * dot(normal, tangent));
        vec3 bitangent = cross(normal, tangent) * (objectTangent.w < 0.0 ? -1.0 : 1.0);
        vec3 mapped    = traceSampleTexture(textures.z, samplers.z, uv).xyz * 2.0 - 1.0;
        mapped.xy     *= surface.z;
        normal         = normalize(tangent * mapped.x + bitangent * mapped.y + normal * mapped.z);
    }

    if (!s.front)
    {
        geometric = -geometric;
        normal    = -normal;
    }

    s.geometric = geometric;
    s.normal    = normal;
    s.unlit     = (flags & TraceMaterialUnlit) != 0u;

    vec3 emitted = emission.rgb;
    if (textures.w != 0u)
        emitted *= traceSampleTexture(textures.w, samplers.w, uv).rgb;
    s.emission = s.front || (flags & TraceMaterialDoubleSided) != 0u ? emitted : vec3(0.0);
    return s;
}

TraceSurface traceSurface(TraceHit hit, vec3 rayDirection)
{
    return traceSurface(hit, rayDirection, false);
}

// ---- Material model -----------------------------------------------------------------------
//
// The glTF metallic-roughness model as the raster passes evaluate it: a Lambertian base weighted
// by one minus the Fresnel term, under a GGX specular lobe with the height-correlated Smith
// visibility and Schlick's Fresnel from F0 = mix(0.04 * specular, base color, metallic).

float traceLuminance(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

float traceAlpha(float roughness) { float r = clamp(roughness, 0.03, 1.0); return r * r; }

vec3 traceFresnel(vec3 f0, float cosine)
{
    return f0 + (1.0 - f0) * pow(1.0 - clamp(cosine, 0.0, 1.0), 5.0);
}

float traceGgx(float alpha, float nh)
{
    float a2 = alpha * alpha;
    // Unit vectors can round above one at a mirror highlight.
    nh = min(nh, 1.0);
    float d  = nh * nh * (a2 - 1.0) + 1.0;
    return a2 / (TracePi * d * d);
}

float traceSmithG1(float alpha, float nv)
{
    float a2 = alpha * alpha;
    return 2.0 * nv / (nv + sqrt(a2 + (1.0 - a2) * nv * nv));
}

float traceVisibility(float alpha, float nl, float nv)
{
    float a2 = alpha * alpha;
    float gv = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float gl = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    float sum = gv + gl;
    return sum > 0.0 ? 0.5 / sum : 0.0;
}

vec3 traceF0(TraceSurface s) { return mix(vec3(0.04 * s.specular), s.baseColor, s.metallic); }

// Returns f(wo, wi) cos(wi) for the unit directions toward the viewer and the light.
vec3 traceEvaluate(TraceSurface s, vec3 wo, vec3 wi)
{
    float nl = dot(s.normal, wi);
    float nv = dot(s.normal, wo);
    if (nl <= 0.0 || nv <= 0.0 || dot(s.geometric, wi) <= 0.0)
        return vec3(0.0);
    vec3 h     = normalize(wo + wi);
    float alpha = traceAlpha(s.roughness);
    vec3 F     = traceFresnel(traceF0(s), dot(wo, h));
    vec3 diffuse  = (1.0 - F) * s.baseColor * (1.0 - s.metallic) / TracePi;
    vec3 specular = F * traceGgx(alpha, max(dot(s.normal, h), 0.0)) * traceVisibility(alpha, nl, nv);
    return (diffuse + specular) * nl;
}

// Probability of sampling the specular lobe rather than the diffuse one.
float traceSpecularChoice(TraceSurface s, vec3 wo)
{
    vec3 F       = traceFresnel(traceF0(s), dot(s.normal, wo));
    float spec   = traceLuminance(F);
    float diff   = traceLuminance((1.0 - F) * s.baseColor * (1.0 - s.metallic));
    if (diff <= 0.0)
        return 1.0;
    return clamp(spec / (spec + diff), 0.1, 0.9);
}

// Returns the solid angle density with which `traceSample` chooses `wi`.
float tracePdf(TraceSurface s, vec3 wo, vec3 wi)
{
    float nl = dot(s.normal, wi);
    float nv = dot(s.normal, wo);
    if (nl <= 0.0 || nv <= 0.0)
        return 0.0;
    vec3 h      = normalize(wo + wi);
    float alpha = traceAlpha(s.roughness);
    float choice = traceSpecularChoice(s, wo);
    float specular = traceSmithG1(alpha, nv) * traceGgx(alpha, max(dot(s.normal, h), 0.0)) / (4.0 * nv);
    return choice * specular + (1.0 - choice) * nl / TracePi;
}

// Builds an orthonormal basis around `n` (Duff et al. 2017).
void traceBasis(vec3 n, out vec3 t, out vec3 b)
{
    float sign = n.z >= 0.0 ? 1.0 : -1.0;
    float a    = -1.0 / (sign + n.z);
    float c    = n.x * n.y * a;
    t = vec3(1.0 + sign * n.x * n.x * a, sign * c, -sign * n.x);
    b = vec3(c, sign + n.y * n.y * a, -n.y);
}

// Samples a direction toward the light: the visible normals of GGX (Heitz 2018) or the cosine.
vec3 traceSample(TraceSurface s, vec3 wo, inout TraceRandom random)
{
    vec3 t, b;
    traceBasis(s.normal, t, b);
    float u1 = traceNext(random);
    float u2 = traceNext(random);
    if (traceNext(random) < traceSpecularChoice(s, wo))
    {
        float alpha = traceAlpha(s.roughness);
        vec3 v  = normalize(vec3(dot(wo, t), dot(wo, b), dot(wo, s.normal)));
        vec3 vh = normalize(vec3(alpha * v.x, alpha * v.y, v.z));
        float lensq = vh.x * vh.x + vh.y * vh.y;
        vec3 t1 = lensq > 0.0 ? vec3(-vh.y, vh.x, 0.0) / sqrt(lensq) : vec3(1.0, 0.0, 0.0);
        vec3 t2 = cross(vh, t1);
        float r   = sqrt(u1);
        float phi = 2.0 * TracePi * u2;
        float p1  = r * cos(phi);
        float p2  = r * sin(phi);
        float sh  = 0.5 * (1.0 + vh.z);
        p2 = (1.0 - sh) * sqrt(max(1.0 - p1 * p1, 0.0)) + sh * p2;
        vec3 nh = p1 * t1 + p2 * t2 + sqrt(max(0.0, 1.0 - p1 * p1 - p2 * p2)) * vh;
        vec3 m  = normalize(vec3(alpha * nh.x, alpha * nh.y, max(nh.z, 0.0)));
        vec3 h  = m.x * t + m.y * b + m.z * s.normal;
        return reflect(-wo, h);
    }

    float r   = sqrt(u1);
    float phi = 2.0 * TracePi * u2;
    vec3 local = vec3(r * cos(phi), r * sin(phi), sqrt(max(0.0, 1.0 - u1)));
    return local.x * t + local.y * b + local.z * s.normal;
}

// ---- Lights -------------------------------------------------------------------------------

float tracePowerHeuristic(float a, float b)
{
    float a2 = a * a;
    return a2 > 0.0 ? a2 / (a2 + b * b) : 0.0;
}

// Chooses an entry of an alias table of `count` entries, stored as (threshold, alias, probability, weight).
uint traceAliasChoose(uint table, uint count, float u, float v)
{
    uint index = min(uint(u * float(count)), count - 1u);
    vec4 entry = prismBuffer(traceAliasBuffers, table).data[index];
    return v < entry.x ? index : floatBitsToUint(entry.y);
}

float traceAliasProbability(uint table, uint index)
{
    return prismBuffer(traceAliasBuffers, table).data[index].z;
}

// A point chosen on a light, with what reaches the shaded point from it.
struct TraceLightSample
{
    vec3  direction;     // Unit direction toward the light.
    float distance;      // Distance to the light, a large value for the environment.
    vec3  radiance;      // Radiance arriving along the direction.
    float pdf;           // Solid angle density of the choice, zero when nothing was chosen.
};

// Emissive triangle `index`: three vertices with the area, then the material and flags, then
// the texture coordinates of its vertices.
vec3 traceEmissiveVertex(uint index, uint corner) { return traceEmissive(index * 5u + corner).xyz; }

// Returns the radiance an emissive triangle sends toward -`direction` at barycentrics `w`.
vec3 traceEmissiveRadiance(uint index, vec3 w)
{
    uint material = floatBitsToUint(traceEmissive(index * 5u + 1u).w);
    vec3 radiance = traceMaterialEmission(material).rgb;
    uint emissiveTexture = traceMaterialTextures(material).w;
    if (emissiveTexture != 0u)
    {
        vec4 uv01 = traceEmissive(index * 5u + 3u);
        vec2 uv2  = traceEmissive(index * 5u + 4u).xy;
        radiance *= traceSampleTexture(emissiveTexture, traceMaterialSamplers(material).w, uv01.xy * w.x + uv01.zw * w.y + uv2 * w.z).rgb;
    }

    return radiance;
}

// Solid angle density of reaching emissive triangle `index` at distance `distance`, seen under
// the cosine `cosine` of its normal, by light sampling.
float traceEmissivePdf(uint index, float distance, float cosine)
{
    float area = traceEmissive(index * 5u).w;
    return cosine > 0.0 && area > 0.0 ? traceAliasProbability(lightTables.y, index) / area * distance * distance / cosine : 0.0;
}

// Samples a point on an emissive triangle by power, then uniformly in area.
uint traceChooseEmissive(inout TraceRandom random, out vec3 weights)
{
    uint count = traceFrame.counts.x;
    float u0 = traceNext(random), u1 = traceNext(random), u2 = traceNext(random), u3 = traceNext(random);
    weights = vec3(0.0);
    if (count == 0u)
        return TraceNone;

    float r = sqrt(u2);
    weights = vec3(1.0 - r, r * (1.0 - u3), r * u3);
    return traceAliasChoose(lightTables.y, count, u0, u1);
}

// The path tracer needs a solid angle density. ReSTIR stays in area measure.
TraceLightSample traceSampleEmissive(vec3 position, inout TraceRandom random)
{
    TraceLightSample result;
    result.pdf = 0.0;
    vec3 weights;
    uint chosen = traceChooseEmissive(random, weights);
    if (chosen == TraceNone)
        return result;

    vec3 a  = traceEmissiveVertex(chosen, 0u);
    vec3 b  = traceEmissiveVertex(chosen, 1u);
    vec3 c  = traceEmissiveVertex(chosen, 2u);
    vec3 p  = a * weights.x + b * weights.y + c * weights.z;
    vec3 n  = normalize(cross(b - a, c - a));
    vec3 toLight = p - position;
    float distance = length(toLight);
    result.direction = toLight / max(distance, 1e-8);
    result.distance  = distance;
    float cosine = dot(n, -result.direction);
    uint flags   = floatBitsToUint(traceEmissive(chosen * 5u + 2u).w);
    if ((flags & TraceMaterialDoubleSided) != 0u)
        cosine = abs(cosine);
    result.pdf      = traceEmissivePdf(chosen, distance, cosine);
    result.radiance = result.pdf > 0.0 ? traceEmissiveRadiance(chosen, weights) : vec3(0.0);
    return result;
}

// Environment ---------------------------------------------------------------------------------

vec3 traceEnvironmentRadiance(vec3 direction)
{
    vec4 environment = traceFrame.environment;
    uint cube        = floatBitsToUint(environment.y);
    if (cube == 0u || environment.x == 0.0)
        return vec3(0.0);
    vec3 d = (traceFrame.environmentRotation * vec4(direction, 0.0)).xyz;
    return textureLod(prismTextureCube(none, cube, floatBitsToUint(environment.z)), d, 0.0).rgb * environment.x;
}

// Density of choosing `direction` by environment sampling: the cell's probability over its solid angle.
float traceEnvironmentPdf(vec3 direction)
{
    uint width  = traceFrame.counts.z;
    uint height = traceFrame.counts.w;
    if (width == 0u || floatBitsToUint(traceFrame.environment.y) == 0u)
        return 0.0;
    vec3 d      = normalize((traceFrame.environmentRotation * vec4(direction, 0.0)).xyz);
    float u     = 0.5 + atan(d.z, d.x) / (2.0 * TracePi);
    float theta = acos(clamp(d.y, -1.0, 1.0));
    uint column = min(uint(u * float(width)), width - 1u);
    uint row    = min(uint(theta / TracePi * float(height)), height - 1u);
    float sine  = max(sin(theta), 1e-6);
    float cell  = (2.0 * TracePi / float(width)) * (TracePi / float(height));
    return traceAliasProbability(lightTables.w, row * width + column) / (cell * sine);
}

TraceLightSample traceSampleEnvironment(inout TraceRandom random)
{
    TraceLightSample result;
    result.pdf = 0.0;
    uint width  = traceFrame.counts.z;
    uint height = traceFrame.counts.w;
    float u0 = traceNext(random), u1 = traceNext(random), u2 = traceNext(random), u3 = traceNext(random);
    if (width == 0u || floatBitsToUint(traceFrame.environment.y) == 0u)
        return result;

    uint cell   = traceAliasChoose(lightTables.w, width * height, u0, u1);
    float u     = (float(cell % width) + u2) / float(width);
    float theta = (float(cell / width) + u3) / float(height) * TracePi;
    float phi   = (u - 0.5) * 2.0 * TracePi;
    vec3 local  = vec3(sin(theta) * cos(phi), cos(theta), sin(theta) * sin(phi));

    // The rotation is orthonormal: its transpose turns environment directions back to the world.
    result.direction = normalize((transpose(traceFrame.environmentRotation) * vec4(local, 0.0)).xyz);
    result.distance  = 1e30;
    result.radiance  = traceEnvironmentRadiance(result.direction);
    result.pdf       = traceEnvironmentPdf(result.direction);
    return result;
}

// Punctual lights --------------------------------------------------------------------------------

const uint TraceLightDirectional = 0u;
const uint TraceLightPoint       = 1u;
const uint TraceLightSpot        = 2u;

// Returns the irradiance-scaled radiance from punctual light `index` toward `position`, with its
// direction and distance, after KHR_lights_punctual.
TraceLightSample tracePunctual(uint index, vec3 position)
{
    vec4 p0 = tracePunctualTexel(index * 4u);
    vec4 p1 = tracePunctualTexel(index * 4u + 1u);
    vec4 p2 = tracePunctualTexel(index * 4u + 2u);
    vec4 p3 = tracePunctualTexel(index * 4u + 3u);
    uint kind = floatBitsToUint(p1.w);
    TraceLightSample result;
    result.pdf = 1.0;
    if (kind == TraceLightDirectional)
    {
        result.direction = -p1.xyz;
        result.distance  = 1e30;
        result.radiance  = p2.rgb;
        return result;
    }

    vec3 toLight      = p0.xyz - position;
    float distance    = max(length(toLight), 1e-6);
    result.direction  = toLight / distance;
    result.distance   = distance;
    float attenuation = 1.0 / (distance * distance);
    if (p0.w > 0.0)
        attenuation *= clamp(1.0 - pow(distance / p0.w, 4.0), 0.0, 1.0);
    if (kind == TraceLightSpot)
    {
        float cone = clamp(dot(p1.xyz, -result.direction) * p3.x + p3.y, 0.0, 1.0);
        attenuation *= cone * cone;
    }

    result.radiance = p2.rgb * attenuation;
    return result;
}

// Returns the point `distance` along the direction, pushed off the surface.
vec3 traceOffset(vec3 position, vec3 geometric, vec3 direction)
{
    return position + geometric * (dot(geometric, direction) >= 0.0 ? TraceEpsilon : -TraceEpsilon) * max(1.0, length(position));
}

// Returns the primary ray through the center of `pixel` plus `jitter`, from the camera.
void traceCameraRay(vec2 pixel, out vec3 origin, out vec3 direction)
{
    vec2 ndc  = pixel / vec2(passParams.xy) * 2.0 - 1.0;
    vec4 near = traceFrame.inverseViewProjection * vec4(ndc, -1.0, 1.0);
    vec4 far  = traceFrame.inverseViewProjection * vec4(ndc, 1.0, 1.0);
    origin    = near.xyz / near.w;
    direction = normalize(far.xyz / far.w - origin);
}
