// Vertex stage of every forward pass. The depth prepass and the shading pass that tests depth
// for equality compute the position with the same code, which `invariant` keeps bit for bit.
// The G-buffer pass also places the vertex where the previous frame drew it, without jitter, for
// the motion of its surface.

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

invariant gl_Position;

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
BLOCK(0, 8) uniform Temporal
{
    mat4 unjitteredViewProjection;     // World to clip of this frame, without jitter.
    mat4 previousViewProjection;       // World to clip of the previous frame, without jitter.
};

BLOCK(2, 2) uniform PreviousDraw
{
    mat4 previousModel;                // Model transform the previous frame drew the instance with.
};

VARYING(8) out vec4 currentClip;
VARYING(9) out vec4 previousClip;
#endif

void main()
{
    vec3 position = inPosition;
    vec3 normal   = inNormal;
    vec3 tangent  = inTangent.xyz;
#ifdef PASS_GBUFFER
    vec3 previousPosition = inPosition;
#ifdef DEFORMED
    vec3 previousNormal  = inNormal;
    vec3 previousTangent = inTangent.xyz;
    deformPreviousVertex(previousPosition, previousNormal, previousTangent);
#endif
#endif
#ifdef DEFORMED
    deformVertex(position, normal, tangent);
#endif
    DrawRecord draw = drawRecord();
    vec4 world    = draw.model * vec4(position, 1.0);
    worldPosition = world.xyz;
    worldNormal   = mat3(draw.normalMatrix) * normal;
    worldTangent  = vec4(mat3(draw.model) * tangent, inTangent.w);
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
    gl_Position = viewProjection * world;
#ifdef PASS_GBUFFER
    currentClip  = unjitteredViewProjection * world;
    previousClip = previousViewProjection * (previousModel * vec4(previousPosition, 1.0));
#endif
}
