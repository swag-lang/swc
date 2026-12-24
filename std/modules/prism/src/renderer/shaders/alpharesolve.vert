// Cover only the pixels whose exact layer slots were cleared for this pass.
void main()
{
    const vec2 corners[6] = vec2[6](vec2(0, 0), vec2(1, 0), vec2(0, 1),
                                  vec2(0, 1), vec2(1, 0), vec2(1, 1));
    vec2 pixel = mix(vec2(region.xy), vec2(region.zw), corners[gl_VertexIndex]);
    gl_Position = vec4(pixel * (2.0 / vec2(size)) - 1.0, 0.0, 1.0);
}
