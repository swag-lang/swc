// Prefilters one face of one level of a sheen cube: the radiance of the source cube, mipmapped,
// convolved with the "Charlie" sheen lobe of the level's roughness for a view along the normal,
// with filtered importance sampling as the specular cube.
//
// With the view along the normal, a half vector reflects it above the horizon only within 45
// degrees of the normal, and the lobe peaks at grazing half vectors: sampled whole, as the Sample
// Viewer samples it, it wastes most samples below the horizon (all but 2% at a sheen roughness of
// a third). The half vectors are drawn from the lobe truncated at 45 degrees instead, so that
// every sample counts, and each one reads the radiance one level finer than its footprint, as the
// specular samples do.

// The radiance cube read.
#define source prismTextureCube(none, filterSource.x, filterSource.y)

// Sine of the widest half vector that reflects the normal above the horizon.
const float MaxSinTheta = 0.70710678;

// Levels between the footprint of a sample and the level it reads.
const float FootprintBias = 1.0;

out vec4 fragment;

void main()
{
    int   samples    = filterConfig.y;
    float sourceSize = float(filterConfig.z);
    float roughness  = max(filterParams.x, 1e-3);
    float alpha      = roughness * roughness;
    vec3  n          = normalize(cubeDirection(filterConfig.x, faceCoordinate()));
    mat3  frame      = tangentFrame(n);

    // The share of the lobe within MaxSinTheta, which divides the density of the truncated lobe.
    float exponent = alpha / (2.0 * alpha + 1.0);
    float share    = max(pow(MaxSinTheta, 1.0 / exponent), 1e-30);

    vec3  color  = vec3(0.0);
    float weight = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        // Half vectors follow the Charlie distribution: sin(theta) = xi ^ (alpha / (2 alpha + 1)),
        // scaled to the truncated lobe.
        vec2  xi       = hammersley(i, samples);
        float sinTheta = MaxSinTheta * pow(xi.y, exponent);
        float cosTheta = sqrt(max(1.0 - sinTheta * sinTheta, 0.0));
        float phi      = 2.0 * Pi * xi.x;
        vec3  h        = normalize(frame * vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        vec3  l        = normalize(reflect(-n, h));
        float nl       = dot(n, l);
        if (nl > 0.0)
        {
            float density = distributionCharlie(roughness, cosTheta) / (4.0 * share);
            float lod     = 0.5 * log2(6.0 * sourceSize * sourceSize / (float(samples) * max(density, 1e-6))) - FootprintBias;
            color  += textureLod(source, l, max(lod, 0.0)).rgb * nl;
            weight += nl;
        }
    }

    fragment = vec4(weight > 0.0 ? color / weight : vec3(0.0), 1.0);
}
