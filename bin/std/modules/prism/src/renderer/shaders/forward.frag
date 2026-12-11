#version 330 core

layout(std140) uniform Frame
{
    mat4 viewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;
    vec4 lightColor;
    vec4 skyColor;
    vec4 groundColor;
    vec4 exposure;      // Exposure scale in X, applied before the color is stored.
};

layout(std140) uniform Material
{
    vec4 baseColor;
    vec4 emissive;
    vec4 surface;     // Metallic, roughness, normal scale, occlusion strength.
    vec4 texCoords[10]; // Two rows per texture unit: the transform, its offset and the set.
};

layout(std140) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};

// Color maps are sRGB textures, decoded when sampled; the others hold linear data.
uniform sampler2D baseColorMap;
uniform sampler2D metallicRoughnessMap;     // Roughness in green, metalness in blue.
uniform sampler2D normalMap;                // Tangent-space normal.
uniform sampler2D occlusionMap;             // Ambient occlusion in red.
uniform sampler2D emissiveMap;

in vec3 worldPosition;
in vec3 worldNormal;
in vec4 worldTangent;
in vec2 texCoord;
in vec2 texCoord1;

out vec4 fragment;

// The coordinates where texture unit `unit` is read: its set, then its texture transform.
vec2 uvFor(int unit)
{
    vec4 u  = texCoords[unit * 2];
    vec4 v  = texCoords[unit * 2 + 1];
    vec2 uv = u.w > 0.5 ? texCoord1 : texCoord;
    return vec2(dot(u.xy, uv) + u.z, dot(v.xy, uv) + v.z);
}

const float Pi = 3.14159265;

void main()
{
    vec4  albedo    = baseColor * texture(baseColorMap, uvFor(0));
    vec4  material  = texture(metallicRoughnessMap, uvFor(1));
    float metallic  = clamp(surface.x * material.b, 0.0, 1.0);
    float roughness = clamp(surface.y * material.g, 0.04, 1.0);
    float occlusion = mix(1.0, texture(occlusionMap, uvFor(3)).r, clamp(surface.w, 0.0, 1.0));

    // The normal map tilts the normal in the tangent frame. Without texture coordinates the
    // tangent is zero and the interpolated normal stays.
    vec3 n = normalize(worldNormal);
    vec3 t = worldTangent.xyz - n * dot(n, worldTangent.xyz);
    if (dot(t, t) > 1e-12)
    {
        t = normalize(t);
        vec3 b      = cross(n, t) * (worldTangent.w < 0.0 ? -1.0 : 1.0);
        vec3 tilted = texture(normalMap, uvFor(2)).rgb * 2.0 - 1.0;
        n = normalize(mat3(t, b, n) * vec3(tilted.xy * surface.z, tilted.z));
    }

    // A back face is seen from the other side of the surface.
    if (!gl_FrontFacing)
        n = -n;
    vec3 v = normalize(cameraPosition.xyz - worldPosition);
    vec3 l = normalize(lightDirection.xyz);
    vec3 h = normalize(l + v);

    float nl = max(dot(n, l), 0.0);
    float nv = max(dot(n, v), 1e-4);
    float nh = max(dot(n, h), 0.0);
    float vh = max(dot(v, h), 0.0);

    // Cook-Torrance with a GGX distribution, Schlick Fresnel and Smith-Schlick visibility.
    vec3  f0 = mix(vec3(0.04), albedo.rgb, metallic);
    vec3  f  = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
    float a  = roughness * roughness;
    float a2 = a * a;
    float d  = nh * nh * (a2 - 1.0) + 1.0;
    float k  = a * 0.5;
    float g  = nl / (nl * (1.0 - k) + k) * nv / (nv * (1.0 - k) + k);

    vec3 specular = f * (a2 / (Pi * d * d)) * g / max(4.0 * nl * nv, 1e-4);
    vec3 diffuse  = (1.0 - f) * (1.0 - metallic) * albedo.rgb / Pi;
    vec3 color    = (diffuse + specular) * lightColor.rgb * nl;

    // A sky and ground gradient stands in for image-based lighting.
    vec3 ambient = mix(groundColor.rgb, skyColor.rgb, n.y * 0.5 + 0.5);
    color += ambient * ((1.0 - metallic) * albedo.rgb + f0) * occlusion;
    color += emissive.rgb * texture(emissiveMap, uvFor(4)).rgb;

    // The target holds linear, pre-exposed radiance; alpha marks the covered samples, which the
    // output pass composites over the background.
    fragment = vec4(color * exposure.x, 1.0);
}
