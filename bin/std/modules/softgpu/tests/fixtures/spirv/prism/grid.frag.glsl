#version 450
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
#define PRISM_VULKAN 1
layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
layout(set = 0, binding = 0) uniform texture3D prismTextures3D[];
layout(set = 0, binding = 0) uniform texture2DArray prismTextures2DArray[];
layout(set = 0, binding = 0) uniform utexture2D prismUTextures2D[];
layout(set = 0, binding = 0) uniform texture2DMS prismTextures2DMS[];
layout(set = 0, binding = 1) uniform sampler prismSamplers[];
#define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
#define PRISM_TEXTURE_2D(name)
#define PRISM_TEXTURE_CUBE(name)
#define prismTexture2D(name, textureIndex, samplerIndex) sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureCube(name, textureIndex, samplerIndex) samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture2DShadow(textureIndex, samplerIndex) sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture3D(textureIndex, samplerIndex) sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureArray(textureIndex, samplerIndex) sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismUTexture2D(textureIndex) prismUTextures2D[nonuniformEXT(textureIndex)]
#define prismTexture2DMS(textureIndex) prismTextures2DMS[nonuniformEXT(textureIndex)]
#define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
#define PRISM_BUFFER_INSTANCE(name) name[]
#define prismBuffer(name, index) name[nonuniformEXT(index)]


layout(early_fragment_tests) in;

// The constants of the grid, in a buffer of the buffer table the push constants name.
struct GridConstants
{
    vec4 camera;       // World eye position and height of the plane relative to it.
    vec4 rayCenter;
    vec4 rayStepX;
    vec4 rayStepY;
    vec4 stripEdges;
    vec4 grid;         // Base cell, major interval, exposure, log2 of the major interval.
    vec4 projection;   // Depth scale, depth offset, reciprocal log2 of the interval, unused.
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

layout(location = 0) in vec3 worldRay;
layout(location = 0) out vec4 fragment;

// Integrate a one-dimensional stroke over a pixel. Both axes use the gradient of
// the world coordinate, so diagonal strokes have the same apparent width.
vec2 strokeCoverage(vec2 distancePixels, float width)
{
    return clamp(vec2(0.5 * (1.0 + width)) - distancePixels, 0.0, min(width, 1.0));
}

float gridCoverage(vec2 coordinate, vec2 pixelsPerUnit, float cell)
{
    vec2 scaled = coordinate / cell;
    vec2 spacingPixels = cell * pixelsPerUnit;
    vec2 nearest = abs(scaled - round(scaled)) * spacingPixels;
    vec2 coverage = strokeCoverage(nearest, 1.0);
    // At grazing angles one family of lines can become too dense before the other.
    coverage *= clamp((spacingPixels - 2.0) * 0.5, 0.0, 1.0);
    return max(coverage.x, coverage.y);
}

vec4 overColor(vec4 below, vec4 above, float coverage)
{
    float alpha = above.a * coverage;
    return vec4(above.rgb * alpha + below.rgb * (1.0 - alpha), alpha + below.a * (1.0 - alpha));
}

void main()
{
    vec3 ray = worldRay;
    float rayHeight = abs(ray.y);
    float rayY = (ray.y < 0.0 ? -1.0 : 1.0) * max(rayHeight, 1e-7);
    float distanceAlongRay = camera.w / rayY;
    vec2 ground = camera.xz + ray.xz * distanceAlongRay;

    // Take derivatives across the quad before rejecting sky or near-plane fragments.
    vec2 dx = dFdx(ground);
    vec2 dy = dFdy(ground);
    if (rayHeight < 1e-7 || distanceAlongRay <= 0.0)
        discard;

    // Crossfade two nested pairs. The major lines of one pair are the minor lines
    // of the next, so the pattern and its brightness agree at each level boundary.
    const float TargetCellPixels = 16.0;
    vec2 pixelsPerUnit = inversesqrt(max(dx * dx + dy * dy, vec2(1e-16)));
    float finestFrequency = min(pixelsPerUnit.x, pixelsPerUnit.y) * grid.x;
    float level = clamp(log2(TargetCellPixels / finestFrequency) * projection.z, 0.0, 24.0);
    float cell = grid.x * exp2(floor(level) * grid.w);
    float blend = smoothstep(0.0, 1.0, fract(level));
    float fine = gridCoverage(ground, pixelsPerUnit, cell);
    float middle = gridCoverage(ground, pixelsPerUnit, cell * grid.y);
    float coarse = gridCoverage(ground, pixelsPerUnit, cell * grid.y * grid.y);
    vec4 minor = vec4(minorColor.rgb * minorColor.a, minorColor.a);
    vec4 finer = overColor(minor * fine, majorColor, middle);
    vec4 coarser = overColor(minor * middle, majorColor, coarse);

    // Fade only where the view ray becomes parallel to the plane. There is no world-space radius
    // or line-count cutoff, so every visible ground pixel can contribute to the grid.
    float horizon = smoothstep(0.003, 0.065, rayHeight * inversesqrt(dot(ray, ray)));
    vec2 axes = strokeCoverage(abs(ground) * pixelsPerUnit, 1.15);
    vec4 color = mix(finer, coarser, blend);
    color = overColor(color, axisXColor, axes.y);
    color = overColor(color, axisZColor, axes.x);
    color *= horizon;
    if (color.a <= 1.0 / 512.0)
        discard;

    fragment = vec4(color.rgb * grid.z, color.a);
}
