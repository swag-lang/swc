// Decoding of the packed cluster pages of the page pool (std.prism.099), inserted before the
// stages that read them: the vertex stage of the indexed draws of clusters (forward.vert with
// CLUSTER_PAGES), the mesh stage, and the software rasterization, hardware tail and resolve of
// the visibility buffer. Prism.ClusterPage writes the pages and states their layout; its CPU
// decode computes the same floats.
//
// A page lies in the words of its chunk, at a word `page`. A corner address names one corner of
// one page: the page above `ClusterPageCornerBits` bits, the corner in them. An indexed draw of a
// cluster takes the corner address of its first corner as its vertex offset, over indices that
// count its corners from zero, so that `gl_VertexIndex` is the corner address of each vertex.

PRISM_BUFFER(ClusterPageWords) { uint words[]; } PRISM_BUFFER_INSTANCE(prismClusterPages);

#define CLUSTER_PAGE_WORD(entry_, index_) prismBuffer(prismClusterPages, entry_).words[index_]

const uint ClusterPageCornerBits = 10u;
const uint ClusterPageCornerMask = (1u << ClusterPageCornerBits) - 1u;

// Flags of the layout word, above five bits for each position axis and texture coordinate.
const uint ClusterPageTangents    = 1u << 25u;
const uint ClusterPageWideIndices = 1u << 26u;
const uint ClusterPageColors      = 1u << 27u;

// Words of the head (Prism.ClusterPageHead).
const uint ClusterPageCounts      = 0u;
const uint ClusterPageLayout      = 1u;
const uint ClusterPageVertexBits  = 2u;
const uint ClusterPageExponents   = 3u;
const uint ClusterPagePositionMin = 4u;
const uint ClusterPageTexCoordMin = 7u;
const uint ClusterPageIndexStart  = 9u;
const uint ClusterPageVertexStart = 10u;
const uint ClusterPageExtraStart  = 11u;

// One vertex of a page, as the first vertex stream holds it (Prism.Vertex).
struct ClusterPageVertex
{
    vec3 position;
    vec3 normal;
    vec2 texCoord;
    vec4 tangent;
};

uint clusterPageWord(uint entry, uint page, uint word)
{
    return CLUSTER_PAGE_WORD(entry, page + word);
}

// Returns the `count` bits from bit `offset` of the words of `entry`, at most 32.
uint clusterPageBits(uint entry, uint offset, uint count)
{
    if (count == 0u)
        return 0u;

    uint word  = offset >> 5u;
    uint shift = offset & 31u;
    uint value = CLUSTER_PAGE_WORD(entry, word) >> shift;
    if (shift + count > 32u)
        value |= CLUSTER_PAGE_WORD(entry, word + 1u) << (32u - shift);
    return count == 32u ? value : value & ((1u << count) - 1u);
}

// Returns the triangles of the page.
uint clusterPageTriangles(uint entry, uint page)
{
    return clusterPageWord(entry, page, ClusterPageCounts) >> 16u;
}

// Returns the vertex of corner `corner` of the page.
uint clusterPageIndex(uint entry, uint page, uint corner)
{
    uint first = page + clusterPageWord(entry, page, ClusterPageIndexStart);
    if ((clusterPageWord(entry, page, ClusterPageLayout) & ClusterPageWideIndices) != 0u)
        return (CLUSTER_PAGE_WORD(entry, first + corner / 2u) >> ((corner & 1u) * 16u)) & 0xFFFFu;
    return (CLUSTER_PAGE_WORD(entry, first + corner / 4u) >> ((corner & 3u) * 8u)) & 0xFFu;
}

// Returns the float 2^exponent, exactly.
float clusterPagePower(int exponent)
{
    return uintBitsToFloat(uint(exponent + 127) << 23u);
}

// Returns the signed exponent in the byte of `exponents` from bit `shift`.
int clusterPageExponent(uint exponents, uint shift)
{
    return int(exponents << (24u - shift)) >> 24;
}

// Returns the unit direction of the octahedral coordinates `u` and `v` of `bits` each.
vec3 clusterPageDirection(uint u, uint v, uint bits)
{
    float scale = float((1u << bits) - 1u);
    float x     = float(u) / scale * 2.0 - 1.0;
    float y     = float(v) / scale * 2.0 - 1.0;
    float z     = 1.0 - abs(x) - abs(y);
    float t     = max(-z, 0.0);
    x += x >= 0.0 ? -t : t;
    y += y >= 0.0 ? -t : t;
    return normalize(vec3(x, y, z));
}

