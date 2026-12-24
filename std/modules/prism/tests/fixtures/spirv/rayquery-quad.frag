#version 460
#extension GL_EXT_ray_query : require

// Each lane traces its own ray, and the differences of the distances need those of the helper lanes.
layout(location = 0) in vec4 start;
layout(location = 0) out vec4 color;
layout(set = 0, binding = 2) uniform accelerationStructureEXT scene;

// A query is a parameter by reference.
float distanceOf(rayQueryEXT query)
{
    while (rayQueryProceedEXT(query)) {}
    if (rayQueryGetIntersectionTypeEXT(query, true) == gl_RayQueryCommittedIntersectionNoneEXT)
        return 100;
    return rayQueryGetIntersectionTEXT(query, true);
}

void main()
{
    rayQueryEXT query;
    rayQueryInitializeEXT(query, scene, gl_RayFlagsOpaqueEXT, 0xFF, vec3(start.xy, 0), 0, vec3(0, 0, 1), 100);
    float t = distanceOf(query);
    color = vec4(t, dFdx(t), dFdy(t), 1);
}
