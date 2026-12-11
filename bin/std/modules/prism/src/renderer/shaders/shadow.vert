#version 330 core

// Draws shadow casters into one view of the shadow atlas: depth only.

layout(std140) uniform ShadowView
{
    mat4 viewProjection;     // World to the clip space of the light view.
};

layout(std140) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};

layout(location = 0) in vec3 inPosition;

void main()
{
    gl_Position = viewProjection * (model * vec4(inPosition, 1.0));
}
