// Reconstruction of the surface of one pixel of the visibility buffer (std.prism.028), inserted
// in the resolve permutations of the forward fragment stage after the prelude and
// visibilitydraws.glsl.
//
// The visibility pass stores, at each pixel, the nearest draw, as its position in the pass or the
// entry of an instance culled on the GPU, and the triangle of that draw (Prism.VisibilityPass); a
// software-rasterized frame names them in its 64-bit buffer instead (Prism.VisibilityRaster). The resolve fetches the three vertices of the
// triangle from the storage entries of its primitive, rebuilds the perspective-correct
// barycentrics of the pixel center and their screen derivatives, and fills the inputs the forward
// stage would have interpolated. The material functions then shade it unchanged: their texture
// reads take the analytic gradients instead of those of the pixel quad, whose neighbours may lie
// on other triangles, and their material record is the one of the pixel's draw.

// The surface the forward stage would have interpolated (forward.frag).
vec3 worldPosition;
vec3 worldNormal;
vec4 worldTangent;
vec2 texCoord0;
#if TEXCOORD_SETS > 1
vec2 texCoord1;
#endif
#if TEXCOORD_SETS > 2
vec2 texCoord2;
#endif
#if TEXCOORD_SETS > 3
vec2 texCoord3;
#endif
#ifdef HAS_VERTEX_COLOR
vec4 vertexColor;
#endif

// What the material functions read in place of the derivatives of the pixel quad.
uint resolveMaterial;
bool resolveFrontFacing;
vec3 resolveFaceNormal;          // Normal of the triangle's plane, either side.
vec2 resolveTexCoordDx[4];       // Screen derivatives of each coordinate set, per pixel.
vec2 resolveTexCoordDy[4];
vec2 resolveUvDx;                // Derivatives of the coordinates the last map lookup computed.
vec2 resolveUvDy;
vec3 resolvePositionDx;          // Screen derivatives of the world position.
vec3 resolvePositionDy;
vec3 resolveNormalDx;            // Screen derivatives of the unit interpolated normal.
vec3 resolveNormalDy;
vec3 resolveMapNormalDx = vec3(0.0); // Screen derivatives a normal map adds to the normal it tilts.
vec3 resolveMapNormalDy = vec3(0.0);

#define MATERIAL_INDEX resolveMaterial

// Samples a map with the gradients of its coordinates, scaled by the level bias of the frame.
#define materialTexture(map, uv) textureGrad(map, uv, resolveUvDx * exp2(viewport.w), resolveUvDy * exp2(viewport.w))

// The barycentrics of a pixel in its triangle and their derivatives one pixel right and down.
struct VisibilityBarycentrics
{
    vec3 lambda;
    vec3 ddx;
    vec3 ddy;
};

// Returns the perspective-correct barycentrics at `ndc` of the triangle of clip positions `c0`,
// `c1` and `c2`, and their change over one pixel of a `size` view: the analytic derivatives of
// Schied and Dachsbacher, "Deferred Attribute Interpolation for Memory-Efficient Deferred
// Shading" (2015), as the visibility buffer of The Forge evaluates them.
VisibilityBarycentrics visibilityBarycentrics(vec4 c0, vec4 c1, vec4 c2, vec2 ndc, vec2 size)
{
    vec3 invW = 1.0 / vec3(c0.w, c1.w, c2.w);
    vec2 n0   = c0.xy * invW.x;
    vec2 n1   = c1.xy * invW.y;
    vec2 n2   = c2.xy * invW.z;

    float invDet = 1.0 / determinant(mat2(n2 - n1, n0 - n1));
    vec3  ddx    = vec3(n1.y - n2.y, n2.y - n0.y, n0.y - n1.y) * invDet * invW;
    vec3  ddy    = vec3(n2.x - n1.x, n0.x - n2.x, n1.x - n0.x) * invDet * invW;
    float ddxSum = dot(ddx, vec3(1.0));
    float ddySum = dot(ddy, vec3(1.0));

    vec2  delta      = ndc - n0;
    float interpInvW = invW.x + delta.x * ddxSum + delta.y * ddySum;
    float interpW    = 1.0 / interpInvW;

    VisibilityBarycentrics result;
    result.lambda.x = interpW * (invW.x + delta.x * ddx.x + delta.y * ddy.x);
    result.lambda.y = interpW * (delta.x * ddx.y + delta.y * ddy.y);
    result.lambda.z = interpW * (delta.x * ddx.z + delta.y * ddy.z);

    // One pixel spans two units of normalized device coordinates over the size of the view.
    vec2 pixel = 2.0 / size;
    ddx    *= pixel.x;
    ddy    *= pixel.y;
    ddxSum *= pixel.x;
    ddySum *= pixel.y;

    float interpWx = 1.0 / (interpInvW + ddxSum);
    float interpWy = 1.0 / (interpInvW + ddySum);
    result.ddx = interpWx * (result.lambda * interpInvW + ddx) - result.lambda;
    result.ddy = interpWy * (result.lambda * interpInvW + ddy) - result.lambda;
    return result;
}

