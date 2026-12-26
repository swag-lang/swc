struct WindBend
{
    vec3 offset;
    vec3 branchAxis;
    vec3 leafAxis;
    vec3 branchSlope;
    vec3 leafSlope;
};

vec3 windTangent(WindBend bend, vec3 rest)
{
    return rest + bend.branchAxis * dot(bend.branchSlope, rest) + bend.leafAxis * dot(bend.leafSlope, rest);
}

vec3 windNormal(WindBend bend, vec3 rest)
{
    vec3 x = windTangent(bend, vec3(1, 0, 0));
    vec3 y = windTangent(bend, vec3(0, 1, 0));
    vec3 z = windTangent(bend, vec3(0, 0, 1));
    vec3 local = cross(y, z) * rest.x + cross(z, x) * rest.y + cross(x, y) * rest.z;
    return dot(local, local) > 1e-12 ? local : rest;
}

WindBend windBend(WindSample wind, vec4 response, mat4 model, vec3 position)
{
    WindBend result = WindBend(vec3(0), vec3(0), vec3(0), vec3(0), vec3(0));
    if (response.z + response.w <= 0.0 || all(equal(wind.mean.xyz, vec3(0))))
        return result;

    vec3 air = sampleWind(wind, strictTransform(model, vec4(position, 1)).xyz);
    float strength = min(length(air) / 6.0, 1.0);
    vec3 projected = vec3(dot(model[0].xyz, air), dot(model[1].xyz, air), dot(model[2].xyz, air));
    vec3 extent = abs(projected);
    float peak = max(extent.x, max(extent.y, extent.z));
    if (peak == 0.0)
        return result;

    vec3 local = projected / peak;
    vec3 flow = local * (strength / length(local));
    float height = clamp((position.y - response.x) * response.y, 0.0, 1.0);
    float slope = height > 0.0 && height < 1.0 ? response.y : 0.0;
    float canopy = height * height;
    vec3 wave = vec3(8.4, 5.1, 7.3);
    float phase = dot(position, wave) - wind.direction.w;
    float flutter = sin(phase);
    float leaves = canopy * height * response.w;
    result.branchAxis = flow;
    result.leafAxis = flow * 0.4 + vec3(0, 0.6, 0) * strength;
    precise vec3 offset = flow * (canopy * response.z) + result.leafAxis * (leaves * flutter);
    result.offset = offset;
    result.branchSlope = vec3(0, 2.0 * height * slope * response.z, 0);
    result.leafSlope = wave * (leaves * cos(phase)) + vec3(0, 3.0 * canopy * response.w * slope * flutter, 0);
    return result;
}
