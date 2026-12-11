// Shared code of the environment filter passes, after the Khronos glTF Sample Viewer
// (source/shaders/ibl_filtering.frag).

layout(std140) uniform Filter
{
    ivec4 filterConfig;     // Cube face drawn, sample count, face size of the source, unused.
    vec4  filterParams;     // Roughness, level bias, size of the level drawn, largest value written.
};

const float Pi = 3.14159265358979;

// Returns the direction through point `uv` of cube face `face`, with `uv` from -1 to 1 along the
// face's `s` and `t` coordinates. The table is the face selection of the OpenGL, Vulkan and
// Direct3D specifications, inverted.
vec3 cubeDirection(int face, vec2 uv)
{
    if (face == 0)
        return vec3(1.0, -uv.y, -uv.x);
    if (face == 1)
        return vec3(-1.0, -uv.y, uv.x);
    if (face == 2)
        return vec3(uv.x, 1.0, uv.y);
    if (face == 3)
        return vec3(uv.x, -1.0, -uv.y);
    if (face == 4)
        return vec3(uv.x, -uv.y, 1.0);
    return vec3(-uv.x, -uv.y, -1.0);
}

// Returns the position of the fragment on the face or table drawn, from -1 to 1. The first row of
// the level is the row of `t` zero on every backend.
vec2 faceCoordinate()
{
    return gl_FragCoord.xy / filterParams.z * 2.0 - 1.0;
}

// Returns the base-two radical inverse of `bits`, the second Hammersley coordinate.
float radicalInverse(uint bits)
{
    bits = (bits << 16u) | (bits >> 16u);
    bits = ((bits & 0x55555555u) << 1u) | ((bits & 0xAAAAAAAAu) >> 1u);
    bits = ((bits & 0x33333333u) << 2u) | ((bits & 0xCCCCCCCCu) >> 2u);
    bits = ((bits & 0x0F0F0F0Fu) << 4u) | ((bits & 0xF0F0F0F0u) >> 4u);
    bits = ((bits & 0x00FF00FFu) << 8u) | ((bits & 0xFF00FF00u) >> 8u);
    return float(bits) * 2.3283064365386963e-10;
}

vec2 hammersley(int index, int count)
{
    return vec2(float(index) / float(count), radicalInverse(uint(index)));
}

// Returns a tangent frame whose third axis is `normal`.
mat3 tangentFrame(vec3 normal)
{
    vec3  bitangent = vec3(0.0, 1.0, 0.0);
    float up        = dot(normal, bitangent);
    if (1.0 - abs(up) <= 1e-7)
        bitangent = vec3(0.0, 0.0, up > 0.0 ? 1.0 : -1.0);
    vec3 tangent = normalize(cross(bitangent, normal));
    return mat3(tangent, cross(normal, tangent), normal);
}

// GGX normal distribution of a half vector at cosine `nh` from the normal, for `alpha`, the
// square of the perceptual roughness.
float ggxDistribution(float nh, float alpha)
{
    float a = nh * alpha;
    float k = alpha / (1.0 - nh * nh + a * a);
    return k * k / Pi;
}

// Returns GGX half vector `index` of `count` around `normal`, and in `w` the density of the
// reflected direction it gives when the view is the normal.
vec4 ggxSample(int index, int count, vec3 normal, float roughness)
{
    vec2  xi       = hammersley(index, count);
    float alpha    = roughness * roughness;
    float cosTheta = clamp(sqrt((1.0 - xi.y) / (1.0 + (alpha * alpha - 1.0) * xi.y)), 0.0, 1.0);
    float sinTheta = sqrt(1.0 - cosTheta * cosTheta);
    float phi      = 2.0 * Pi * xi.x;
    vec3  local    = vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
    return vec4(normalize(tangentFrame(normal) * local), ggxDistribution(cosTheta, alpha) / 4.0);
}