float visibilityFloat(uint entry, uint index)
{
    return prismBuffer(prismVisibilityFloats, entry).values[index];
}

vec2 visibilityVec2(uint entry, uint index)
{
    return vec2(visibilityFloat(entry, index), visibilityFloat(entry, index + 1u));
}

vec3 visibilityVec3(uint entry, uint index)
{
    return vec3(visibilityFloat(entry, index), visibilityFloat(entry, index + 1u), visibilityFloat(entry, index + 2u));
}

vec4 visibilityVec4(uint entry, uint index)
{
    return vec4(visibilityVec3(entry, index), visibilityFloat(entry, index + 3u));
}

// Interpolates three values with the barycentrics, and gives their derivatives.
#define VISIBILITY_INTERPOLATE(type_, values_, b_, value_, dx_, dy_) \
    { \
        type_ v0_ = values_[0]; \
        type_ v1_ = values_[1]; \
        type_ v2_ = values_[2]; \
        value_ = v0_ * b_.lambda.x + v1_ * b_.lambda.y + v2_ * b_.lambda.z; \
        dx_    = v0_ * b_.ddx.x + v1_ * b_.ddx.y + v2_ * b_.ddx.z; \
        dy_    = v0_ * b_.ddy.x + v1_ * b_.ddy.y + v2_ * b_.ddy.z; \
    }

// Returns the bucket record of the instance or cluster drawn from the GPU's lists whose identifier
// past the CPU draws is `entry` (Prism.VisibilityPass), with its draw record and the first index
// of its draw. The second lists of occlusion repeat the identifiers of the first ones, past their
// entries; the buckets follow the CPU draws in the draws, in the order of their first
// identifiers, and a table gives the bucket of the first identifier of each block of
// VisibilityLookupBlock, from which the search walks the few buckets that start in the block. The slot of the entry follows the first slot of its bucket, and a cluster's first
// index is in the arguments of its draw.
VisibilityDraw visibilityCulledDraw(uint entry, out uint instance, out uint firstIndex)
{
    uvec4 culled = prismPush.visibilityCulled;
    uint  listed = entry >= culled.z ? entry - culled.z : entry;
    uint  base   = prismPush.visibility.w;
    uint  bucket = prismBuffer(prismVisibilityWords, culled.y).values[listed / VisibilityLookupBlock];
    while (bucket + 1u < culled.w && prismBuffer(prismVisibilityDraws, prismPush.visibility.y).draws[base + bucket + 1u].firstEntry <= listed)
        ++bucket;

    VisibilityDraw draw  = prismBuffer(prismVisibilityDraws, prismPush.visibility.y).draws[base + bucket];
    uint           index = entry - draw.firstEntry;
    instance   = prismBuffer(prismVisibilityWords, culled.x).values[draw.instance + index];
    firstIndex = draw.commands != 0u ? prismBuffer(prismVisibilityWords, culled.x).values[draw.commands + index * 5u + 2u] : 0u;
    return draw;
}

