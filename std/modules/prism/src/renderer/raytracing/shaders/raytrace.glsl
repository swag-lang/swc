// Ray traversal, material evaluation and light sampling for the traced lighting passes. The
// compute shaders include this library after their prelude and share the push constants below.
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
    uvec4 lightTables;     // Emissive triangles, their alias table, punctual lights and vertex page shift.
    uvec4 passTables;      // Entries and values of the pass.
    uvec4 passParams;      // Width and height of the frame, frame or sample index, flags.
#ifdef TRACE_PASS_EXTRA
    uvec4 passExtra;       // Further values of a pass that needs more than the two above.
#endif
#ifdef TRACE_RESTIR_HISTORY
    uvec2 previousSize;    // Dimensions of the previous ReSTIR buffers.
    uint receiverMaterials;
#endif
#ifdef TRACE_PROBE_HISTORY
    uvec4 probeHistory;    // Previous atlas, current atlas, camera cut, flags and DDGI age.
#endif
#ifdef TRACE_GLASS_REFLECTION
    uint glassLightIndex;
    uint glassSampleFrame;
    uint glassViewIndex;
    uint glassMotionOutput;
#endif
};

struct TraceFrameData
{
    mat4  inverseViewProjection;
    mat4  viewProjection;
    mat4  previousViewProjection;
    mat4  environmentRotation;     // Turns world directions into environment directions.
    vec4  cameraPosition;          // Exposure scale in W.
    vec4  environment;             // Intensity, then cube, sampler and BRDF table entries packed as bits.
    uvec4 counts;                  // Emissive triangles, all punctual lights, directional prefix, then the flags below.
    uvec2 topAddress;              // Low and high words of the top-level address, zero for none.
    vec2  jitterStep;              // Change of the sub-pixel offset of the image since the previous frame, in pixels.
    vec4  lens;                    // Near plane and depth range of an orthographic view, zero in perspective.
};

const uint TraceFrameEmittersLit = 2u;     // The emissive pass lights the surfaces of the image.
const uint TraceFrameSparseEmitters = 4u;
const uint TraceFramePanorama = 8u;
const uint TraceFrameMixedEmitters = 16u;

PRISM_BUFFER(TraceNodes) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceNodeBuffers);
PRISM_BUFFER(TraceVertices) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceVertexBuffers);
PRISM_BUFFER(TraceVertexPages) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(traceVertexPageTables);
PRISM_BUFFER(TraceTriangles) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(traceTriangleBuffers);
PRISM_BUFFER(TracePrimitives) { uvec4 data[]; } PRISM_BUFFER_INSTANCE(tracePrimitiveBuffers);
PRISM_BUFFER(TraceInstances) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceInstanceBuffers);
PRISM_BUFFER(TraceMaterials) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceMaterialBuffers);
PRISM_BUFFER(TraceFrame) { TraceFrameData frame; } PRISM_BUFFER_INSTANCE(traceFrameBuffers);
PRISM_BUFFER(TraceLights) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceLightBuffers);
PRISM_BUFFER(TraceAlias) { vec4 data[]; } PRISM_BUFFER_INSTANCE(traceAliasBuffers);

#define traceBlasNode(i) prismBuffer(traceNodeBuffers, sceneTables.x).data[i]
#define traceTriangleRecord(i) prismBuffer(traceTriangleBuffers, sceneTables.z).data[i]
#define tracePrimitive(i) prismBuffer(tracePrimitiveBuffers, sceneTables.w).data[2u * (i)]
#define traceTlasNode(i) prismBuffer(traceNodeBuffers, worldTables.x).data[i]
#define traceInstance(i) prismBuffer(traceInstanceBuffers, worldTables.y).data[i]
#define traceMaterial(i) prismBuffer(traceMaterialBuffers, worldTables.z).data[i]
#define traceFrame prismBuffer(traceFrameBuffers, worldTables.w).frame
#define traceEmissive(i) prismBuffer(traceLightBuffers, lightTables.x).data[i]
#define traceEmissiveAlias(i) prismBuffer(traceAliasBuffers, lightTables.y).data[i]
#define tracePunctualTexel(i) prismBuffer(traceLightBuffers, lightTables.z).data[i]

vec4 traceVertex(uint index)
{
    uint shift = lightTables.w;
    if (shift == 0u)
        return prismBuffer(traceVertexBuffers, sceneTables.y).data[index];

    uint page = index >> shift;
    uint descriptor = prismBuffer(traceVertexPageTables, sceneTables.y).data[page].x;
    return prismBuffer(traceVertexBuffers, descriptor).data[index & ((1u << shift) - 1u)];
}

const float TracePi      = 3.14159265358979;
const uint  TraceNone    = 0xFFFFFFFFu;
const uint  TraceStack   = 40u; // One deferred sibling per level, up to BvhMaxDepth.
const float TraceEpsilon = 1e-4;

// Cosine between a guarded surface and a hit face above which the face may stand in for it.
const float TraceGuardParallel = 0.5;

// The surface a ray leaves when it is drawn by the raster frame: its normal, and W positive.
vec4 traceGuard = vec4(0.0);

// Material flags, in the bits of the W component of the material's third texel.
const uint TraceVisibleEmissionOnly = 131072u;
const uint TraceShadowless          = 262144u;
const uint TraceFrontFaceShadow     = 524288u;
const uint TraceMaterialUnlit       = 1u;
const uint TraceMaterialDoubleSided = 2u;
const uint TraceMaterialMasked      = 4u;
const uint TraceDiffuseTransmission = 8u;
const uint TraceShadowFilter        = 16u;
const uint TraceMaterialBlended     = 32u;
const uint TraceSpecularTransmission = 64u;
// The probes and the final gather see a closed glass as one thin shell, and two panes in a row.
#ifdef PROBE_TRACES
#define TRACE_GLASS_SHELLS
#endif
#ifdef TRACE_GLASS_SHELLS
const uint TraceProbeGlass           = 65536u;
const uint TraceThinGlass            = 128u | TraceProbeGlass;
#else
const uint TraceThinGlass            = 128u;
#endif
const uint TraceTextureMapping      = 256u;
const uint TraceClosedGlass         = 32768u;
const uint TraceMaterialAlpha       = TraceMaterialMasked | TraceMaterialBlended;
const uint TraceLightDeforming      = 0x80000000u;     // In the flags of an emissive triangle alone.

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
uvec2 probeSourceSheet = uvec2(TraceNone);
#endif

#ifdef TRACE_THIN_GLASS
// Keep the nearest clear pane separately from the opaque hit.
bool traceThroughGlass = false;
TraceHit traceGlassSheet;
#if defined(TRACE_GLASS_REFLECTION) || defined(TRACE_GLASS_SHELLS)
TraceHit traceSecondGlassSheet;
#endif
#ifdef TRACE_GLASS_REFLECTION
float traceThirdGlassDistance;
#endif
#endif

#ifdef TRACE_GLASS_REFLECTION
bool traceGlassReceiver = false;
float traceGlassLightTransmittance;

struct TraceGlassFilm
{
    TraceHit hit;
    float opacity;
};

TraceGlassFilm traceGlassFirstFilm;
TraceGlassFilm traceGlassSecondFilm;
TraceHit traceGlassFilmTail;
#endif

// ---- Random numbers -----------------------------------------------------------------------

// PCG RXS-M-XS. Only the linear state transition feeds the next
// draw, so consecutive outputs can be permuted independently.
uint tracePcgStep(uint state)
{
    return state * 747796405u + 2891336453u;
}

