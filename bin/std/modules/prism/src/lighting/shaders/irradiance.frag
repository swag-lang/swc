// Projects the radiance of a cube on the nine real spherical harmonics of bands zero to two, one
// coefficient per fragment of a nine-texel row. Each texel of the level read weighs its exact
// solid angle. The coefficient is then convolved with the clamped cosine and divided by pi, so
// that `iblDiffuseLight` returns the radiance a white Lambertian surface reflects.

// The radiance cube read.
#define source prismTextureCube(none, filterSource.x, filterSource.y)

out vec4 fragment;

// Returns the solid angle of the face area from the face center to point (x, y).
float areaElement(float x, float y)
{
    return atan(x * y, sqrt(x * x + y * y + 1.0));
}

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
