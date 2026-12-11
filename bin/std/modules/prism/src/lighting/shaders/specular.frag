// Prefilters one face of one level of a specular cube: the radiance of the source cube, mipmapped,
// convolved with the GGX lobe of the level's roughness for a view along the normal. Samples that
// stand for a larger solid angle read a smaller mip of the source (filtered importance sampling).

uniform samplerCube source;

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

    vec3  color  = vec3(0.0);
    float weight = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        vec4  h  = ggxSample(i, samples, n, roughness);
        vec3  l  = normalize(reflect(-n, h.xyz));
        float nl = dot(n, l);
        if (nl > 0.0)
        {
            float lod = 0.5 * log2(6.0 * sourceSize * sourceSize / (float(samples) * h.w));
            color  += textureLod(source, l, lod).rgb * nl;
            weight += nl;
        }
    }

    fragment = vec4(weight > 0.0 ? color / weight : color / float(samples), 1.0);
}
