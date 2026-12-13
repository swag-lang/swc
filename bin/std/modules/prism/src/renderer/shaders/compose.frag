#version 450

uniform sampler2D viewColor;

in vec2 uv;
out vec4 fragment;

void main()
{
    fragment = texture(viewColor, uv);
}
