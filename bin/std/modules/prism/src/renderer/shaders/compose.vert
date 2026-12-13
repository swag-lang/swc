#version 450

layout(std140) uniform Composition
{
    vec4 region;
};

out vec2 uv;

void main()
{
    const vec2 corners[6] = vec2[6](vec2(0, 0), vec2(1, 0), vec2(0, 1),
                                     vec2(0, 1), vec2(1, 0), vec2(1, 1));
    uv = corners[gl_VertexIndex];
    gl_Position = vec4(region.xy + uv * region.zw, 0.0, 1.0);
}
