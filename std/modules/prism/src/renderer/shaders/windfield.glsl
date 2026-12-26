struct WindSample
{
    vec4 mean;       // Mean world velocity in XYZ, gust amplitude in W.
    vec4 direction;  // Unit flow in XYZ, leaf flutter phase in W.
    vec4 along;      // Wave vector in radians per meter, phase at the origin in W.
    vec4 across;
};

vec3 sampleWind(WindSample wind, vec3 position)
{
    if (wind.mean.w == 0.0)
        return wind.mean.xyz;

    float along  = dot(wind.along.xyz, position) + wind.along.w;
    float across = dot(wind.across.xyz, position) + wind.across.w;
    float pulse  = 0.73 * sin(along) + 0.27 * sin(along * 2.0 + across + 0.7);
    float eddy   = 0.24 * sin(along * 2.0 - across - 0.65);
    vec3 side = vec3(-wind.direction.z, 0.0, wind.direction.x);
    return wind.mean.xyz + wind.mean.w * (wind.direction.xyz * pulse + side * eddy);
}
