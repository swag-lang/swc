// Shared code of the environment filter passes, after the Khronos glTF Sample Viewer
// (source/shaders/ibl_filtering.frag). Inserted after the BRDF terms of brdf.glsl.

// The push constants of a filter pass, as Prism.FilterConstants packs them.
PRISM_PUSH_CONSTANTS
{
    ivec4 filterConfig;     // Cube face drawn, sample count, face size of the source, unused.
    vec4  filterParams;     // Roughness, level bias, size of the level drawn, largest value written.
    uvec2 filterSource;     // Texture and sampler table entries of the image read.
};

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
#ifndef PRISM_PROJECT_CUBE
vec2 faceCoordinate()
{
    return gl_FragCoord.xy / filterParams.z * 2.0 - 1.0;
}
#endif

// Returns the base-two radical inverse of `bits`, the second Hammersley coordinate.
float radicalInverse(uint bits)
{
    return float(bitfieldReverse(bits)) * 2.3283064365386963e-10;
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

// Returns GGX half vector `index` of `count` in `frame`, and in `w` the density of the
// reflected direction it gives when the view is the normal.
vec4 ggxSample(int index, int count, mat3 frame, float roughness)
{
    vec2  xi       = hammersley(index, count);
    float alpha    = roughness * roughness;
    float cosTheta = clamp(sqrt((1.0 - xi.y) / (1.0 + (alpha * alpha - 1.0) * xi.y)), 0.0, 1.0);
    float sinTheta = sqrt(1.0 - cosTheta * cosTheta);
    float phi      = 2.0 * Pi * xi.x;
    vec3  local    = vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
    return vec4(normalize(frame * local), distributionGgx(cosTheta, alpha) / 4.0);
}