uint tracePcgOutput(uint state)
{
    uint word  = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

// PCG hash of Jarzynski and Olano 2020.
uint tracePcg(uint value)
{
    return tracePcgOutput(tracePcgStep(value));
}

float tracePlacementIdentity(uint instance, bool backFace)
{
    uint record = instance * 7u;
    uvec4 info = floatBitsToUint(traceInstance(record + 6u));
    // Coverage identities survive submission order changes. Include the transform so a
    // moving placement cannot accumulate history using camera reprojection alone.
    const uvec4 factors = uvec4(0x9e3779b1u, 0x85ebca77u, 0xc2b2ae3du, 0x27d4eb2fu);
    uint key = tracePcg(info.x ^ tracePcg(info.y));
    for (uint row = 0u; row < 3u; row++)
    {
        uvec4 words = floatBitsToUint(traceInstance(record + row)) * factors;
        key = tracePcg(key ^ tracePcg(words.x + words.y + words.z + words.w));
    }
    // A double-sided placement has independent histories on either side.
    uint side = backFace ? 0x00800000u : 0u;
    float identity = float(max(1u, key & 0x007fffffu) | side);
    return (info.w & 1u) == 0u ? identity : -identity;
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
    random.state = tracePcgStep(random.state);
    return float(tracePcgOutput(random.state) >> 8u) / 16777216.0;
}

// ---- Packed light -------------------------------------------------------------------------

// Packs a light value in 32 bits with a shared exponent, as the RGB9E5 format defines it. `rounding` is
// 0.5 for the nearest value; a random one in [0, 1) keeps the mean of an average that is stored often.
uint tracePackLight(vec3 light, float rounding)
{
    light = clamp(light, vec3(0.0), vec3(65408.0));
    float peak     = max(max(light.r, light.g), max(light.b, 1e-7));
    int   exponent = max(-16, int(floatBitsToUint(peak) >> 23u) - 127) + 16;
    float scale    = uintBitsToFloat(uint(24 - exponent + 127) << 23u);
    if (floor(peak * scale + rounding) >= 512.0)
    {
        scale *= 0.5;
        exponent++;
    }

    uvec3 mantissa = uvec3(light * scale + rounding);
    return mantissa.r | mantissa.g << 9u | mantissa.b << 18u | uint(exponent) << 27u;
}

vec3 traceUnpackLight(uint encoded)
{
    uvec3 mantissa = uvec3(encoded, encoded >> 9u, encoded >> 18u) & 511u;
    return vec3(mantissa) * uintBitsToFloat(((encoded >> 27u) + 127u - 24u) << 23u);
}

// Cosine-weighted hemisphere about `normal`, sampled by a unit interval value and an azimuth.
vec3 traceCosineDirection(vec3 normal, float u, float phi)
{
    vec3 up = abs(normal.z) < 0.999 ? vec3(0, 0, 1) : vec3(1, 0, 0);
    vec3 tangent = normalize(cross(up, normal));
    return sqrt(u) * (tangent * cos(phi) + cross(normal, tangent) * sin(phi)) + normal * sqrt(1.0 - u);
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
// metallic-roughness, normal and emissive maps, the alpha cutoff, opacity map and IOR, then
// the diffuse transmission color/factor and the texture and sampler pairs of its factor and color.
const uint TraceMaterialStride = 25u;
const uint TraceMapBaseColor = 0u;
const uint TraceMapMetallicRoughness = 1u;
const uint TraceMapNormal = 2u;
const uint TraceMapEmissive = 3u;
const uint TraceMapOpacity = 4u;
const uint TraceMapDiffuseTransmission = 5u;
const uint TraceMapDiffuseTransmissionColor = 6u;

vec4  traceMaterialBase(uint material)     { return traceMaterial(material * TraceMaterialStride); }
vec4  traceMaterialEmission(uint material) { return traceMaterial(material * TraceMaterialStride + 1u); }
vec4  traceMaterialSurface(uint material)  { return traceMaterial(material * TraceMaterialStride + 2u); }
uvec4 traceMaterialTextures(uint material) { return floatBitsToUint(traceMaterial(material * TraceMaterialStride + 3u)); }
uvec4 traceMaterialSamplers(uint material) { return floatBitsToUint(traceMaterial(material * TraceMaterialStride + 4u)); }
uint  traceMaterialFlags(uint material)    { return floatBitsToUint(traceMaterialEmission(material).w); }
float traceMaterialIor(uint material)      { return traceMaterial(material * TraceMaterialStride + 5u).w; }

vec4 traceSampleTexture(uint textureEntry, uint samplerEntry, vec2 uv)
{
    return textureLod(prismTexture2D(none, textureEntry, samplerEntry), uv, 0.0);
}

// UV0 is in the primary records. Read another coordinate set only
// when both the primitive and the individual map request one.
vec2 traceExtraUv(uint index, uint coord)
{
    vec4 pair = traceVertex(index * 3u + (coord == 3u ? 1u : 0u));
    return coord == 2u ? pair.zw : pair.xy;
}

vec4 traceVertexColor(uvec3 vertices, uint extra, vec3 weights)
{
    if (extra == 0u)
        return vec4(1.0);
    uvec3 at = (vertices + extra) * 3u + 2u;
    return traceVertex(at.x) * weights.x + traceVertex(at.y) * weights.y + traceVertex(at.z) * weights.z;
}

struct TraceCoordinates
{
    uvec3 vertices;
    uint extra;
    vec3 weights;
    vec2 uv;
    float uvArea;
    float footprint;
};

vec2 traceMapCoordinates(TraceCoordinates hit, uint coord, out float uvArea)
{
    uvArea = hit.uvArea;
    if (coord == 0u || hit.extra == 0u)
        return hit.uv;
    uvec3 at = hit.vertices + hit.extra;
    vec2 a = traceExtraUv(at.x, coord);
    vec2 b = traceExtraUv(at.y, coord);
    vec2 c = traceExtraUv(at.z, coord);
    uvArea = hit.footprint * abs(determinant(mat2(b - a, c - a)));
    return a * hit.weights.x + b * hit.weights.y + c * hit.weights.z;
}

vec2 traceMaterialUv(vec2 uv, uint material, uint flags, uint slot)
{
    if ((flags & (TraceTextureMapping << slot)) == 0u)
        return uv;

    uint index = material * TraceMaterialStride + 8u + slot * 2u;
    vec3 u = traceMaterial(index).xyz;
    vec3 v = traceMaterial(index + 1u).xyz;
    vec3 point = vec3(uv, 1.0);
    return vec2(dot(u, point), dot(v, point));
}

vec2 tracePointUv(TraceCoordinates coords, uint material, uint flags, uint slot)
{
    if ((flags & (TraceTextureMapping << slot)) == 0u)
        return coords.uv;
    uint index = material * TraceMaterialStride + 8u + slot * 2u;
    float unused;
    vec2 uv = traceMapCoordinates(coords, uint(traceMaterial(index).w), unused);
    return traceMaterialUv(uv, material, flags, slot);
}

#if defined(PROBE_TRACES) || defined(TRACE_DIFFUSE_TRANSMISSION)
vec4 traceDiffuseTransmission(uint material, uint flags, TraceCoordinates coords)
{
    vec4 value = traceMaterial(material * TraceMaterialStride + 6u);
    uvec4 maps = floatBitsToUint(traceMaterial(material * TraceMaterialStride + 7u));
    if (maps.x != 0u)
        value.a *= traceSampleTexture(maps.x, maps.y, tracePointUv(coords, material, flags, TraceMapDiffuseTransmission)).a;
    if (maps.z != 0u)
        value.rgb *= traceSampleTexture(maps.z, maps.w, tracePointUv(coords, material, flags, TraceMapDiffuseTransmissionColor)).rgb;
    return clamp(value, 0.0, 1.0);
}
#endif

vec2 traceVertexUv(uint index)
{
    return vec2(traceVertex(index * 3u).w, traceVertex(index * 3u + 1u).w);
}

// Coverage and the threshold of a masked material at a ray hit.
vec2 traceAlphaCoverage(uvec4 primitive, uint flags, uvec3 vertices, vec2 weights)
{
    uint material = primitive.z;
    vec3 bary = vec3(1.0 - weights.x - weights.y, weights);
    float alpha = traceMaterialBase(material).a * traceVertexColor(vertices, primitive.w, bary).a;
    uint baseColorEntry = traceMaterialTextures(material).x;
    vec4 opacity = traceMaterial(material * TraceMaterialStride + 5u);
    uvec2 map = floatBitsToUint(opacity.yz);
    if (baseColorEntry == 0u && map.x == 0u)
        return vec2(alpha, opacity.x);

    vec2 uv = traceVertexUv(vertices.x) * (1.0 - weights.x - weights.y) +
              traceVertexUv(vertices.y) * weights.x + traceVertexUv(vertices.z) * weights.y;
    TraceCoordinates coords = TraceCoordinates(vertices, primitive.w, bary, uv, 0.0, 0.0);
    if (baseColorEntry != 0u)
    {
        vec2 sampleUv = tracePointUv(coords, material, flags, TraceMapBaseColor);
        alpha *= traceSampleTexture(baseColorEntry, traceMaterialSamplers(material).x, sampleUv).a;
    }
    if (map.x != 0u)
    {
        vec2 sampleUv = tracePointUv(coords, material, flags, TraceMapOpacity);
        alpha *= traceSampleTexture(map.x, map.y, sampleUv).r;
    }

    return vec2(alpha, opacity.x);
}

// BLEND describes surface coverage. Sample it independently at each triangle so that the
// expected visibility is the product of the uncovered fractions along the ray.
bool traceBlendRejects(uvec4 placement, float alpha, vec3 origin, vec3 direction, uint triangle)
{
    if (alpha >= 1.0)
        return false;
    if (alpha <= 0.0)
        return true;

    // Key the sample by the ray and the placed triangle, independent of top-level leaf order.
    uvec3 o = floatBitsToUint(origin);
    uvec3 d = floatBitsToUint(direction);
    uint seed = tracePcg(o.x + tracePcg(o.y + tracePcg(o.z)));
    seed = tracePcg(seed + d.x + tracePcg(d.y + tracePcg(d.z)));
    uint face = tracePcg(placement.x + tracePcg(triangle));
    TraceRandom random = TraceRandom(seed + tracePcg(placement.y + face));
    return traceNext(random) >= alpha;
}

bool traceAlphaRejects(uvec4 placement, uvec4 primitive, uint flags, uvec4 triangle, vec2 weights,
                       vec3 origin, vec3 direction, bool anyHit)
{
#ifdef TRACE_RESTIR_HISTORY
    // The camera fallback recovers the opaque material behind composited
    // layers. Shadow rays still sample blend coverage as usual.
    if (!anyHit && (flags & TraceMaterialBlended) != 0u)
        return true;
#endif
    vec2 coverage = traceAlphaCoverage(primitive, flags, triangle.xyz, weights);
    if ((flags & TraceMaterialMasked) != 0u)
        return coverage.x < coverage.y;

#ifdef TRACE_GLASS_REFLECTION
    // On the light leg, evaluate the expected visibility directly. A binary sample on
    // a smooth reflection turns changes in the shadow ray into changes in the surface color.
    if (anyHit && traceThroughGlass)
    {
        traceGlassLightTransmittance *= 1.0 - clamp(coverage.x, 0.0, 1.0);
        // Stop once the stack leaves less than one part in 65536 of the incident light.
        return traceGlassLightTransmittance > 1.0 / 65536.0;
    }
#endif
    return traceBlendRejects(placement, coverage.x, origin, direction, triangle.w);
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

#ifdef TRACE_THIN_GLASS
void traceBeginThinGlass(float distance)
{
    traceGlassSheet = TraceHit(distance, TraceNone, 0u, vec2(0.0));
#if defined(TRACE_GLASS_REFLECTION) || defined(TRACE_GLASS_SHELLS)
    traceSecondGlassSheet = traceGlassSheet;
#endif
#ifdef TRACE_GLASS_REFLECTION
    traceThirdGlassDistance = distance;
#endif
    traceThroughGlass = true;
}

void traceKeepNearerGlass(inout TraceHit nearest, inout TraceHit candidate)
{
    if (candidate.t < nearest.t ||
        (candidate.t == nearest.t && traceEarlier(candidate.instance, candidate.triangle, nearest)))
    {
        TraceHit previous = nearest;
        nearest = candidate;
        candidate = previous;
    }
}

bool traceRememberGlass(TraceHit candidate)
{
    traceKeepNearerGlass(traceGlassSheet, candidate);
#if defined(TRACE_GLASS_REFLECTION) || defined(TRACE_GLASS_SHELLS)
    if (candidate.instance == TraceNone ||
        (candidate.instance == traceGlassSheet.instance && candidate.t == traceGlassSheet.t))
        return false;

#ifdef TRACE_GLASS_SHELLS
    // The shell approximation already includes its exit. A separate pane in
    // the same thin mesh, however, still contributes its own transmission.
    if (candidate.instance == traceGlassSheet.instance)
    {
        uint primitive = floatBitsToUint(traceInstance(candidate.instance * 7u + 6u).x);
        if ((traceMaterialFlags(tracePrimitive(primitive).z) & TraceProbeGlass) != 0u)
            return false;
    }
#endif
    traceKeepNearerGlass(traceSecondGlassSheet, candidate);
#endif
#ifdef TRACE_GLASS_REFLECTION
    // Keep the distance of the first omitted sheet for closest hits. Any-hit shadow rays can
    // stop on a third sheet because every candidate is between the surface and its light.
    if (candidate.instance != TraceNone &&
        (candidate.instance != traceSecondGlassSheet.instance || candidate.t != traceSecondGlassSheet.t))
    {
        traceThirdGlassDistance = min(traceThirdGlassDistance, candidate.t);
        return true;
    }
#endif
    return false;
}
#endif

#ifdef TRACE_GLASS_REFLECTION
void traceBeginGlassFilms(float distance)
{
    traceGlassFilmTail = TraceHit(distance, TraceNone, 0u, vec2(0.0));
    traceGlassFirstFilm = TraceGlassFilm(traceGlassFilmTail, 0.0);
    traceGlassSecondFilm = traceGlassFirstFilm;
}

bool traceGlassFilmBefore(TraceHit candidate, TraceHit other)
{
    if (candidate.t != other.t)
        return candidate.t < other.t;
    if (other.instance == TraceNone)
        return false;
    float key = tracePlacementIdentity(candidate.instance, false);
    float otherKey = tracePlacementIdentity(other.instance, false);
    return key < otherKey || (key == otherKey && traceEarlier(candidate.instance, candidate.triangle, other));
}

void traceKeepNearerGlassFilm(inout TraceGlassFilm nearest, inout TraceGlassFilm candidate)
{
    if (candidate.hit.instance != TraceNone && traceGlassFilmBefore(candidate.hit, nearest.hit))
    {
        TraceGlassFilm previous = nearest;
        nearest = candidate;
        candidate = previous;
    }
}

void traceRememberGlassFilm(TraceGlassFilm candidate, vec3 origin, vec3 direction)
{
    TraceHit hit = candidate.hit;
    if ((hit.instance == traceGlassFirstFilm.hit.instance && hit.t == traceGlassFirstFilm.hit.t) ||
        (hit.instance == traceGlassSecondFilm.hit.instance && hit.t == traceGlassSecondFilm.hit.t))
        return;

    traceKeepNearerGlassFilm(traceGlassFirstFilm, candidate);
    traceKeepNearerGlassFilm(traceGlassSecondFilm, candidate);
    hit = candidate.hit;
    if (hit.instance == TraceNone || !traceGlassFilmBefore(hit, traceGlassFilmTail))
        return;

    // A displaced film can never return to the exact layers. Keep the existing coverage
    // sampling for these deeper hits, without tracing a second ray.
    uvec4 info = floatBitsToUint(traceInstance(hit.instance * 7u + 6u));
    if (!traceBlendRejects(info, candidate.opacity, origin, direction, traceTriangleRecord(hit.triangle).w))
        traceGlassFilmTail = hit;
}
#endif

#ifdef TRACE_GLASS_REFLECTION
// Both traversals composite unlit films in front of a reflected object in depth order.
bool traceGlassFilmPasses(TraceHit candidate, uvec4 primitive, uint flags, vec3 origin, vec3 direction)
{
    float opacity = traceAlphaCoverage(primitive, flags, traceTriangleRecord(candidate.triangle).xyz, candidate.barycentrics).x;
    if (opacity >= 1.0)
        return false;
    if (opacity > 0.0)
        traceRememberGlassFilm(TraceGlassFilm(candidate, opacity), origin, direction);
    return true;
}
#endif

// Intersects the triangles of the primitive of `instance`, in its object space; returns whether
// it found a hit closer than `hit.t`, which it updates.
bool traceInstanceTriangles(uint instance, vec3 worldOrigin, vec3 worldDirection, bool anyHit, inout TraceHit hit)
{
    uvec4 info = floatBitsToUint(traceInstance(instance * 7u + 6u));
#ifdef PROBE_TRACES
    // The persistent volume uses rigid occluders. The screen-space passes see the animated
    // surface, while tracing its bind geometry here would leave a second, invisible occluder.
    if ((info.w & 1u) != 0u)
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
#ifdef PROBE_DIFFUSE_ONLY
    const uint flags = 0u;
#else
    uint flags      = traceMaterialFlags(primitive.z);
#endif
    if (anyHit && (flags & TraceShadowless) != 0u)
        return false;
    bool hasAlpha   = (flags & TraceMaterialAlpha) != 0u;
#ifdef TRACE_GLASS_REFLECTION
    if (traceGlassReceiver && (flags & (TraceMaterialBlended | TraceSpecularTransmission)) == TraceMaterialBlended)
        return false;
    const uint filmFlags = TraceMaterialAlpha | TraceMaterialUnlit | TraceSpecularTransmission;
    bool film = !anyHit && traceThroughGlass && (flags & filmFlags) == (TraceMaterialBlended | TraceMaterialUnlit);
    hasAlpha = hasAlpha && !film;
#endif
#ifdef TRACE_GLASS_REFRACTION
    // Let the layered screen result handle blended surfaces in the exit path.
    hasAlpha = hasAlpha && (flags & TraceMaterialBlended) == 0u;
#endif
#ifdef TRACE_THIN_GLASS
    bool thinGlass = traceThroughGlass && (flags & TraceThinGlass) != 0u;
#endif
#ifdef PROBE_TRACES
    bool sheet = anyHit && (flags & TraceShadowFilter) != 0u;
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
            // Shadow rays start at the receiver, opposite to a shadow map's view.
            if (anyHit && (flags & TraceFrontFaceShadow) != 0u && det >= 0.0)
                continue;
#ifdef TRACE_GLASS_REFLECTION
            if (traceGlassReceiver && (flags & TraceMaterialDoubleSided) == 0u && det <= 0.0)
                continue;
#endif
            // Compare cancellation against the products themselves. A
            // uniform object-space scale multiplies both by its cube.
            if (abs(det) <= 1.2e-7 * dot(abs(e1), abs(p)))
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

#ifdef TRACE_GLASS_REFLECTION
            // On shared edges assign a blended crossing to one triangle.
            // Project along the ray before applying a half-open edge rule.
            if (anyHit && traceThroughGlass && (flags & TraceMaterialBlended) != 0u &&
                (u == 0.0 || v == 0.0 || u + v == 1.0))
            {
                vec3 axis = abs(direction.z) < 0.9 * length(direction) ? vec3(0, 0, 1) : vec3(0, 1, 0);
                vec3 right = cross(direction, axis);
                vec3 up = cross(right, direction);
                vec3 edges[3] = vec3[3](-e2, e1, e2 - e1);
                bool onEdge[3] = bool[3](u == 0.0, v == 0.0, u + v == 1.0);
                bool owner = true;
                for (int k = 0; k < 3; ++k)
                {
                    if (!onEdge[k])
                        continue;
                    vec3 edge = edges[k] * sign(det);
                    float y = dot(edge, up);
                    owner = owner && (y > 0.0 || (y == 0.0 && dot(edge, right) > 0.0));
                }
                if (!owner)
                    continue;
            }
            if (film && traceGlassFilmPasses(TraceHit(t, instance, i, vec2(u, v)), primitive, flags, worldOrigin, worldDirection))
                continue;
#endif
            if (hasAlpha && traceAlphaRejects(info, primitive, flags, tri, vec2(u, v), worldOrigin, worldDirection, anyHit))
                continue;

#ifdef TRACE_THIN_GLASS
            if (thinGlass)
            {
                bool overflow = traceRememberGlass(TraceHit(t, instance, i, vec2(u, v)));
                if (!anyHit || !overflow)
                    continue;
            }
#endif

#ifdef PROBE_TRACES
            if (sheet)
            {
                if (uvec2(instance, i) == probeSourceSheet)
                    continue;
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
#extension GL_EXT_ray_tracing : require

// RayTracingScene places material flags in the unused hit group offset
// of inline queries. The high bit marks simplified geometry.
const uint TraceProxyBit = 0x800000u;

uint traceCandidateFlags(rayQueryEXT query)
{
    return uint(rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT(query, false));
}

// Reports whether the ray passes through a candidate and retains a probe's thin shadow filter.
// Mirrored draws reverse the raster winding. Testing in object space cancels that reversal.
bool traceCameraBackFace(rayQueryEXT query, uvec4 primitive)
{
    uint triangle = primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false));
    uvec3 tri = traceTriangleRecord(triangle).xyz;
    vec3 a = traceVertex(tri.x * 3u).xyz;
    vec3 e1 = traceVertex(tri.y * 3u).xyz - a;
    vec3 e2 = traceVertex(tri.z * 3u).xyz - a;
    return dot(cross(e1, e2), rayQueryGetIntersectionObjectRayDirectionEXT(query, false)) >= 0.0;
}

bool traceCandidateRejected(rayQueryEXT query, vec3 origin, vec3 direction, bool anyHit)
{
#ifdef PROBE_DIFFUSE_ONLY
    return false;
#else
    uint  instance  = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
    uint flags = traceCandidateFlags(query) & (TraceProxyBit - 1u);
    if (anyHit && (flags & TraceShadowless) != 0u)
        return true;
    if (anyHit && (flags & TraceFrontFaceShadow) != 0u &&
        !traceCameraBackFace(query, tracePrimitive(floatBitsToUint(traceInstance(instance * 7u + 6u).x))))
        return true;
    bool hasAlpha = (flags & TraceMaterialAlpha) != 0u;
#ifdef TRACE_GLASS_REFLECTION
    // The alpha compositor already applies the coverage of films in front of the glass.
    // A masked occluder or a transmitting surface still participates in receiver selection.
    if (traceGlassReceiver && (flags & (TraceMaterialBlended | TraceSpecularTransmission)) == TraceMaterialBlended)
        return true;
    if (traceGlassReceiver && (flags & TraceMaterialDoubleSided) == 0u &&
        traceCameraBackFace(query, tracePrimitive(floatBitsToUint(traceInstance(instance * 7u + 6u).x))))
        return true;
#endif
#ifdef TRACE_GLASS_REFRACTION
    // Keep blended surfaces in the hit set so their rays retain the layered screen result.
    if ((flags & TraceMaterialBlended) != 0u)
        return false;
#endif
#ifdef PROBE_TRACES
    bool sheet = anyHit && (flags & TraceShadowFilter) != 0u;
#else
    const bool sheet = false;
#endif
#ifdef TRACE_THIN_GLASS
    bool thinGlass = traceThroughGlass && (flags & TraceThinGlass) != 0u;
#else
    const bool thinGlass = false;
#endif
    if (!hasAlpha && !sheet && !thinGlass)
        return false;

    uvec4 info = floatBitsToUint(traceInstance(instance * 7u + 6u));
    uvec4 primitive = tracePrimitive(info.x);
    uint triangle   = primitive.y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false));
    vec2  w         = rayQueryGetIntersectionBarycentricsEXT(query, false);
#ifdef TRACE_GLASS_REFLECTION
    const uint filmFlags = TraceMaterialAlpha | TraceMaterialUnlit | TraceSpecularTransmission;
    if (!anyHit && traceThroughGlass && (flags & filmFlags) == (TraceMaterialBlended | TraceMaterialUnlit))
    {
        float t = rayQueryGetIntersectionTEXT(query, false);
        return traceGlassFilmPasses(TraceHit(t, instance, triangle, w), primitive, flags, origin, direction);
    }
#endif
    if (hasAlpha && traceAlphaRejects(info, primitive, flags, traceTriangleRecord(triangle), w, origin, direction, anyHit))
        return true;

#ifdef TRACE_THIN_GLASS
    if (thinGlass)
    {
        float t = rayQueryGetIntersectionTEXT(query, false);
        bool overflow = traceRememberGlass(TraceHit(t, instance, triangle, w));
        return !anyHit || !overflow;
    }
#endif

#ifdef PROBE_TRACES
    if (sheet)
    {
        if (uvec2(instance, triangle) == probeSourceSheet)
            return true;
        float t = rayQueryGetIntersectionTEXT(query, false);
        if (t < probeShadowSheet.t || (t == probeShadowSheet.t && traceEarlier(instance, triangle, probeShadowSheet)))
            probeShadowSheet = TraceHit(t, instance, triangle, w);
        return true;
    }
#endif
    return false;
#endif
}

// Reports whether the guard skips the candidate triangle of `query`, traced along `direction`.
bool traceCandidateGuarded(rayQueryEXT query, vec3 direction)
{
    if (traceGuard.w <= 0.0 || (traceCandidateFlags(query) & TraceProxyBit) == 0u)
        return false;
    uint  instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
    vec4 record = traceInstance(instance * 7u + 6u);
    float offset = record.z;
    float height = rayQueryGetIntersectionTEXT(query, false) * dot(direction, traceGuard.xyz);
    // Only candidates inside the proxy error band need triangle and inverse transform loads.
    if (offset <= 0.0 || height >= offset)
        return false;
    uvec4 info = floatBitsToUint(record);
    uvec4 tri  = traceTriangleRecord(tracePrimitive(info.x).y + uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false)));
    vec3  a    = traceVertex(tri.x * 3u).xyz;
    vec3  e1   = traceVertex(tri.y * 3u).xyz - a;
    vec3  e2   = traceVertex(tri.z * 3u).xyz - a;
    return traceGuardSkips(traceInstance(instance * 7u + 3u), traceInstance(instance * 7u + 4u), traceInstance(instance * 7u + 5u),
                           cross(e1, e2), height, offset);
}

