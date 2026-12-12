#version 450

layout(std140) uniform Grid
{
    vec4 camera;
    vec4 rayCenter;
    vec4 rayStepX;
    vec4 rayStepY;
    vec4 stripEdges;
    vec4 grid;
    vec4 projection;
    vec4 minorColor;
    vec4 majorColor;
    vec4 axisXColor;
    vec4 axisZColor;
};

layout(location = 0) out vec3 worldRay;

// Cover only the visible side of the horizon. Inside each strip, the window
// depth is linear in screen Y. Splitting at the two clip limits lets fixed
// function depth testing handle the infinite grid, including its clamped ends.
void main()
{
    const vec2 Quad[6] = vec2[6](vec2(-1, 0), vec2(1, 0), vec2(1, 1),
                                 vec2(-1, 0), vec2(1, 1), vec2(-1, 1));
    int strip = gl_VertexIndex / 6;
    vec2 corner = Quad[gl_VertexIndex % 6];
    float y = mix(stripEdges[strip], stripEdges[strip + 1], corner.y);
    worldRay = rayCenter.xyz + rayStepX.xyz * corner.x + rayStepY.xyz * y;
    float depth = clamp(projection.x + projection.y * worldRay.y / camera.w, 0.0, 1.0);
    gl_Position = vec4(corner.x, y, depth * 2.0 - 1.0, 1.0);
}
