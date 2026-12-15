#version 450

// Resolves the multisampled scene color to one sample per pixel with tone-mapped weights.
//
// A box resolve averages radiance: one bright sample outweighs the others, so an edge between a
// bright and a dark surface keeps its staircase once tone mapped. Each covered sample is weighted
// by 1 / (1 + luma) instead (Karis 2014), which averages c / (1 + luma(c)), an invertible tone
// curve, and inverts it after: the edge ramps as it does on a display. Samples hold radiance
// premultiplied by coverage, so the weight of a sample is its coverage over the covered radiance,
// alpha / (alpha + luma); uncovered samples weigh nothing, and the coverage stays the plain
// average the output pass composites with.

// Texture table entry of the pre-exposed linear radiance, premultiplied by the coverage in alpha
// (`Prism.ResolveConstants`).
PRISM_PUSH_CONSTANTS { uint samples; } resolve;

out vec4 fragment;

void main()
{
    ivec2 texel    = ivec2(gl_FragCoord.xy);
    int   count    = textureSamples(prismTexture2DMS(resolve.samples));
    vec4  weighted = vec4(0.0);
    float coverage = 0.0;
    for (int i = 0; i < count; i++)
    {
        // An infinite sample would weigh zero and turn the sums into NaN: clamp to the largest half float.
        vec4  value  = min(texelFetch(prismTexture2DMS(resolve.samples), texel, i), vec4(65504.0));
        float alpha  = clamp(value.a, 0.0, 1.0);
        float luma   = max(dot(value.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0);
        float weight = alpha + luma > 0.0 ? 1.0 / (alpha + luma) : 0.0;
        weighted += vec4(value.rgb, alpha) * weight;
        coverage += alpha;
    }

    coverage /= float(count);
    fragment = weighted.a > 0.0 ? vec4(weighted.rgb / weighted.a * coverage, coverage) : vec4(0.0);
}