// Traces the top level of the frame. Candidates with coverage or a thin filter are tested here;
// opaque candidates are committed by the traversal.
TraceHit traceHardware(vec3 origin, vec3 direction, float tMax, bool anyHit)
{
    TraceHit hit;
    hit.t            = tMax;
    hit.instance     = TraceNone;
    hit.triangle     = 0u;
    hit.barycentrics = vec2(0.0);

    // The software walk takes unnormalized directions with parameters along them; so does this.
    // The top level exposes proxy hits for the guard without forcing
    // exact opaque instances through the candidate loop.
    rayQueryEXT query;
    uint flags = anyHit ? gl_RayFlagsTerminateOnFirstHitEXT : gl_RayFlagsNoneEXT;
#ifdef TRACE_GLASS_REFLECTION
    if (traceGlassReceiver)
        flags |= gl_RayFlagsNoOpaqueEXT;
#endif
#ifdef PROBE_TRACES
    const uint mask = 1u; // Persistent probe lighting excludes deforming instances (bit 1).
#else
    const uint mask = 3u;
#endif
    // Keep a hit at the ray's origin out of the committed set, as the software walk does.
    rayQueryInitializeEXT(query, accelerationStructureEXT(traceFrame.topAddress), flags, mask, origin, min(tMax, 1e-6), direction, tMax);
    while (rayQueryProceedEXT(query))
    {
        if (!traceCandidateGuarded(query, direction) && !traceCandidateRejected(query, origin, direction, anyHit))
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

// Reports whether the rays of the frame go through its top level rather than the software walk.
bool traceUsesHardware()
{
#if defined(PRISM_RAY_QUERY) && (defined(PROBE_TRACES) || defined(TRACE_HARDWARE_ONLY))
    return true;
#elif defined(PRISM_RAY_QUERY)
    return any(notEqual(traceFrame.topAddress, uvec2(0)));
#else
    return false;
#endif
}

TraceHit traceClosest(vec3 origin, vec3 direction, float tMax)
{
#if defined(PRISM_RAY_QUERY) && (defined(PROBE_TRACES) || defined(TRACE_HARDWARE_ONLY))
    // The CPU selects the hardware pipeline after publishing the frame's top level.
    return traceHardware(origin, direction, tMax, false);
#else
#ifdef PRISM_RAY_QUERY
    if (any(notEqual(traceFrame.topAddress, uvec2(0))))
        return traceHardware(origin, direction, tMax, false);
#endif
    return traceScene(origin, direction, tMax, false);
#endif
}

// Reports whether anything lies between `origin` and `origin + direction * tMax`.
bool traceAny(vec3 origin, vec3 direction, float tMax)
{
#if defined(PRISM_RAY_QUERY) && (defined(PROBE_TRACES) || defined(TRACE_HARDWARE_ONLY))
    return traceHardware(origin, direction, tMax, true).instance != TraceNone;
#else
#ifdef PRISM_RAY_QUERY
    if (any(notEqual(traceFrame.topAddress, uvec2(0))))
        return traceHardware(origin, direction, tMax, true).instance != TraceNone;
#endif
    return traceScene(origin, direction, tMax, true).instance != TraceNone;
#endif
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
    vec3  baseColor;
    float metallic;
    float roughness;
    float iorF0;           // Normal incidence reflectance before the specular factor.
    float specular;        // KHR_materials_specular factor.
    vec3  emission;        // Emitted radiance toward the ray, zero from the back of a one-sided surface.
    bool  unlit;
#if defined(PROBE_TRACES) || defined(TRACE_DIFFUSE_TRANSMISSION)
    vec4 diffuseTransmission;
#endif
#ifdef PROBE_TRACES
    bool backface;         // Back of a one-sided surface, rejected by the probes.
#endif
};

// A secondary hit covers a patch of the surface. Convert its UV area to
// texel area for each resident map, including the authored UV transform.
// Keep level zero for point samples, visibility tests and degenerate UVs.
vec4 traceHitMap(uint textureEntry, uint samplerEntry, TraceCoordinates coords, uint material, uint flags, uint slot)
{
    vec2 uv = coords.uv;
    float uvArea = coords.uvArea;
    if ((flags & (TraceTextureMapping << slot)) != 0u)
    {
        uint index = material * TraceMaterialStride + 8u + slot * 2u;
        vec4 row = traceMaterial(index);
        uv = traceMapCoordinates(coords, uint(row.w), uvArea);
        vec3 u = row.xyz;
        vec3 v = traceMaterial(index + 1u).xyz;
        uv = vec2(dot(u, vec3(uv, 1.0)), dot(v, vec3(uv, 1.0)));
        uvArea *= abs(u.x * v.y - u.y * v.x);
    }
    if (uvArea == 0.0)
        return traceSampleTexture(textureEntry, samplerEntry, uv);
    vec2 size = vec2(textureSize(prismTextures2D[nonuniformEXT(textureEntry)], 0));
    float level = 0.5 * log2(max(1.0, uvArea * size.x * size.y));
    return textureLod(prismTexture2D(none, textureEntry, samplerEntry), uv, level);
}

vec3 traceNormalTexel(uvec2 map, TraceCoordinates coords, uint material, uint flags, float scale)
{
    vec3 n = traceHitMap(map.x, map.y, coords, material, flags, TraceMapNormal).xyz * 2.0 - 1.0;
    uint normalZ = uint(traceMaterial(material * TraceMaterialStride + 9u + TraceMapNormal * 2u).w);
    if (normalZ != 0u)
        n.z = traceHitMap(normalZ, map.y, coords, material, flags, TraceMapNormal).r * 2.0 - 1.0;
    if (n.z == -1.0)
        n.z = sqrt(max(1.0 - dot(n.xy, n.xy), 0.0));
    n.xy *= scale;
    return n;
}

vec3 traceTerrain(inout TraceSurface s, uvec4 layers, vec4 vertex, TraceCoordinates coords)
{
    float warp = traceMaterial(s.material * TraceMaterialStride + 24u).z;
    coords.uv = terrainDetailUv(coords.uv, warp);
    vec4 paint = mix(vec4(0.0), clamp(vertex, 0.0, 1.0), notEqual(layers, uvec4(0u)));
    if (dot(paint, vec4(1.0)) <= 1e-6)
        paint = vec4(1.0, 0.0, 0.0, 0.0);

    vec4 sr[4];
    vec4 heights = vec4(0.0);
    for (int i = 0; i < 4; ++i)
    {
        if (layers[i] == 0u || paint[i] <= 0.0)
            continue;
        uint layer = layers[i] - 1u;
        uint tex = traceMaterialTextures(layer).y;
        sr[i] = tex != 0u ? traceHitMap(tex, traceMaterialSamplers(layer).y, coords, layer, traceMaterialFlags(layer), TraceMapMetallicRoughness) : vec4(0.5, 1.0, 1.0, 1.0);
        heights[i] = clamp(sr[i].r, 0.0, 1.0);
    }

    float strength = traceMaterial(s.material * TraceMaterialStride + 24u).x;
    vec4 relief = 1.0 + heights * strength;
    vec4 weights = paint * relief * relief;
    weights /= dot(weights, vec4(1.0));
    s.baseColor = vec3(0.0);
    s.roughness = 0.0;
    s.metallic = 0.0;
    vec3 mapped = vec3(0.0);
    for (int i = 0; i < 4; ++i)
    {
        if (weights[i] <= 0.0)
            continue;
        uint layer = layers[i] - 1u;
        uint flags = traceMaterialFlags(layer);
        uvec4 textures = traceMaterialTextures(layer);
        uvec4 samplers = traceMaterialSamplers(layer);
        vec4 values = traceMaterialSurface(layer);
        vec3 color = textures.x != 0u ? traceHitMap(textures.x, samplers.x, coords, layer, flags, TraceMapBaseColor).rgb : vec3(1.0);
        float r = clamp(sr[i].g * values.y, 0.0, 1.0);
        vec3 n = textures.z != 0u ? traceNormalTexel(uvec2(textures.z, samplers.z), coords, layer, flags, values.z) : vec3(0.0, 0.0, 1.0);
        s.baseColor += color * traceMaterialBase(layer).rgb * weights[i];
        s.roughness += r * r * weights[i];
        s.metallic += clamp(sr[i].b * values.x, 0.0, 1.0) * weights[i];
        mapped += n * weights[i];
    }
    s.baseColor *= traceMaterialBase(s.material).rgb;
    s.roughness = sqrt(s.roughness);
    return mapped;
}

vec3 traceProjectedTerrain(inout TraceSurface s, uvec4 layers, vec4 vertex, TraceCoordinates coords,
                           vec3 normal, vec3 area, float scale)
{
    vec3 square = normal * normal;
    vec3 axisWeights = clamp(square * square - 0.015, 0.0, 1.0);
    float total = dot(axisWeights, vec3(1.0));
    axisWeights = total > 1e-6 ? axisWeights / total : vec3(0.0, 1.0, 0.0);
    vec3 point = vec3(coords.uv.x, s.position.y * scale, coords.uv.y);
    vec3 mapped = vec3(0.0);
    s.baseColor = vec3(0.0);
    s.roughness = 0.0;
    s.metallic = 0.0;
    for (int axis = 0; axis < 3; ++axis)
    {
        float weight = axisWeights[axis];
        if (weight <= 0.0)
            continue;
        TraceCoordinates sampleAt = coords;
        sampleAt.uv = axis == 0 ? point.zy : axis == 1 ? point.xz : point.xy;
        sampleAt.uvArea = coords.footprint * abs(area[axis]) * scale * scale;
        TraceSurface shaded = s;
        vec3 local = traceTerrain(shaded, layers, vertex, sampleAt);
        vec3 tilt = axis == 0 ? vec3(0.0, local.y, local.x) :
                    axis == 1 ? vec3(local.x, 0.0, local.y) : vec3(local.xy, 0.0);
        mapped += (normal * (local.z - dot(tilt, normal)) + tilt) * weight;
        s.baseColor += shaded.baseColor * weight;
        s.roughness += shaded.roughness * shaded.roughness * weight;
        s.metallic += shaded.metallic * weight;
    }
    s.roughness = sqrt(s.roughness);
    return dot(mapped, mapped) > 1e-12 ? normalize(mapped) : normal;
}

TraceSurface traceSurface(TraceHit hit, vec3 rayDirection, bool placement, float footprint)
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
    uvec4 primitive = tracePrimitive(info.x);
    s.material = primitive.z;

    vec3 weights = vec3(1.0 - hit.barycentrics.x - hit.barycentrics.y, hit.barycentrics);
    vec4 a0 = traceVertex(tri.x * 3u), a1 = traceVertex(tri.x * 3u + 1u);
    vec4 b0 = traceVertex(tri.y * 3u), b1 = traceVertex(tri.y * 3u + 1u);
    vec4 c0 = traceVertex(tri.z * 3u), c1 = traceVertex(tri.z * 3u + 1u);
    vec3 objectPosition = a0.xyz * weights.x + b0.xyz * weights.y + c0.xyz * weights.z;
    vec3 objectNormal   = a1.xyz * weights.x + b1.xyz * weights.y + c1.xyz * weights.z;

    s.position = traceTransformPoint(o0, o1, o2, objectPosition);

    // Normals go to the world through the transpose of the inverse transform.
    vec3 normal  = normalize(w0.xyz * objectNormal.x + w1.xyz * objectNormal.y + w2.xyz * objectNormal.z);
    // Transform edges without the translation, which can be much larger than the triangle.
    vec3 areaVector = cross(traceTransformDirection(o0, o1, o2, b0.xyz - a0.xyz),
                            traceTransformDirection(o0, o1, o2, c0.xyz - a0.xyz));
    vec3 geometric = normalize(areaVector);
    // Match raster winding. A tilted shading normal must never flip
    // the emitting side under shear.
    bool mirrored = dot(cross(o0.xyz, o1.xyz), o2.xyz) < 0.0;
    if (mirrored)
        geometric = -geometric;

    s.front = dot(geometric, rayDirection) < 0.0;
    vec4 emission = traceMaterialEmission(s.material);
    uint flags = floatBitsToUint(emission.w);
#ifdef PROBE_TRACES
    // Placement needs the authored normal to move origins in contact with a surface.
    s.backface = !s.front && (flags & TraceMaterialDoubleSided) == 0u;
    s.geometric = geometric;
    if (placement || (s.backface && (flags & TraceThinGlass) == 0u))
        return s;
#endif
    vec2 uvA = vec2(a0.w, a1.w);
    vec2 uvB = vec2(b0.w, b1.w);
    vec2 uvC = vec2(c0.w, c1.w);
    vec2 uv = uvA * weights.x + uvB * weights.y + uvC * weights.z;
    float uvArea = 0.0;
    float areaScale = 0.0;
    if (footprint > 0.0)
    {
        float projectedArea = max(abs(dot(areaVector, rayDirection)), 0.2 * length(areaVector));
        areaScale = footprint * footprint / max(projectedArea, 1e-16);
        uvArea = areaScale * abs(determinant(mat2(uvB - uvA, uvC - uvA)));
    }
    TraceCoordinates coords = TraceCoordinates(tri.xyz, primitive.w, weights, uv, uvArea, areaScale);
    vec4 vertex = traceVertexColor(tri.xyz, primitive.w, weights);
    vec4 base = traceMaterialBase(s.material) * vertex;
    vec4  surface   = traceMaterialSurface(s.material);
    uvec4 textures  = traceMaterialTextures(s.material);
    uvec4 samplers  = traceMaterialSamplers(s.material);

    if (textures.x != 0u)
        base *= traceHitMap(textures.x, samplers.x, coords, s.material, flags, TraceMapBaseColor);
#if defined(PROBE_TRACES) || defined(TRACE_DIFFUSE_TRANSMISSION)
    s.diffuseTransmission = (flags & TraceDiffuseTransmission) != 0u ? traceDiffuseTransmission(s.material, flags, coords) : vec4(0.0);
#endif
    float ior = traceMaterialIor(s.material);
    float ratio = (ior - 1.0) / (ior + 1.0);
    s.iorF0     = ratio * ratio;
    s.baseColor = base.rgb;
    s.metallic  = surface.x;
    s.roughness = surface.y;
    s.specular  = surface.w;
    if (textures.y != 0u)
    {
        vec4 mr = traceHitMap(textures.y, samplers.y, coords, s.material, flags, TraceMapMetallicRoughness);
        s.roughness *= mr.g;
        s.metallic  *= mr.b;
    }

    uvec4 layers = floatBitsToUint(traceMaterial(s.material * TraceMaterialStride + 23u));
    vec4 terrainParameters = traceMaterial(s.material * TraceMaterialStride + 24u);
    float periodScale = terrainParameters.y;
    bool triPlanar = layers.x != 0u && periodScale > 0.0;
    vec3 mapped = vec3(0.0, 0.0, 1.0);
    if (triPlanar)
        normal = traceProjectedTerrain(s, layers, vertex, coords, normal, areaVector, periodScale);
    else if (layers.x != 0u)
        mapped = traceTerrain(s, layers, vertex, coords);
    else if (textures.z != 0u)
        mapped = traceNormalTexel(uvec2(textures.z, samplers.z), coords, s.material, flags, surface.z);

    if (layers.x != 0u)
        s.baseColor *= terrainMacroGain(coords.uv, terrainParameters.z);

    if (!triPlanar && (textures.z != 0u || layers.x != 0u))
    {
        vec4 objectTangent = traceVertex(tri.x * 3u + 2u) * weights.x + traceVertex(tri.y * 3u + 2u) * weights.y + traceVertex(tri.z * 3u + 2u) * weights.z;
        if (dot(objectTangent.xyz, objectTangent.xyz) > 0.0)
        {
            vec3 tangent   = normalize(traceTransformDirection(o0, o1, o2, objectTangent.xyz));
            tangent        = normalize(tangent - normal * dot(normal, tangent));
            // Reflection reverses the orientation of the tangent frame.
            vec3 bitangent = cross(normal, tangent) * ((objectTangent.w < 0.0) != mirrored ? -1.0 : 1.0);
            vec3 tilted = tangent * mapped.x + bitangent * mapped.y + normal * mapped.z;
            float length2 = dot(tilted, tilted);
            if (length2 > 1e-12)
                normal = tilted * inversesqrt(length2);
        }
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
#if defined(TRACE_PROBE_HISTORY) || defined(PROBE_TRACES)
    if ((flags & TraceVisibleEmissionOnly) != 0u)
        emitted = vec3(0.0);
#endif
    if (textures.w != 0u)
        emitted *= traceHitMap(textures.w, samplers.w, coords, s.material, flags, TraceMapEmissive).rgb;
    s.emission = s.front || (flags & TraceMaterialDoubleSided) != 0u ? emitted : vec3(0.0);
    return s;
}

TraceSurface traceSurface(TraceHit hit, vec3 rayDirection)
{
    return traceSurface(hit, rayDirection, false, 0.0);
}

// ---- Material model -----------------------------------------------------------------------
//
// The glTF metallic-roughness model as the raster passes evaluate it: a Lambertian base weighted
// by one minus the Fresnel term, under a GGX specular lobe with the height-correlated Smith
// visibility and Schlick's Fresnel from the material IOR and metallic factor.

float traceLuminance(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

float traceAlpha(float roughness) { float r = clamp(roughness, 0.03, 1.0); return r * r; }

vec3 traceFresnel(vec3 f0, float cosine)
{
    return f0 + (1.0 - f0) * pow(1.0 - clamp(cosine, 0.0, 1.0), 5.0);
}

#ifdef TRACE_THIN_GLASS
// A smooth sheet of zero thickness transmits along the original direction.
vec3 traceThinSheetTransmission(TraceHit sheet, vec3 direction)
{
    TraceSurface glass = traceSurface(sheet, direction);
    float ior = max(traceMaterialIor(glass.material), 0.0);
    float f0 = (ior - 1.0) / (ior + 1.0);
    float fresnel = ior != 1.0 ? traceFresnel(vec3(f0 * f0), abs(dot(glass.normal, direction))).r * clamp(glass.specular, 0.0, 1.0) : 0.0;
    float transmission = 1.0 - fresnel;
#ifdef TRACE_GLASS_SHELLS
    // Account for both interfaces of the shell and the dielectric fraction at this texel.
    if ((traceMaterialFlags(glass.material) & TraceProbeGlass) != 0u)
    {
        transmission *= (1.0 - fresnel) * (1.0 - glass.metallic);
        vec4 filterData = traceMaterial(glass.material * TraceMaterialStride + 6u);
        if (filterData.w > 0.0)
        {
            // Convert the refracted unit ray to mesh units, as in volumeTransmissionRay.
            vec3 normal = faceforward(glass.normal, direction, glass.normal);
            vec3 path = refract(direction, normal, 1.0 / max(ior, 1.0));
            uint base = sheet.instance * 7u + 3u;
            vec3 local = traceTransformDirection(traceInstance(base), traceInstance(base + 1u), traceInstance(base + 2u), path);
            glass.baseColor *= pow(filterData.rgb, vec3(filterData.w / max(length(local), 1e-8)));
        }
    }
#endif
    return clamp(glass.baseColor, 0.0, 1.0) * transmission;
}

vec3 traceThinGlassTransmission(float distance, vec3 direction)
{
    if (traceGlassSheet.instance == TraceNone || traceGlassSheet.t >= distance)
        return vec3(1.0);

#if defined(TRACE_GLASS_REFLECTION) || defined(TRACE_GLASS_SHELLS)
    vec3 transmission = vec3(1.0);
    int total = traceSecondGlassSheet.t < distance ? 2 : 1;
    for (int layer = 0; layer < total; layer++)
        transmission *= traceThinSheetTransmission(layer == 0 ? traceGlassSheet : traceSecondGlassSheet, direction);
    return transmission;
#else
    return traceThinSheetTransmission(traceGlassSheet, direction);
#endif
}

#ifdef TRACE_GLASS_REFLECTION
vec3 traceGlassLightVisibility(vec3 origin, vec3 direction, float distance)
{
    traceBeginThinGlass(distance);
    traceGlassLightTransmittance = 1.0;
    bool blocked = traceAny(origin, direction, distance);
    traceThroughGlass = false;
    if (blocked)
        return vec3(0.0);

    return traceGlassLightTransmittance * traceThinGlassTransmission(distance, direction);
}
#endif
#endif

float traceGgx(float alpha, float nh)
{
    // Match distributionGgx. Subtracting one from alpha squared loses
    // the low bits that determine the height of a mirror highlight.
    nh = min(nh, 1.0);
    float a = nh * alpha;
    float f = (1.0 - nh) * (1.0 + nh) + a * a;
    float d = alpha / f;
    return d * d / TracePi;
}

float traceVisibility(float alpha, float nl, float nv)
{
    float a2 = alpha * alpha;
    float gv = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float gl = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    float sum = gv + gl;
    return sum > 0.0 ? 0.5 / sum : 0.0;
}

vec3 traceF0(TraceSurface s) { return mix(vec3(s.iorF0 * s.specular), s.baseColor, s.metallic); }

// Evaluates the two lobes of f(wo, wi) cos(wi) for the unit directions toward the viewer and the light:
// `specular` with the cosine, and `albedo`, the diffuse part times Pi and without the cosine.
// Returns the cosine, or zero when the surface reflects nothing between the two.
float traceEvaluateLobes(TraceSurface s, vec3 wo, vec3 wi, out vec3 albedo, out vec3 specular)
{
    albedo   = vec3(0.0);
    specular = vec3(0.0);
    float nl = dot(s.normal, wi);
    float nv = dot(s.normal, wo);
    if (nl <= 0.0 || nv <= 0.0 || dot(s.geometric, wi) <= 0.0)
        return 0.0;
    vec3 h     = normalize(wo + wi);
    float alpha = traceAlpha(s.roughness);
    // As in shadeLight, the specular factor scales both ends of the
    // dielectric Fresnel curve. Only the dielectric has a diffuse lobe.
    float grazing = pow(1.0 - clamp(dot(wo, h), 0.0, 1.0), 5.0);
    float dielectric = s.specular * mix(s.iorF0, 1.0, grazing);
    vec3 metal = mix(s.baseColor, vec3(1.0), grazing);
    vec3 F = mix(vec3(dielectric), metal, s.metallic);
    albedo   = (1.0 - dielectric) * s.baseColor * (1.0 - s.metallic);
    specular = F * traceGgx(alpha, max(dot(s.normal, h), 0.0)) * traceVisibility(alpha, nl, nv) * nl;
    return nl;
}

// Returns f(wo, wi) cos(wi) for the unit directions toward the viewer and the light.
vec3 traceEvaluate(TraceSurface s, vec3 wo, vec3 wi)
{
    vec3 albedo, specular;
    float nl = traceEvaluateLobes(s, wo, wi, albedo, specular);
    return albedo * (nl / TracePi) + specular;
}

// ---- Lights -------------------------------------------------------------------------------

// Chooses an entry of an alias table of `count` entries, stored as (threshold, alias, probability, weight).
uint traceAliasChoose(uint table, uint count, float u, float v)
{
    uint index = min(uint(u * float(count)), count - 1u);
    vec4 entry = prismBuffer(traceAliasBuffers, table).data[index];
    return v < entry.x ? index : floatBitsToUint(entry.y);
}

// EmissiveTriangle stores the first corner and two edges without the
// placement translation. Subtract the receiver before adding local detail.
float traceLightProbability(uint index) { return traceEmissive(index * 5u + 4u).w; }
vec3 traceEmissiveEdge(uint index, uint edge) { return traceEmissive(index * 5u + edge).xyz; }
vec3 traceEmissiveOrigin(uint index, vec3 receiver)
{
    precise vec3 relative = traceEmissive(index * 5u + 4u).xyz - receiver;
    return relative + traceEmissive(index * 5u).xyz;
}

// Returns the radiance an emissive triangle sends toward -`direction` at barycentrics `w`.
vec3 traceEmissiveRadiance(uint index, vec3 w, bool testEndpoint)
{
    uint material = floatBitsToUint(traceEmissive(index * 5u + 1u).w);
    vec4 emission = traceMaterialEmission(material);
    vec3 radiance = emission.rgb;
    uint flags = floatBitsToUint(emission.w);
    uint emissiveTexture = traceMaterialTextures(material).w;
    bool coverageNeeded = testEndpoint && (flags & TraceMaterialAlpha) != 0u;
    if (emissiveTexture == 0u && !coverageNeeded)
        return radiance;

    uvec4 vertices = floatBitsToUint(traceEmissive(index * 5u + 3u));
    if (coverageNeeded)
    {
        vec2 coverage = traceAlphaCoverage(uvec4(0u, 0u, material, vertices.w), flags, vertices.xyz, w.yz);
        if ((flags & TraceMaterialMasked) != 0u)
        {
            if (coverage.x < coverage.y)
                return vec3(0.0);
        }
        else
            radiance *= clamp(coverage.x, 0.0, 1.0);
    }
    if (emissiveTexture != 0u)
    {
        vec2 uv = traceVertexUv(vertices.x) * w.x + traceVertexUv(vertices.y) * w.y + traceVertexUv(vertices.z) * w.z;
        TraceCoordinates coords = TraceCoordinates(vertices.xyz, vertices.w, w, uv, 0.0, 0.0);
        uv = tracePointUv(coords, material, flags, TraceMapEmissive);
        radiance *= traceSampleTexture(emissiveTexture, traceMaterialSamplers(material).w, uv).rgb;
    }

    return radiance;
}

// Samples a point on an emissive triangle by power, then uniformly in area.
uint traceChooseEmissive(inout TraceRandom random, out vec3 weights, uint index, uint draws)
{
    uint count = traceFrame.counts.x;
    float u0 = traceNext(random), u1 = traceNext(random), u2 = traceNext(random), u3 = traceNext(random);
    weights = vec3(0.0);
    if (count == 0u)
        return TraceNone;

    float r = sqrt(u2);
    weights = vec3(1.0 - r, r * (1.0 - u3), r * u3);
    // Stratify the primary alias-table coordinate across this receiver's
    // proposals. Together the draws retain the original power distribution.
    return traceAliasChoose(lightTables.y, count, (float(index) + u0) / float(draws), u1);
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

// Punctual lights --------------------------------------------------------------------------------

const uint TraceLightDirectional = 0u;
const uint TraceLightPoint       = 1u;
const uint TraceLightSpot        = 2u;

struct TraceLightSample
{
    vec3  direction;     // Unit direction toward the light.
    float distance;      // Distance to the light, a large value for directional lights.
    vec3  radiance;
};

// Returns the irradiance-scaled radiance from punctual light `index` toward `position`, with its
// direction and distance, after KHR_lights_punctual.
TraceLightSample tracePunctual(uint index, vec3 position, bool bounce)
{
    vec4 p0 = tracePunctualTexel(index * 4u);
    vec4 p1 = tracePunctualTexel(index * 4u + 1u);
    vec4 p2 = tracePunctualTexel(index * 4u + 2u);
    vec4 p3 = tracePunctualTexel(index * 4u + 3u);
    if (bounce)
        p2.rgb *= 1.0 + p3.z;
    uint kind = floatBitsToUint(p1.w);
    TraceLightSample result;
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
    if (p2.w > 0.0)
    {
        // Approximate a finite emitter by an equal-area disk. Its projected
        // solid angle approaches pi at contact instead of diverging.
        float facing = dot(p1.xyz, -result.direction);
        float cosine = p3.w > 0.0 ? abs(facing) : max(facing, 0.0);
        attenuation = cosine / (distance * distance + p2.w / 3.14159265);
    }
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

TraceLightSample tracePunctual(uint index, vec3 position)
{
    return tracePunctual(index, position, false);
}

// Allow for rounding along the normal. A large translation parallel to a surface
// should not push the ray past nearby blockers. Depth reconstruction is handled at the caller.
vec3 traceOffset(vec3 position, vec3 geometric, vec3 direction)
{
    float error = max(TraceEpsilon, dot(abs(position), abs(geometric)) * 9.53674316e-7);
    return position + geometric * (dot(geometric, direction) >= 0.0 ? error : -error);
}

// Aims `light` from `origin`, the biased start of its shadow ray at `position`, and returns the
// reach of that ray, which stops just short of a punctual light.
float traceLightSegment(vec3 position, vec3 origin, inout TraceLightSample light)
{
    if (light.distance >= 1e30)
        return light.distance;
    vec3  delta    = light.direction * light.distance - (origin - position);
    float distance = max(length(delta), 1e-6);
    light.direction = delta / distance;
    return uintBitsToFloat(floatBitsToUint(distance) - 16u);
}

// Returns the reach of a ray from `origin` that stops short of an emitter `distance` away. The hit
// distance of the emitter rounds with the coordinates of the segment as well as with its length: a
// ray that stops a few units in the last place before it often meets it, and loses its light.
float traceEmitterReach(vec3 origin, float distance)
{
    vec3  span  = abs(origin);
    float error = max(distance * 1e-5, max(span.x, max(span.y, span.z)) * 9.53674316e-7);
    return max(distance - error, 0.0);
}

// Keep the target relative to the receiver, even after shifting the ray origin.
bool traceMeshVisible(vec3 position, vec3 geometric, vec3 delta)
{
    vec3  origin   = traceOffset(position, geometric, delta);
    vec3  ray      = delta - (origin - position);
    float distance = length(ray);
    return distance <= 1e-6 || !traceAny(origin, ray / distance, traceEmitterReach(origin, distance));
}

// Edge of the closed form of a polygon's irradiance, over 2 Pi, between two unit directions. The arc over
// its sine is the fit of Heitz et al., "Real-Time Polygonal-Light Shading with Linearly Transformed
// Cosines" (2016).
vec3 traceArc(vec3 from, vec3 to)
{
    float x = dot(from, to);
    float y = abs(x);
    float v = (0.8543985 + (0.4965155 + 0.0145206 * y) * y) / (3.4175940 + (4.1616724 + y) * y);
    return cross(from, to) * (x > 0.0 ? v : 0.5 * inversesqrt(max(1.0 - x * x, 1e-7)) - v);
}

// Analytic averaging requires uniform emission and the same visible region
// as the point sampler. Use the point estimator when geometry clips the
// emitter or emission and coverage vary across its surface.
bool traceTriangleNear(uint light, vec3 geometric, vec3 a, vec3 ab, vec3 ac)
{
    vec3 toCenter = a + (ab + ac) / 3.0;
    float longest = max(dot(ab, ab), max(dot(ac, ac), dot(ab - ac, ab - ac)));
    if (dot(toCenter, toCenter) >= longest)
        return false;
    float h = dot(a, geometric);
    if (h + min(0.0, min(dot(ab, geometric), dot(ac, geometric))) < 0.0)
        return false;
    uint flags = floatBitsToUint(traceEmissive(light * 5u + 2u).w);
    uint material = floatBitsToUint(traceEmissive(light * 5u + 1u).w);
    return (flags & TraceMaterialAlpha) == 0u && traceMaterialTextures(material).w == 0u;
}

// A clipped vertex can coincide with the receiver. Its zero direction contributes no arc.
vec3 traceArcDirection(vec3 v)
{
    return v * inversesqrt(max(dot(v, v), 1e-20));
}

// Returns the irradiance over Pi that a triangle of unit radiance and area `area` sends to a point of
// normal `normal`, per unit of its area above the horizon of the point: the mean over these points of
// cos cos' / (Pi d^2). A shadow ray toward one of them is then the only random part left (Heitz et
// al., "Combining Analytic Direct Illumination and Stochastic Shadows", 2018).
float traceTriangleLight(vec3 position, vec3 normal, vec3 a, vec3 b, vec3 c, float area)
{
    vec3 corners[3] = vec3[3](a - position, b - position, c - position);
    vec3 heights    = vec3(dot(corners[0], normal), dot(corners[1], normal), dot(corners[2], normal));
    if (max(heights.x, max(heights.y, heights.z)) <= 0.0 || area <= 0.0)
        return 0.0;

    vec3 sum   = vec3(0.0);
    vec3 enter = vec3(0.0);
    vec3 leave = vec3(0.0);
    for (uint i = 0u; i < 3u; i++)
    {
        uint  j = i == 2u ? 0u : i + 1u;
        float from = heights[i], to = heights[j];
        if (from <= 0.0 && to <= 0.0)
            continue;
        vec3 crossing = mix(corners[i], corners[j], from / (from - to));
        vec3 first = corners[i], last = corners[j];
        if (from <= 0.0)
            first = enter = crossing;
        if (to <= 0.0)
            last = leave = crossing;
        sum += traceArc(traceArcDirection(first), traceArcDirection(last));
    }

    // Close the outline along the horizon, and leave out the corner it cuts.
    float above = 1.0;
    float low   = min(heights.x, min(heights.y, heights.z));
    if (low <= 0.0)
    {
        sum += traceArc(traceArcDirection(leave), traceArcDirection(enter));
        vec3  up    = max(heights, 0.0);
        vec3  under = max(-heights, 0.0);
        uint  count = uint(heights.x > 0.0) + uint(heights.y > 0.0) + uint(heights.z > 0.0);
        float apex  = count == 1u ? up.x + up.y + up.z : under.x + under.y + under.z;
        vec3  base  = count == 1u ? under : up;
        vec3  part  = apex / (apex + base);
        bvec3 own   = count == 1u ? greaterThan(heights, vec3(0.0)) : lessThanEqual(heights, vec3(0.0));
        float cut   = (own.x ? 1.0 : part.x) * (own.y ? 1.0 : part.y) * (own.z ? 1.0 : part.z);
        above = count == 1u ? cut : 1.0 - cut;
    }

    return abs(dot(sum, normal)) / max(area * above, 1e-12);
}

// Whether the emissive pass lights the surfaces of the image, and the probe atlas leaves this light
// out. A hit has no such pass: it samples the emitters with `traceMeshIrradiance`.
bool traceEmittersLit()
{
    return traceFrame.counts.x != 0u && (traceFrame.counts.w & TraceFrameEmittersLit) != 0u;
}

// Irradiance the emissive triangles send to a point of normal `normal`, through one shadow ray.
// Draw `draws` points by power and keep one in proportion to its unshadowed light. A draw costs no
// ray: a hit whose light is averaged with many others needs few, one that the image shows alone
// needs more, or the strips nearest to it are seldom among them.
vec3 traceMeshIrradiance(vec3 position, vec3 geometric, vec3 normal, uint draws, inout TraceRandom random, float receiverArea)
{
    vec3  chosen    = vec3(0.0);
    vec3  point     = vec3(0.0);
    float target    = 0.0;
    float sum       = 0.0;
    for (uint i = 0u; i < draws; i++)
    {
        vec3 weights;
        uint light = traceChooseEmissive(random, weights, i, draws);
        if (light == TraceNone)
            return vec3(0.0);
        float u = traceNext(random);
        uint flags = floatBitsToUint(traceEmissive(light * 5u + 2u).w);
        if ((flags & TraceMaterialUnlit) != 0u)
            continue;
        vec3 a = traceEmissiveOrigin(light, position);
        vec3 ab = traceEmissiveEdge(light, 1u);
        vec3 ac = traceEmissiveEdge(light, 2u);
        float area = traceEmissive(light * 5u).w;
        vec3 toLight = a + ab * weights.y + ac * weights.z;
        float square = max(dot(toLight, toLight), 1e-12);
        vec3 l = toLight * inversesqrt(square);
        float receiver = dot(normal, l);
        float source = -dot(normalize(cross(ab, ac)), l);
        if ((flags & TraceMaterialDoubleSided) != 0u)
            source = abs(source);
        if (receiver <= 0.0 || source <= 0.0 || dot(geometric, l) <= 0.0)
            continue;
        float geometry = traceTriangleNear(light, geometric, a, ab, ac)
                       ? TracePi * traceTriangleLight(vec3(0), normal, a, a + ab, a + ac, area)
                       : receiver * source / square;
        // A diffuse cache entry represents an area, even for a point-like
        // emitter. Reciprocity bounds its mean form factor by the ratio of
        // emitter to receiver area. Point samples have no such restriction.
        if (receiverArea > 0.0)
            geometry = min(geometry, TracePi / receiverArea);
        geometry *= area / traceLightProbability(light);
        vec3 value = traceEmissiveRadiance(light, weights, true) * geometry;
        float weight = dot(value, vec3(0.2126, 0.7152, 0.0722));
        // Keep invalid proposals out of the resampling sum.
        if (!(weight > 0.0) || isinf(weight))
            continue;
        sum += weight;
        if (u * sum < weight)
        {
            chosen = value;
            target = weight;
            point  = toLight;
        }
    }

    if (target <= 0.0 || !traceMeshVisible(position, geometric, point))
        return vec3(0.0);
    return chosen * (sum / (target * float(draws)));
}

vec3 traceMeshIrradiance(vec3 position, vec3 geometric, vec3 normal, uint draws, inout TraceRandom random)
{
    return traceMeshIrradiance(position, geometric, normal, draws, random, 0.0);
}

// Returns the positive view depth of world point `position`.
float traceViewDepth(vec3 position)
{
    vec4 clip = traceFrame.viewProjection * vec4(position, 1.0);
    return traceFrame.lens.y == 0.0 ? clip.w : traceFrame.lens.x + (clip.z * 0.5 + 0.5) * traceFrame.lens.y;
}

// Returns the unit direction from world point `position` toward the camera.
vec3 traceTowardCamera(vec3 position)
{
    mat4 toClip = traceFrame.viewProjection;
    return normalize(traceFrame.lens.y == 0.0 ? traceFrame.cameraPosition.xyz - position
                                              : -vec3(toClip[0][2], toClip[1][2], toClip[2][2]));
}

// Returns the primary ray through the given pixel coordinates.
void traceCameraRay(vec2 pixel, out vec3 origin, out vec3 direction)
{
    vec2 ndc  = pixel / vec2(passParams.xy) * 2.0 - 1.0;
    vec4 near = traceFrame.inverseViewProjection * vec4(ndc, -1.0, 1.0);
    vec4 far  = traceFrame.inverseViewProjection * vec4(ndc, 1.0, 1.0);
    origin    = near.xyz / near.w;
    direction = normalize(far.xyz / far.w - origin);
}
