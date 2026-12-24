#version 450
#extension GL_EXT_demote_to_helper_invocation : require
// Reads whether the invocation is a helper before and after it may be demoted.
layout(location = 0) in float x;
layout(set = 0, binding = 0, std430) buffer Out { uint seen[4]; };
layout(location = 0) out vec4 color;
void main()
{
    bool before = gl_HelperInvocation;
    bool asked  = helperInvocationEXT();
    float slope = dFdx(x);
    if (x < 0) demote;
    if (!helperInvocationEXT()) atomicAdd(seen[0], 1);
    atomicAdd(seen[1], 1);
    color = vec4(before, asked, helperInvocationEXT(), dFdx(x) == slope && gl_HelperInvocation == helperInvocationEXT());
}
