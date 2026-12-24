// The largest absolute row sum of the Gram matrix bounds the squared
// stretch, including shear. Orthogonal axes retain their exact maximum.
float lodStretch(vec3 x, vec3 y, vec3 z)
{
    vec3 peak = max(abs(x), max(abs(y), abs(z)));
    float scale = max(peak.x, max(peak.y, peak.z));
    if (scale == 0.0)
        return 0.0;
    x /= scale;
    y /= scale;
    z /= scale;
    float xy = abs(dot(x, y));
    float yz = abs(dot(y, z));
    float zx = abs(dot(z, x));
    return scale * sqrt(max(dot(x, x) + xy + zx, max(dot(y, y) + xy + yz, dot(z, z) + yz + zx)));
}

// Perspective magnification is bounded by focal length * range / depth^2.
// Bound both terms over the placed box, including depth displacements.
float lodDistance(vec3 offset, vec3 extent, vec4 depth)
{
    vec3 forward = depth.xyz;
    if (dot(forward, forward) == 0.0)
        return 1.0;
    float closest = length(max(abs(offset) - extent, vec3(0.0)));
    float z = max(dot(forward, offset) - dot(abs(forward), extent), closest * depth.w);
    float range = length(abs(offset) + extent);
    return z * max(depth.w, z / max(range, 0.0001));
}

// Each row is monotone in each coordinate. Sum the extremal products
// in raster order, including their rounding before the translation.
void lodBox(vec3 center, vec3 extent, vec3 x, vec3 y, vec3 z, vec3 t,
            out vec3 middle, out vec3 reach)
{
    precise vec3 lo = center - extent;
    precise vec3 hi = center + extent;
    precise vec3 low  = min(x * lo.x, x * hi.x) + min(y * lo.y, y * hi.y) + min(z * lo.z, z * hi.z) + t;
    precise vec3 high = max(x * lo.x, x * hi.x) + max(y * lo.y, y * hi.y) + max(z * lo.z, z * hi.z) + t;
    precise vec3 mid = low * 0.5 + high * 0.5;
    middle = mid;
    reach = max(mid - low, high - mid);
}
