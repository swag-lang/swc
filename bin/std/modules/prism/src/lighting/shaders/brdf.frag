// Integrates the split-sum GGX table: for the cosine between view and normal along `s` and the
// perceptual roughness along `t`, red holds the scale and green the bias applied to F0, with the
// height-correlated Smith visibility. Follows the glTF Sample Viewer, after
// https://bruop.github.io/ibl.

out vec4 fragment;

float smithGgxCorrelated(float nv, float nl, float roughness)
{
    float a2   = pow(roughness, 4.0);
    float ggxV = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float ggxL = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    return 0.5 / (ggxV + ggxL);
}

void main()
{
    vec2  uv        = gl_FragCoord.xy / filterParams.z;
    float nv        = uv.x;
    float roughness = uv.y;
    int   samples   = filterConfig.y;
    vec3  v         = vec3(sqrt(1.0 - nv * nv), 0.0, nv);
    vec3  n         = vec3(0.0, 0.0, 1.0);

    float a = 0.0;
    float b = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        vec3  h  = ggxSample(i, samples, n, roughness).xyz;
        vec3  l  = normalize(reflect(-v, h));
        float nl = clamp(l.z, 0.0, 1.0);
        float nh = clamp(h.z, 0.0, 1.0);
        float vh = clamp(dot(v, h), 0.0, 1.0);
        if (nl > 0.0)
        {
            // The visibility over the density of the sample; the 4 of the density comes out.
            float weight = smithGgxCorrelated(nv, nl, roughness) * vh * nl / nh;
            float fc     = pow(1.0 - vh, 5.0);
            a += (1.0 - fc) * weight;
            b += fc * weight;
        }
    }

    fragment = vec4(4.0 * a / float(samples), 4.0 * b / float(samples), 0.0, 1.0);
}
