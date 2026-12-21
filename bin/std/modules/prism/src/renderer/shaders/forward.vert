// Vertex stage of every forward pass. The depth prepass and the shading pass that tests depth
// for equality compute the position with the same code, which `invariant` keeps bit for bit.
// The G-buffer pass also places the vertex where the previous frame drew it, without jitter, for
// the motion of its surface.

#ifdef CLUSTER_PAGES
// A cluster of the page pool reads its vertex from its packed page (clusterpage.glsl): the
// vertex index of its indexed draw is the corner address of the vertex, the push constants name
// the storage entry of its chunk (Prism.PagedConstants).
vec3 inPosition;
vec3 inNormal;
vec2 inTexCoord0;
vec4 inTangent;
vec2 inTexCoord1;
vec2 inTexCoord2;
vec2 inTexCoord3;
vec4 inColor;

void loadClusterVertex()
{
    uint entry  = prismPush.clusterPages.x;
    uint page   = uint(gl_VertexIndex) >> ClusterPageCornerBits;
    uint vertex = clusterPageIndex(entry, page, uint(gl_VertexIndex) & ClusterPageCornerMask);
#ifdef PRISM_DEPTH_ONLY
    uint offset;
    inPosition = clusterPagePosition(entry, page, vertex, offset);
#else
    ClusterPageVertex decoded = clusterPageVertex(entry, page, vertex);
    inPosition  = decoded.position;
    inNormal    = decoded.normal;
    inTexCoord0 = decoded.texCoord;
    inTangent   = decoded.tangent;
#if TEXCOORD_SETS > 1
    inTexCoord1 = clusterPageExtra2(entry, page, vertex, 0u);
#endif
#if TEXCOORD_SETS > 2
    inTexCoord2 = clusterPageExtra2(entry, page, vertex, 2u);
#endif
#if TEXCOORD_SETS > 3
    inTexCoord3 = clusterPageExtra2(entry, page, vertex, 4u);
#endif
#ifdef HAS_VERTEX_COLOR
    inColor = clusterPageExtra4(entry, page, vertex, 2u * uint(TEXCOORD_SETS - 1));
#endif
#endif
}
#else
layout(location = 0) in vec3 inPosition;
layout(location = 1) in vec3 inNormal;
layout(location = 2) in vec2 inTexCoord0;
layout(location = 3) in vec4 inTangent;
#if TEXCOORD_SETS > 1
layout(location = 4) in vec2 inTexCoord1;
#endif
#if TEXCOORD_SETS > 2
layout(location = 5) in vec2 inTexCoord2;
#endif
#if TEXCOORD_SETS > 3
layout(location = 6) in vec2 inTexCoord3;
#endif
#ifdef HAS_VERTEX_COLOR
layout(location = 7) in vec4 inColor;
#endif
#endif

invariant gl_Position;

#ifndef PRISM_DEPTH_ONLY
VARYING(0) out vec3 worldPosition;
VARYING(1) out vec3 worldNormal;
VARYING(2) out vec4 worldTangent;
VARYING(3) out vec2 texCoord0;
#if TEXCOORD_SETS > 1
VARYING(4) out vec2 texCoord1;
#endif
#if TEXCOORD_SETS > 2
VARYING(5) out vec2 texCoord2;
#endif
#if TEXCOORD_SETS > 3
VARYING(6) out vec2 texCoord3;
#endif
#ifdef HAS_VERTEX_COLOR
VARYING(7) out vec4 vertexColor;
#endif
#ifdef PASS_GBUFFER
// The model transform the previous frame drew each instance with, by instance slot, as the draw
// table is indexed: the draws of one primitive merge into one instanced draw.
PRISM_BUFFER(PreviousTransforms) { mat4 models[]; } PRISM_BUFFER_INSTANCE(prismPreviousTransforms);
#define previousModel prismBuffer(prismPreviousTransforms, prismFrame.previousTransforms.x).models[prismDrawInstance]

