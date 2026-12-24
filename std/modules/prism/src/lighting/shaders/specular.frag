// Prefilters one face of one level of a specular cube: the radiance of the source cube, mipmapped,
// convolved with the GGX lobe of the level's roughness for a view along the normal. Samples that
// stand for a larger solid angle read a smaller mip of the source (filtered importance sampling,
// Colbert and Krivanek 2007).
//
// The level a sample reads is one below the one whose texel covers the sample's solid angle: a
// texel half the sample's width. A box-filtered mip of the full width blurs the lobe by as much
// again as a sample stands for, a bias that only falls as 1 / samples; the Hammersley points are
// stratified, so the narrower footprint leaves no gaps where the radiance is smooth. Two levels
// below, a small bright sun shows between the samples. Against the converged integral, 256
// samples read this way err less than 1024 read at the full footprint.

// The radiance cube read.
#define source prismTextureCube(none, filterSource.x, filterSource.y)

// Levels between the footprint of a sample and the level it reads.
const float FootprintBias = 1.0;

out vec4 fragment;

void main()
{
    int   samples    = filterConfig.y;
    float sourceSize = float(filterConfig.z);
    float roughness  = filterParams.x;
    vec3  n          = normalize(cubeDirection(filterConfig.x, faceCoordinate()));

    // A mirror reflects the source as is, read at the level of the size drawn.
    if (roughness == 0.0)
    {
        fragment = vec4(textureLod(source, n, filterParams.y).rgb, 1.0);
        return;
    }

    mat3  frame  = tangentFrame(n);
    vec3  color  = vec3(0.0);
    float weight = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        vec4  h  = ggxSample(i, samples, frame, roughness);
        vec3  l  = normalize(reflect(-n, h.xyz));
        float nl = dot(n, l);
        if (nl > 0.0)
        {
            float lod = 0.5 * log2(6.0 * sourceSize * sourceSize / (float(samples) * h.w)) - FootprintBias;
            color  += textureLod(source, l, lod).rgb * nl;
            weight += nl;
        }
    }

    fragment = vec4(weight > 0.0 ? color / weight : color / float(samples), 1.0);
}
