#version 450

layout(std140) uniform Grid
{
    mat4 inverseViewProjection;
    mat4 viewProjection;
    vec4 camera;       // World eye position and plane height.
    vec4 grid;         // Base cell, major interval, exposure, unused.
    vec4 viewport;     // Width, height, inverse exposure, unused.
    vec4 minorColor;
    vec4 majorColor;
    vec4 axisXColor;
    vec4 axisZColor;
};

layout(location = 0) out vec4 fragment;

float lineCoverage(vec2 coordinate, float cell)
{
    vec2 scaled = coordinate / cell;
    vec2 width  = max(fwidth(scaled), vec2(1e-6));
    vec2 edge   = abs(fract(scaled + 0.5) - 0.5) / width;
    return 1.0 - smoothstep(0.7, 1.3, min(edge.x, edge.y));
}

float axisCoverage(float coordinate)
{
    return 1.0 - smoothstep(0.7, 1.3, abs(coordinate) / max(fwidth(coordinate), 1e-6));
}

vec4 overColor(vec4 below, vec4 above, float coverage)
{
    float alpha = above.a * coverage;
    return vec4(above.rgb * alpha + below.rgb * (1.0 - alpha), alpha + below.a * (1.0 - alpha));
}

void main()
{
    vec2 ndc = gl_FragCoord.xy / viewport.xy * 2.0 - 1.0;
    vec4 farPoint = inverseViewProjection * vec4(ndc, 1.0, 1.0);
    if (abs(farPoint.w) < 1e-8)
        discard;

    vec3 ray = normalize(farPoint.xyz / farPoint.w - camera.xyz);
    if (abs(ray.y) < 1e-7)
        discard;

    float distanceAlongRay = (camera.w - camera.y) / ray.y;
    if (distanceAlongRay <= 0.0)
        discard;

    vec3 world = camera.xyz + ray * distanceAlongRay;
    vec4 clip = viewProjection * vec4(world, 1.0);
    if (clip.w <= 0.0)
        discard;

    float clipDepth = clip.z / clip.w;
    // Keep near-plane clipping, but do not discard at the far plane: this is an infinite grid,
    // so distant intersections must still cover the viewport. Clamp its depth behind scene
    // geometry instead of allowing an invalid fragment depth.
    if (clipDepth < -1.0)
        discard;
    gl_FragDepth = min(clipDepth * 0.5 + 0.5, 0.999999);

    float pixelsPerWorldUnit = max(max(abs(dFdx(world.x)), abs(dFdy(world.x))),
                                   max(abs(dFdx(world.z)), abs(dFdy(world.z))));
    float pixelsPerCell = grid.x / max(pixelsPerWorldUnit, 1e-8);
    float levels = max(0.0, ceil(log(max(1.0, 6.0 / pixelsPerCell)) / log(max(grid.y, 2.0))));
    float cell = grid.x * pow(grid.y, min(levels, 24.0));
    float minor = lineCoverage(world.xz, cell);
    float major = lineCoverage(world.xz, cell * grid.y);
    float axesX = axisCoverage(world.z);
    float axesZ = axisCoverage(world.x);

    // Fade only where the view ray becomes parallel to the plane. There is no world-space radius
    // or line-count cutoff, so every visible ground pixel can contribute to the grid.
    float horizon = smoothstep(0.0005, 0.02, abs(ray.y));
    vec4 color = vec4(0.0);
    color = overColor(color, minorColor, minor * horizon);
    color = overColor(color, majorColor, major * horizon);
    color = overColor(color, axisXColor, axesX * horizon);
    color = overColor(color, axisZColor, axesZ * horizon);
    if (color.a <= 1.0 / 512.0)
        discard;

    fragment = vec4(color.rgb * grid.z, color.a);
}
