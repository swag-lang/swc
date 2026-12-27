#version 450
// Derivatives of one varying over a quad: fine and coarse variants.
layout(location = 0) in float v;
layout(location = 0) out vec4 colorA;
layout(location = 1) out vec4 colorB;

void main()
{
    colorA = vec4(dFdx(v), dFdy(v), fwidth(v), dFdxCoarse(v));
    colorB = vec4(dFdyCoarse(v), dFdxFine(v), dFdyFine(v), fwidthCoarse(v));
}
