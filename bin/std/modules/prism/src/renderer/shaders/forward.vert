#version 330 core

layout(std140) uniform Frame
{
    mat4 viewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;
    vec4 lightColor;
    vec4 skyColor;
    vec4 groundColor;
    vec4 exposure;
};

layout(std140) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};

layout(location = 0) in vec3 inPosition;
layout(location = 1) in vec3 inNormal;
layout(location = 2) in vec2 inTexCoord;
layout(location = 3) in vec4 inTangent;
layout(location = 4) in vec2 inTexCoord1;

out vec3 worldPosition;
out vec3 worldNormal;
out vec4 worldTangent;
out vec2 texCoord;
out vec2 texCoord1;

void main()
{
    vec4 world    = model * vec4(inPosition, 1.0);
    worldPosition = world.xyz;
    worldNormal   = mat3(normalMatrix) * inNormal;
    worldTangent  = vec4(mat3(model) * inTangent.xyz, inTangent.w);
    texCoord      = inTexCoord;
    texCoord1     = inTexCoord1;
    gl_Position   = viewProjection * world;
}
