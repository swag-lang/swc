#version 330 core

layout(std140) uniform Frame
{
    mat4 viewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;
    vec4 lightColor;
    vec4 skyColor;
    vec4 groundColor;
};

layout(std140) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
    vec4 baseColor;
    vec4 emissive;
    vec4 surface;     // Metallic, roughness.
};

uniform sampler2D baseColorMap;

in vec3 worldPosition;
in vec3 worldNormal;
in vec2 texCoord;

out vec4 fragment;

const float Pi = 3.14159265;

void main()
{
    vec4  albedo    = baseColor * texture(baseColorMap, texCoord);
    float metallic  = clamp(surface.x, 0.0, 1.0);
    float roughness = clamp(surface.y, 0.04, 1.0);

    vec3 n = normalize(worldNormal);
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
    color += ambient * ((1.0 - metallic) * albedo.rgb + f0);
    color += emissive.rgb;

    // Tone map, then encode for display: targets store sRGB values.
    color    = color / (1.0 + color);
    fragment = vec4(pow(color, vec3(1.0 / 2.2)), 1.0);
}
