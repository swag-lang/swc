#version 330 core

// Constants of the debug grid, in std140 layout.
layout(std140) uniform Grid
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 eye;            // Camera position in XYZ, distance where the grid has faded out in W.
    vec4 plane;          // Height of the plane in X, minor cell size in Y, cells per major cell in Z, exposure in W.
    vec4 minorColor;     // Display color of the minor lines, opacity in A.
    vec4 majorColor;     // Display color of the major lines, opacity in A.
    vec4 axisXColor;     // Display color of the line along X, where Z is zero.
    vec4 axisZColor;     // Display color of the line along Z, where X is zero.
};

in vec2 ndc;
out vec4 fragment;

// Lines narrower than this many pixels apart fade out, before they blur into a flat tone.
const float MinSpacing = 6.0;

// Coverage of a one-pixel line every `cell` units along both coordinates of `coord`.
float lineCoverage(vec2 coord, float cell, vec2 footprint)
{
    vec2 scaled   = coord / cell;
    vec2 width    = footprint / cell;
    vec2 distance = abs(fract(scaled - 0.5) - 0.5) / max(width, vec2(1e-6));
    float line    = 1.0 - min(min(distance.x, distance.y), 1.0);

    // A level whose lines crowd together hands over to the next, coarser one.
    float spacing = cell / max(max(footprint.x, footprint.y), 1e-6);
    return line * smoothstep(MinSpacing, MinSpacing * 2.0, spacing);
}

// Coverage of a line one and a half pixels wide along `coord` = 0.
float axisCoverage(float coord, float footprint)
{
    return 1.0 - clamp(abs(coord) / max(footprint, 1e-6) - 0.25, 0.0, 1.0);
}

void main()
{
    // The ray behind the pixel, from the near plane through the far plane.
    vec4 nearPoint = inverseViewProjection * vec4(ndc, -1.0, 1.0);
    vec4 farPoint  = inverseViewProjection * vec4(ndc, 1.0, 1.0);
    vec3 origin    = nearPoint.xyz / nearPoint.w;
    vec3 direction = farPoint.xyz / farPoint.w - origin;
    if (abs(direction.y) < 1e-9)
        discard;

    float t = (plane.x - origin.y) / direction.y;
    if (t <= 0.0)
        discard;

    // The plane reaches the horizon: past the far plane it stays behind everything else.
    vec3 point = origin + direction * t;
    vec4 clip  = viewProjection * vec4(point, 1.0);
    float ndcZ = t > 1.0 ? 1.0 : clip.z / clip.w;

    vec2 coord     = point.xz;
    vec2 footprint = fwidth(coord);

    float cell  = plane.y;
    float major = cell * plane.z;
    float minorLine = lineCoverage(coord, cell, footprint);
    float majorLine = lineCoverage(coord, major, footprint);
    float coarseLine = lineCoverage(coord, major * plane.z, footprint);

    vec4 color = vec4(minorColor.rgb, minorColor.a * minorLine);
    color      = mix(color, vec4(majorColor.rgb, majorColor.a), max(majorLine, coarseLine));
    color      = mix(color, axisXColor, axisCoverage(point.z, footprint.y) * axisXColor.a);
    color      = mix(color, axisZColor, axisCoverage(point.x, footprint.x) * axisZColor.a);

    // The grid fades with distance from the camera, and where the plane is seen edge-on.
    float distanceFade = 1.0 - smoothstep(eye.w * 0.25, eye.w, length(point - eye.xyz));
    float grazingFade  = smoothstep(0.0, 0.15, abs(normalize(direction).y));
    float alpha        = color.a * distanceFade * grazingFade;
    if (alpha <= 1e-3)
        discard;

    // Colors are given for the display; the scene color holds them before exposure.
    gl_FragDepth = min(ndcZ * 0.5 + 0.5, 0.9999999);
    fragment     = vec4(color.rgb / max(plane.w, 1e-6) * alpha, alpha);
}
