#version 450

// Copies the resolved scene behind the glass into the source of transmission, the uncovered samples
// filled with the background radiance.

layout(std140) uniform Copy
{
    vec4 background;     // Linear, pre-exposed radiance under uncovered samples.
};

uniform sampler2D sceneColor;

out vec4 fragment;

void main()
{
    vec4 scene = texelFetch(sceneColor, ivec2(gl_FragCoord.xy), 0);
    fragment   = vec4(scene.rgb + (1.0 - clamp(scene.a, 0.0, 1.0)) * background.rgb, 1.0);
}
