// Projects the radiance of a cube on the nine real spherical harmonics of bands zero to two, one
// coefficient per fragment of a nine-texel row. Each texel of the level read weighs its exact
// solid angle. The coefficient is then convolved with the clamped cosine and divided by pi, so
// that `iblDiffuseLight` returns the radiance a white Lambertian surface reflects.

// The radiance cube read.
#define source prismTextureCube(none, filterSource.x, filterSource.y)

#ifdef PRISM_PROJECT_CUBE
layout(local_size_x = 64) in;
PRISM_IMAGE(rgba32f, image2D, irradianceOutput);
shared vec3 partial[9][64];
#else
out vec4 fragment;
#endif

// Returns the solid angle of the face area from the face center to point (x, y).
float areaElement(float x, float y)
{
    return atan(x * y, sqrt(x * x + y * y + 1.0));
}

#ifdef PRISM_PROJECT_CUBE
// One group owns the complete projection. Each lane samples a disjoint
// subsequence of the cube, sharing each sample across all nine coefficients.
void main()
{
    int lane = int(gl_LocalInvocationIndex);
    int size = filterConfig.z;
    float step = 2.0 / float(size);
    vec3 sums[9];
    for (int i = 0; i < 9; ++i)
        sums[i] = vec3(0.0);
    for (int t = lane; t < 6 * size * size; t += 64)
    {
        int face = t / (size * size);
        vec2 p0 = vec2(t % size, (t / size) % size) * step - 1.0;
        vec2 p1 = p0 + step;
        float angle = areaElement(p0.x, p0.y) - areaElement(p0.x, p1.y)
                    - areaElement(p1.x, p0.y) + areaElement(p1.x, p1.y);
        vec3 d = normalize(cubeDirection(face, (p0 + p1) * 0.5));
        vec3 radiance = textureLod(source, d, filterParams.y).rgb * angle;
        for (int i = 0; i < 9; ++i)
            sums[i] += radiance * iblShBasis(i, d);
    }

    for (int i = 0; i < 9; ++i)
        partial[i][lane] = sums[i];
    for (int stride = 32; stride > 0; stride /= 2)
    {
        barrier();
        if (lane < stride)
            for (int i = 0; i < 9; ++i)
                partial[i][lane] += partial[i][lane + stride];
    }
    barrier();
    if (lane < 9)
    {
        float band = lane == 0 ? 1.0 : (lane < 4 ? 2.0 / 3.0 : 0.25);
        imageStore(prismImage(irradianceOutput, uint(filterConfig.w)), ivec2(lane, 0), vec4(partial[lane][0] * band, 1.0));
    }
}
#else
void main()
{
    int   index = int(gl_FragCoord.x);
    int   size  = filterConfig.z;
    float step  = 2.0 / float(size);

    vec3 sum = vec3(0.0);
    for (int face = 0; face < 6; ++face)
    {
        for (int y = 0; y < size; ++y)
        {
            for (int x = 0; x < size; ++x)
            {
                vec2  p0         = vec2(x, y) * step - 1.0;
                vec2  p1         = p0 + step;
                float solidAngle = areaElement(p0.x, p0.y) - areaElement(p0.x, p1.y) - areaElement(p1.x, p0.y) + areaElement(p1.x, p1.y);
                vec3  d          = normalize(cubeDirection(face, (p0 + p1) * 0.5));
                sum += textureLod(source, d, filterParams.y).rgb * iblShBasis(index, d) * solidAngle;
            }
        }
    }

    // Clamped cosine convolution over pi: one for band zero, 2/3 for band one, 1/4 for band two.
    float band = index == 0 ? 1.0 : (index < 4 ? 2.0 / 3.0 : 0.25);
    fragment   = vec4(sum * band, 1.0);
}
#endif
