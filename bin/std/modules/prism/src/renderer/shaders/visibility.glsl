// Reconstruction of the surface of one pixel of the visibility buffer (std.prism.028), inserted
// in the resolve permutations of the forward fragment stage after the prelude.
//
// The visibility pass stores, at each pixel, the position of the nearest draw in the pass and the
// triangle of that draw (Prism.VisibilityPass). The resolve fetches the three vertices of the
// triangle from the storage entries of its primitive, rebuilds the perspective-correct
// barycentrics of the pixel center and their screen derivatives, and fills the inputs the forward
// stage would have interpolated. The material functions then shade it unchanged: their texture
// reads take the analytic gradients instead of those of the pixel quad, whose neighbours may lie
// on other triangles, and their material record is the one of the pixel's draw.

// What the resolve reads of one draw of the visibility pass, as Prism.VisibilityDraw packs it.
struct VisibilityDraw
{
    uint instance;      // Draw record of its instance.
    uint material;      // Material record.
    uint vertices;      // Buffer table entries of the first vertex stream, of the indices and of the second stream.
    uint indices;
    uint extras;
    uint extraStride;   // Floats per vertex of the second stream.
    uint group;         // Resolve permutation that shades it, zero when the forward pass does.
    uint unused;
};

PRISM_BUFFER(VisibilityDraws) { VisibilityDraw draws[]; } PRISM_BUFFER_INSTANCE(prismVisibilityDraws);
PRISM_BUFFER(VisibilityFloats) { float values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityFloats);
PRISM_BUFFER(VisibilityIndices) { uint values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityIndices);

// Floats of one vertex of the first stream: position, normal, first coordinates, tangent.
const uint VisibilityVertexFloats = 12u;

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

// Fills the surface inputs of the forward stage from the visibility buffer at this pixel.
// Returns false when no draw covers the pixel or another permutation shades its draw.
bool resolveVisibility()
{
    uvec2 stored = texelFetch(prismUTexture2D(prismPush.visibility.x), ivec2(gl_FragCoord.xy), 0).rg;
    if (stored.x == 0u)
        return false;

    // The draw position is stored plus one, above the bit of the face seen.
    uint           position = (stored.x >> 1) - 1u;
    VisibilityDraw draw     = prismBuffer(prismVisibilityDraws, prismPush.visibility.y).draws[position];
    if (draw.group != prismPush.visibility.z)
        return false;

    resolveMaterial    = draw.material;
    resolveFrontFacing = (stored.x & 1u) != 0u;

    DrawRecord record = prismBuffer(prismDrawTables, prismPush.drawTable).records[draw.instance];
    uint       first  = stored.y * 3u;
    uvec3      corner = uvec3(prismBuffer(prismVisibilityIndices, draw.indices).values[first],
                              prismBuffer(prismVisibilityIndices, draw.indices).values[first + 1u],
                              prismBuffer(prismVisibilityIndices, draw.indices).values[first + 2u]);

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
