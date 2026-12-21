// The largest absolute row sum of the Gram matrix bounds the squared
// stretch, including shear. Orthogonal axes retain their exact maximum.
float lodStretch(vec3 x, vec3 y, vec3 z)
{
    float xy = abs(dot(x, y));
    float yz = abs(dot(y, z));
    float zx = abs(dot(z, x));
    return sqrt(max(dot(x, x) + xy + zx, max(dot(y, y) + xy + yz, dot(z, z) + yz + zx)));
}

// Perspective magnification is bounded by focal length * range / depth^2.
// Bound both terms over the placed box, including depth displacements.
float lodDistance(vec3 offset, vec3 extent, vec3 forward)
{
    if (dot(forward, forward) == 0.0)
        return 1.0;
    float z = max(dot(forward, offset) - dot(abs(forward), extent), 0.0);
    float range = length(abs(offset) + extent);
    return z * (z / max(range, 0.0001));
}
