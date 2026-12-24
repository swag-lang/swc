#version 450

// The constants of the grid, in a buffer of the buffer table the push constants name.
struct GridConstants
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

PRISM_BUFFER(GridBuffer) { GridConstants constants; } PRISM_BUFFER_INSTANCE(gridBuffers);
PRISM_PUSH_CONSTANTS { uint gridConstants; } gridPush;
#define camera prismBuffer(gridBuffers, gridPush.gridConstants).constants.camera
#define rayCenter prismBuffer(gridBuffers, gridPush.gridConstants).constants.rayCenter
#define rayStepX prismBuffer(gridBuffers, gridPush.gridConstants).constants.rayStepX
#define rayStepY prismBuffer(gridBuffers, gridPush.gridConstants).constants.rayStepY
#define stripEdges prismBuffer(gridBuffers, gridPush.gridConstants).constants.stripEdges
#define grid prismBuffer(gridBuffers, gridPush.gridConstants).constants.grid
#define projection prismBuffer(gridBuffers, gridPush.gridConstants).constants.projection
#define minorColor prismBuffer(gridBuffers, gridPush.gridConstants).constants.minorColor
#define majorColor prismBuffer(gridBuffers, gridPush.gridConstants).constants.majorColor
#define axisXColor prismBuffer(gridBuffers, gridPush.gridConstants).constants.axisXColor
#define axisZColor prismBuffer(gridBuffers, gridPush.gridConstants).constants.axisZColor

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
    // In an orthographic view the rays are the ground points themselves, and their depth is
    // linear in screen Y as well.
    float along = projection.w == 0.0 ? worldRay.y / camera.w : y;
    float depth = clamp(projection.x + projection.y * along, 0.0, 1.0);
    gl_Position = vec4(corner.x, y, depth * 2.0 - 1.0, 1.0);
}