VARYING(8) out vec4 currentClip;
VARYING(9) out vec4 previousClip;
#endif
#if defined(GBUFFER_VISIBILITY) && defined(CLUSTER_PAGES)
layout(location = 14) flat out uvec2 visibilityCorner;
#elif defined(PASS_VISIBILITY) || defined(GBUFFER_VISIBILITY)
// The draw of the vertex as the visibility buffer names it: its position in the pass, past the
// first instance of an instanced draw.
layout(location = 14) flat out uint visibilityDraw;
#endif

#endif

void main()
{
#ifdef CLUSTER_PAGES
    loadClusterVertex();
#endif
#ifndef PRISM_DEPTH_ONLY
    prismDrawInstance = drawInstance();
#endif
    DrawRecord draw   = drawRecord();
#ifdef DEFORMED
    ivec4 range = deformationRange(draw);
#endif
    vec3 position = inPosition;
    vec3 normal   = inNormal;
    vec3 tangent  = inTangent.xyz;
    float handedness = inTangent.w;
#ifdef PASS_GBUFFER
    vec3 previousPosition = inPosition;
#ifdef DEFORMED
    vec3 previousNormal  = inNormal;
    vec3 previousTangent = inTangent.xyz;
    deformPreviousVertex(range, previousPosition, previousNormal, previousTangent);
#endif
#endif
#ifdef DEFORMED
    handedness *= deformVertex(range, position, normal, tangent);
#endif
    vec4 world    = draw.model * vec4(position, 1.0);
#if defined(PASS_SHADOW) || defined(PASS_SHADOW_FILTER)
    // A caster drawn at a coarser level of detail than the camera's may lie in front of the
    // surface it stands for by the error of its level: it moves that far away from the light, the
    // way depth grows in the view (the direction of growing w in a perspective view, of growing z
    // in an orthographic one), so that it does not shadow the finer receiver it approximates.
    // A negative offset marks the indirect draws of a bucket of the GPU cluster cut: the distance
    // of each draw lies that many words after its instance slot (Prism.ShadowClusterBucket).
    float casterOffset = prismPush.casterOffset;
    if (casterOffset < 0.0)
        casterOffset = uintBitsToFloat(prismBuffer(prismDrawSlots, prismPush.drawSlots).slots[prismPush.drawIndex + uint(-casterOffset) + uint(gl_InstanceIndex)]);
    if (casterOffset != 0.0)
    {
        vec3 away = vec3(viewProjection[0][3], viewProjection[1][3], viewProjection[2][3]);
        if (dot(away, away) == 0.0)
            away = vec3(viewProjection[0][2], viewProjection[1][2], viewProjection[2][2]);
        world.xyz += normalize(away) * casterOffset;
    }
#endif
#ifndef PRISM_DEPTH_ONLY
    worldPosition = world.xyz;
    worldNormal   = mat3(draw.normalMatrix) * normal;
    worldTangent  = vec4(mat3(draw.model) * tangent, handedness);
#ifdef MIRRORED_INSTANCE
    // A reflection flips the handedness of the transformed tangent frame.
    worldTangent.w = -worldTangent.w;
#endif
    texCoord0     = inTexCoord0;
#if TEXCOORD_SETS > 1
    texCoord1 = inTexCoord1;
#endif
#if TEXCOORD_SETS > 2
    texCoord2 = inTexCoord2;
#endif
#if TEXCOORD_SETS > 3
    texCoord3 = inTexCoord3;
#endif
#ifdef HAS_VERTEX_COLOR
    vertexColor = inColor;
#endif
#endif
    gl_Position = viewProjection * world;
#if defined(GBUFFER_VISIBILITY) && defined(CLUSTER_PAGES)
    // The indexed page stream counts corners consecutively. Any provoking
    // vertex identifies its triangle, without a primitive ID from the rasterizer.
    visibilityCorner = uvec2(prismPush.visibilityDraw + uint(gl_InstanceIndex), uint(gl_VertexIndex) & ClusterPageCornerMask);
#elif defined(PASS_VISIBILITY) || defined(GBUFFER_VISIBILITY)
    visibilityDraw = prismPush.visibilityDraw + uint(gl_InstanceIndex);
#endif
#ifdef PASS_GBUFFER
    currentClip  = unjitteredViewProjection * world;
    previousClip = previousViewProjection * (previousModel * vec4(previousPosition, 1.0));
#endif
}
