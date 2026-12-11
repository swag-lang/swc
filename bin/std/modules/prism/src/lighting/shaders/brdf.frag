// Integrates the split-sum tables, for the cosine between view and normal along `s` and the
// perceptual roughness along `t`, after the glTF Sample Viewer (https://bruop.github.io/ibl):
// - red and green: the scale and the bias the GGX lobe applies to F0, with the height-correlated
//   Smith visibility, by GGX importance sampling;
// - blue: unused, zero;
// - alpha: the directional albedo of the "Charlie" sheen lobe with the visibility of Estevez and
//   Kulla, which scales the prefiltered sheen light and which the layers under a sheen lose. The
//   fit of that visibility overshoots at low roughness and grazing angles: the albedo is clamped
//   to one, so a sheen never reflects more light than it receives.

out vec4 fragment;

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
            float weight = 4.0 * visibilityGgx(nl, nv, roughness * roughness) * vh * nl / nh;
            float fc     = pow(1.0 - vh, 5.0);
            a += (1.0 - fc) * weight;
            b += fc * weight;
        }
    }

    // The sheen lobe lies near the horizon: half vectors are drawn uniformly over the hemisphere,
    // whose density of reflected directions is 1 / (8 pi vh).
    float albedo = 0.0;
    for (int i = 0; i < samples; ++i)
    {
        vec2  xi       = hammersley(i, samples);
        float cosTheta = 1.0 - xi.y;
        float sinTheta = sqrt(max(1.0 - cosTheta * cosTheta, 0.0));
        float phi      = 2.0 * Pi * xi.x;
        vec3  h        = vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
        vec3  l        = normalize(reflect(-v, h));
        float nl       = clamp(l.z, 0.0, 1.0);
        float vh       = clamp(dot(v, h), 0.0, 1.0);
        if (nl > 0.0)
        {
            albedo += distributionCharlie(roughness, cosTheta) * visibilitySheen(nl, nv, roughness) * nl * vh * 8.0 * Pi;
        }
    }

    float count = float(samples);
    fragment = vec4(a / count, b / count, 0.0, min(albedo / count, 1.0));
}