// Fills the surface inputs of the forward stage from the visibility buffer at this pixel.
// Returns false when no draw covers the pixel or another permutation shades its draw.
bool resolveVisibility()
{
    // A software-rasterized frame names the surface of each pixel in its 64-bit buffer
    // (visibilitydraws.glsl), unless the visibility texture holds it, as it holds the surfaces of
    // the other frames: the identifier stored plus one, above the bit of the face seen, then the
    // triangle.
    uint position;
    uint triangle;
    bool textured = true;
    if (prismPush.visibilityRaster.x != 0u)
    {
        ivec2 pixel  = ivec2(gl_FragCoord.xy);
        uvec2 stored = prismBuffer(prismVisibilityTexels, prismPush.visibilityRaster.x).texels[uint(pixel.y) * prismPush.visibilityRaster.z + uint(pixel.x)];
        if (stored.y == VisibilityEmpty)
            return false;

        if (stored.x != VisibilityCulled)
        {
            VisibilityTexel texel = visibilityTexel(stored.x, prismPush.visibilityRaster.y, prismPush.visibility.y,
                                                            prismPush.visibility.w, prismPush.visibilityRaster.w, prismPush.visibilityCulled.w,
                                                            prismPush.visibilityCulled.z);
            position           = texel.position;
            triangle           = texel.triangle;
            resolveFrontFacing = texel.front;
            textured           = false;
        }
    }

    if (textured)
    {
        uvec2 stored = texelFetch(prismUTexture2D(prismPush.visibility.x), ivec2(gl_FragCoord.xy), 0).rg;
        if (stored.x == 0u)
            return false;

        position           = (stored.x >> 1) - 1u;
        triangle           = stored.y;
        resolveFrontFacing = (stored.x & 1u) != 0u;
    }

    // The identifiers past the CPU draws name the instances culled on the GPU.
    VisibilityDraw draw;
    uint           instance;
    uint           firstIndex = 0u;
    if (position >= prismPush.visibility.w)
    {
        draw = visibilityCulledDraw(position - prismPush.visibility.w, instance, firstIndex);
    }
    else
    {
        draw     = prismBuffer(prismVisibilityDraws, prismPush.visibility.y).draws[position];
        instance = draw.instance;
    }

    if (draw.group != prismPush.visibility.z)
        return false;

    resolveMaterial = draw.material;

    DrawRecord record = prismBuffer(prismDrawTables, prismPush.drawTable).records[instance];
    uint       first  = firstIndex + triangle * 3u;
    uvec3      corner = uvec3(prismBuffer(prismVisibilityWords, draw.indices).values[first],
                              prismBuffer(prismVisibilityWords, draw.indices).values[first + 1u],
                              prismBuffer(prismVisibilityWords, draw.indices).values[first + 2u]);

    vec3 positions[3];
    vec4 clips[3];
    vec3 normals[3];
    vec2 coordinates[3];
    vec4 tangents[3];
    for (int i = 0; i < 3; ++i)
    {
        uint base      = corner[i] * VisibilityVertexFloats;
        vec4 world     = record.model * vec4(visibilityVec3(draw.vertices, base), 1.0);
        positions[i]   = world.xyz;
        clips[i]       = viewProjection * world;
        normals[i]     = mat3(record.normalMatrix) * visibilityVec3(draw.vertices, base + 3u);
        coordinates[i] = visibilityVec2(draw.vertices, base + 6u);
        vec4 tangent   = visibilityVec4(draw.vertices, base + 8u);
        tangents[i]    = vec4(mat3(record.model) * tangent.xyz, tangent.w);
    }

    vec2 ndc = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    VisibilityBarycentrics b = visibilityBarycentrics(clips[0], clips[1], clips[2], ndc, viewport.xy);

    vec3 normalDx;
    vec3 normalDy;
    vec4 tangentDx;
    vec4 tangentDy;
    VISIBILITY_INTERPOLATE(vec3, positions, b, worldPosition, resolvePositionDx, resolvePositionDy)
    VISIBILITY_INTERPOLATE(vec3, normals, b, worldNormal, normalDx, normalDy)
    VISIBILITY_INTERPOLATE(vec4, tangents, b, worldTangent, tangentDx, tangentDy)
    VISIBILITY_INTERPOLATE(vec2, coordinates, b, texCoord0, resolveTexCoordDx[0], resolveTexCoordDy[0])
#ifdef MIRRORED_INSTANCE
    worldTangent.w = -worldTangent.w;
#endif
    resolveFaceNormal = cross(positions[1] - positions[0], positions[2] - positions[0]);

    // The change of the unit normal, as the specular anti-aliasing measures it across the quad.
    float normalLength = max(length(worldNormal), 1e-8);
    vec3  unitNormal   = worldNormal / normalLength;
    resolveNormalDx = (normalDx - unitNormal * dot(unitNormal, normalDx)) / normalLength;
    resolveNormalDy = (normalDy - unitNormal * dot(unitNormal, normalDy)) / normalLength;
    if (!resolveFrontFacing)
    {
        resolveNormalDx = -resolveNormalDx;
        resolveNormalDy = -resolveNormalDy;
    }

    for (int set = 1; set < 4; ++set)
    {
        resolveTexCoordDx[set] = resolveTexCoordDx[0];
        resolveTexCoordDy[set] = resolveTexCoordDy[0];
    }

#if TEXCOORD_SETS > 1 || defined(HAS_VERTEX_COLOR)
    vec2 extraCoordinates[3][3];
    vec4 colors[3];
    for (int i = 0; i < 3; ++i)
    {
        uint base = corner[i] * draw.extraStride;
        for (int set = 0; set < TEXCOORD_SETS - 1; ++set)
            extraCoordinates[set][i] = visibilityVec2(draw.extras, base + uint(set) * 2u);
#ifdef HAS_VERTEX_COLOR
        colors[i] = visibilityVec4(draw.extras, base + uint(TEXCOORD_SETS - 1) * 2u);
#endif
    }
#if TEXCOORD_SETS > 1
    VISIBILITY_INTERPOLATE(vec2, extraCoordinates[0], b, texCoord1, resolveTexCoordDx[1], resolveTexCoordDy[1])
#endif
#if TEXCOORD_SETS > 2
    VISIBILITY_INTERPOLATE(vec2, extraCoordinates[1], b, texCoord2, resolveTexCoordDx[2], resolveTexCoordDy[2])
#endif
#if TEXCOORD_SETS > 3
    VISIBILITY_INTERPOLATE(vec2, extraCoordinates[2], b, texCoord3, resolveTexCoordDx[3], resolveTexCoordDy[3])
#endif
#ifdef HAS_VERTEX_COLOR
    vec4 colorDx;
    vec4 colorDy;
    VISIBILITY_INTERPOLATE(vec4, colors, b, vertexColor, colorDx, colorDy)
#endif
#endif
    return true;
}
