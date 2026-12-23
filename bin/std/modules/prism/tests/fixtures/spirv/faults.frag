#version 450

// The lanes at the right of `x` take a path of their own: see spirv.faults.swg.
layout(location = 0) in vec4 v;
layout(location = 0) out vec4 color;
layout(push_constant) uniform Push { uint which; } push;

void main()
{
    float x = v.x;
    color = vec4(0.0, 0.0, 0.0, 1.0);
    switch (push.which)
    {
    case 0u:
        if (x > 0.5)
            color.x = dFdx(x);
        break;

    case 1u:
        float d = dFdx(x);
        if (x > 0.5)
            color.x = d;
        break;

    case 2u:
        vec4 late;
        if (x > 0.5)
            late.x = 1.0;
        color = late;
        break;
    }
}
