// Reconstruction of the surface of one pixel of the visibility buffer (std.prism.028), inserted
// in the resolve permutations of the forward fragment stage after the prelude and
// visibilitydraws.glsl.
//
// The visibility pass stores, at each pixel, the nearest draw, as its position in the pass or the
// entry of an instance culled on the GPU, and the triangle of that draw (Prism.VisibilityPass); a
// software-rasterized frame names them in its 64-bit buffer instead (Prism.VisibilityRaster). The
// classification decodes them once per pixel (Prism.VisibilityTiles), and each resolve draws the
// tiles of its permutation alone. The resolve fetches the three vertices of the
// triangle from the storage entries of its primitive, or decodes them from the packed page of a
// cluster of the GPU cut (clusterpage.glsl), rebuilds the perspective-correct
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
vec3 resolveNormalX, resolveNormalY;  // Unoriented normals at the other lanes of each quad pair.
vec4 resolveTangentX, resolveTangentY;
vec3 resolveNormalDx, resolveNormalDy; // Differences of the final shaded normals.

#define MATERIAL_INDEX resolveMaterial

// Samples a map with the gradients of its coordinates, scaled by the level bias of the frame.
#define materialTexture(map, uv) textureGrad(map, uv, resolveUvDx * exp2(viewport.w), resolveUvDy * exp2(viewport.w))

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
    // The classification decoded the surface of the pixel (visibilityclassify.comp): the bucket
    // or draw record, the draw record of its instance, the first index of its triangle, then its
    // permutation above the bit of the face seen, zero where no resolve shades.
    uvec2 pixel = uvec2(gl_FragCoord.xy);
    if (any(greaterThanEqual(pixel, prismPush.visibilitySize.xy)))
        return false;

    uvec4 surface = prismBuffer(prismVisibilityDecoded, prismPush.visibility.x).pixels[pixel.y * prismPush.visibilitySize.x + pixel.x];
    if ((surface.w >> 1) != prismPush.visibility.z)
        return false;

    VisibilityDraw draw = prismBuffer(prismVisibilityDraws, prismPush.visibility.y).draws[surface.x];
    resolveFrontFacing  = (surface.w & 1u) != 0u;
    resolveMaterial     = draw.material;
    resolveInstance     = surface.y;

    // The first index of the triangle of a bucket of clusters is the corner address of its
    // first corner in the packed page of the cluster.
    DrawRecord record = drawRecord();
    uint       first  = surface.z;
    bool       paged  = draw.commands != 0u;
    uint       page   = first >> ClusterPageCornerBits;
    uvec3      corner;
    for (uint i = 0u; i < 3u; ++i)
    {
        corner[i] = paged ? clusterPageIndex(draw.vertices, page, (first & ClusterPageCornerMask) + i)
                          : prismBuffer(prismVisibilityWords, draw.indices).values[first + i];
    }

    vec3 positions[3];
    vec4 clips[3];
    vec3 normals[3];
    vec2 coordinates[3];
    vec4 tangents[3];
    for (int i = 0; i < 3; ++i)
    {
        ClusterPageVertex vertex;
        if (paged)
        {
            vertex = clusterPageVertex(draw.vertices, page, corner[i]);
        }
        else
        {
            uint base       = corner[i] * VisibilityVertexFloats;
            vertex.position = visibilityVec3(draw.vertices, base);
            vertex.normal   = visibilityVec3(draw.vertices, base + 3u);
            vertex.texCoord = visibilityVec2(draw.vertices, base + 6u);
            vertex.tangent  = visibilityVec4(draw.vertices, base + 8u);
        }

        WindBend bend  = windBend(prismFrame.wind, record.wind, record.model, vertex.position);
        vec4 world     = strictTransform(record.model, vec4(vertex.position + bend.offset, 1.0));
        positions[i]   = world.xyz;
        clips[i]       = strictTransform(viewProjection, world);
        if (record.wind.z + record.wind.w > 0.0)
        {
            vertex.normal = windNormal(bend, vertex.normal);
            vertex.tangent.xyz = windTangent(bend, vertex.tangent.xyz);
        }
        normals[i]     = drawNormal(record, vertex.normal);
        coordinates[i] = vertex.texCoord;
        float handedness = record.normalMatrix[1].w < 0.0 ? -vertex.tangent.w : vertex.tangent.w;
        tangents[i]    = vec4(mat3(record.model) * vertex.tangent.xyz, handedness);
    }

    vec3 faceNormal = cross(positions[1] - positions[0], positions[2] - positions[0]);
    if (!visibilityFiniteArea(faceNormal))
        return false;

#ifdef FLAT_NORMALS
    // Keep normalization finite for very small or very large triangles.
    float squaredArea = dot(faceNormal, faceNormal);
    if (squaredArea == 0.0 || isinf(squaredArea))
    {
        vec3 scale = abs(faceNormal);
        faceNormal /= max(scale.x, max(scale.y, scale.z));
    }
#endif

    vec2 ndc = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    vec2 quadStep = 1.0 - 2.0 * vec2(ivec2(gl_FragCoord.xy) & 1);
    VisibilityBarycentrics b = visibilityBarycentrics(clips[0], clips[1], clips[2], ndc, viewport.xy, quadStep);
    if (!b.valid)
        return false;

    vec3 normalDx;
    vec3 normalDy;
    vec4 tangentDx;
    vec4 tangentDy;
    VISIBILITY_INTERPOLATE(vec3, positions, b, worldPosition, resolvePositionDx, resolvePositionDy)
    VISIBILITY_INTERPOLATE(vec3, normals, b, worldNormal, normalDx, normalDy)
    VISIBILITY_INTERPOLATE(vec4, tangents, b, worldTangent, tangentDx, tangentDy)
    VISIBILITY_INTERPOLATE(vec2, coordinates, b, texCoord0, resolveTexCoordDx[0], resolveTexCoordDy[0])
    resolveFaceNormal = faceNormal;

    // Use the finite differences of the actual quad, including perspective
    // interpolation and the tangent frame of the draw at both ends.
    resolveNormalX = worldNormal + quadStep.x * normalDx;
    resolveNormalY = worldNormal + quadStep.y * normalDy;
    resolveTangentX = worldTangent + quadStep.x * tangentDx;
    resolveTangentY = worldTangent + quadStep.y * tangentDy;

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
        {
            extraCoordinates[set][i] = paged ? clusterPageExtra2(draw.vertices, page, corner[i], uint(set) * 2u)
                                             : visibilityVec2(draw.extras, base + uint(set) * 2u);
        }
#ifdef HAS_VERTEX_COLOR
        colors[i] = paged ? clusterPageExtra4(draw.vertices, page, corner[i], uint(TEXCOORD_SETS - 1) * 2u)
                          : visibilityVec4(draw.extras, base + uint(TEXCOORD_SETS - 1) * 2u);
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
