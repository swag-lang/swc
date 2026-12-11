// Prefilters one face of one level of a sheen cube: the radiance of the source cube, mipmapped,
// convolved with the "Charlie" sheen lobe of the level's roughness for a view along the normal,
// with filtered importance sampling as the specular cube.

uniform samplerCube source;

out vec4 fragment;

void main()
{
    int   samples    = filterConfig.y;
    float sourceSize = float(filterConfig.z);
    float roughness  = max(filterParams.x, 1e-3);
    float alpha      = roughness * roughness;
    vec3  n          = normalize(cubeDirection(filterConfig.x, faceCoordinate()));
    mat3  frame      = tangentFrame(n);

    vec3  color  = vec3(0.0);
    float weight = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        // Half vectors follow the Charlie distribution: sin(theta) = xi ^ (alpha / (2 alpha + 1)).
        vec2  xi       = hammersley(i, samples);
        float sinTheta = pow(xi.y, alpha / (2.0 * alpha + 1.0));
        float cosTheta = sqrt(max(1.0 - sinTheta * sinTheta, 0.0));
        float phi      = 2.0 * Pi * xi.x;
        vec3  h        = normalize(frame * vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        vec3  l        = normalize(reflect(-n, h));
        float nl       = dot(n, l);
        if (nl > 0.0)
        {
            float density = distributionCharlie(roughness, cosTheta) / 4.0;
            float lod     = 0.5 * log2(6.0 * sourceSize * sourceSize / (float(samples) * max(density, 1e-6)));
            color  += textureLod(source, l, max(lod, 0.0)).rgb * nl;
            weight += nl;
        }
    }

    fragment = vec4(weight > 0.0 ? color / weight : vec3(0.0), 1.0);
}
