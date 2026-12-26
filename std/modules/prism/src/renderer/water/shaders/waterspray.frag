layout(location = 0) in vec2 sprayCoordinate;
layout(location = 1) in vec4 sprayLight;
layout(location = 0) out vec4 fragment;

void main()
{
    float r2 = dot(sprayCoordinate, sprayCoordinate);
    float alpha = sprayLight.a * (1.0 - smoothstep(0.16, 1.0, r2));
    fragment = vec4(sprayLight.rgb * alpha, alpha);
}