// Returns the position of vertex `vertex` of the page, and in `offset` the bit after it.
vec3 clusterPagePosition(uint entry, uint page, uint vertex, out uint offset)
{
    uint  pageLayout = clusterPageWord(entry, page, ClusterPageLayout);
    uint  bits       = clusterPageWord(entry, page, ClusterPageVertexBits) & 0xFFFFu;
    float gridStep   = clusterPagePower(clusterPageExponent(clusterPageWord(entry, page, ClusterPageExponents), 0u));
    offset = (page + clusterPageWord(entry, page, ClusterPageVertexStart)) * 32u + vertex * bits;

    vec3 result;
    for (uint axis = 0u; axis < 3u; ++axis)
    {
        uint count = (pageLayout >> (axis * 5u)) & 31u;
        int  grid  = int(clusterPageWord(entry, page, ClusterPagePositionMin + axis)) + int(clusterPageBits(entry, offset, count));
        result[axis] = float(grid) * gridStep;
        offset += count;
    }

    return result;
}

// Returns vertex `vertex` of the page.
ClusterPageVertex clusterPageVertex(uint entry, uint page, uint vertex)
{
    uint pageLayout = clusterPageWord(entry, page, ClusterPageLayout);
    uint bits       = clusterPageWord(entry, page, ClusterPageVertexBits);
    uint exponents  = clusterPageWord(entry, page, ClusterPageExponents);
    uint normal     = (bits >> 16u) & 0xFFu;
    uint tangent    = bits >> 24u;
    uint offset;

    ClusterPageVertex result;
    result.position = clusterPagePosition(entry, page, vertex, offset);

    uint normalU = clusterPageBits(entry, offset, normal);
    uint normalV = clusterPageBits(entry, offset + normal, normal);
    result.normal = clusterPageDirection(normalU, normalV, normal);
    offset += normal * 2u;

    result.tangent = vec4(0.0);
    if ((pageLayout & ClusterPageTangents) != 0u)
    {
        uint  tangentU   = clusterPageBits(entry, offset, tangent);
        uint  tangentV   = clusterPageBits(entry, offset + tangent, tangent);
        float handedness = clusterPageBits(entry, offset + tangent * 2u, 1u) != 0u ? -1.0 : 1.0;
        result.tangent = vec4(clusterPageDirection(tangentU, tangentV, tangent), handedness);
        offset += tangent * 2u + 1u;
    }

    float texCoordStep = clusterPagePower(clusterPageExponent(exponents, 8u));
    for (uint axis = 0u; axis < 2u; ++axis)
    {
        uint count = (pageLayout >> (15u + axis * 5u)) & 31u;
        int  grid  = int(clusterPageWord(entry, page, ClusterPageTexCoordMin + axis)) + int(clusterPageBits(entry, offset, count));
        result.texCoord[axis] = float(grid) * texCoordStep;
        offset += count;
    }

    return result;
}

// Returns the position of corner `corner` of the page whose corner address is `address`, the
// corner counted past that of the address.
vec3 clusterPageCornerPosition(uint entry, uint address, uint corner)
{
    uint page = address >> ClusterPageCornerBits;
    uint offset;
    return clusterPagePosition(entry, page, clusterPageIndex(entry, page, (address & ClusterPageCornerMask) + corner), offset);
}

// Returns the floats of one vertex of the second stream of the page.
uint clusterPageExtraFloats(uint entry, uint page)
{
    uint pageLayout = clusterPageWord(entry, page, ClusterPageLayout);
    return ((pageLayout >> 29u) & 3u) * 2u + ((pageLayout & ClusterPageColors) != 0u ? 4u : 0u);
}

// Returns float `index` of vertex `vertex` of the second stream of the page.
float clusterPageExtra(uint entry, uint page, uint vertex, uint index)
{
    uint first = page + clusterPageWord(entry, page, ClusterPageExtraStart);
    return uintBitsToFloat(CLUSTER_PAGE_WORD(entry, first + vertex * clusterPageExtraFloats(entry, page) + index));
}

vec2 clusterPageExtra2(uint entry, uint page, uint vertex, uint index)
{
    return vec2(clusterPageExtra(entry, page, vertex, index), clusterPageExtra(entry, page, vertex, index + 1u));
}

vec4 clusterPageExtra4(uint entry, uint page, uint vertex, uint index)
{
    return vec4(clusterPageExtra2(entry, page, vertex, index), clusterPageExtra2(entry, page, vertex, index + 2u));
}
