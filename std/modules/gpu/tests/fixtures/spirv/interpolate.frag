#version 450
// Interpolates inputs at the centroid, at a sample and at an offset, with each qualifier.
layout(location = 0) in vec4 smoothValue;
layout(location = 1) noperspective in vec4 linearValue;
layout(location = 2) flat in float flatValue;
layout(location = 3) centroid in vec2 centroidValue;
layout(push_constant) uniform Push { int mode; int which; vec2 offset; };
layout(location = 0) out vec4 color;
void main()
{
    switch (mode)
    {
    case 0: color = interpolateAtCentroid(smoothValue); break;
    case 1: color = interpolateAtSample(smoothValue, which); break;
    case 2: color = interpolateAtOffset(smoothValue, offset); break;
    case 3: color = interpolateAtOffset(linearValue, offset); break;
    case 4: color = vec4(interpolateAtOffset(flatValue, offset), interpolateAtSample(flatValue, which), 0, 1); break;
    case 5: color = vec4(interpolateAtOffset(centroidValue, offset), interpolateAtSample(centroidValue, which)); break;
    case 6: color = vec4(interpolateAtOffset(smoothValue.y, offset), dFdx(interpolateAtOffset(smoothValue.xy, offset)), 1); break;
    default: color = smoothValue; break;
    }
}
