// Evaluation of a glTF material, after the Khronos glTF Sample Viewer (source/shaders/pbr.frag,
// material_info.glsl, ibl.glsl, punctual.glsl and iridescence.glsl).
//
// These functions take the interpolated attributes of a surface and return the radiance it sends
// toward the viewer. They read the material record and maps, the frame constants and the
// environment, and nothing of the pass that calls them, so the opaque pass, the transparent pass
// and a future visibility-buffer resolve shade with the same code. Inserted after the prelude,
// the BRDF terms, the image-based lighting chunk and, with PRISM_LIGHTS, the lights. Features and
// maps are selected by the `MATERIAL_*` and `HAS_*_MAP` defines of the permutation.
//
// Beyond the Sample Viewer, the lighting adds specular anti-aliasing of normal-mapped surfaces
// (Tokuyoshi and Kaplanyan), the multiple-scattering energy of the GGX lobe on analytic lights,
// and a specular occlusion apart from the diffuse one (Lagarde). PRISM_AMBIENT_OCCLUSION lets the
// including stage provide `vec4 ambientOcclusion(Surface s)`, a bent normal and a visibility,
// which a screen-space pass computes; the material's own occlusion stands alone without it. The
// opaque pass provides it from the screen-space ambient occlusion when the stage does not.

// The record of the draw's material: its fields read as the mat* names below.
// A visibility-buffer resolve names the material of its pixel instead (visibility.glsl).
#ifndef MATERIAL_INDEX
#define MATERIAL_INDEX prismPush.materialIndex
#endif
#define MATERIAL_RECORD prismBuffer(prismMaterialTables, prismPush.materialTable).records[MATERIAL_INDEX]
#define matBaseColor           (MATERIAL_RECORD.baseColor)
#define matEmissive            (MATERIAL_RECORD.emissive)
#define matSurface             (MATERIAL_RECORD.surface)
#define matDielectric          (MATERIAL_RECORD.dielectric)
#define matSpecularColor       (MATERIAL_RECORD.specularColor)
#define matClearcoat           (MATERIAL_RECORD.clearcoat)
#define matSheen               (MATERIAL_RECORD.sheen)
#define matVolume              (MATERIAL_RECORD.volume)
#define matAttenuationColor    (MATERIAL_RECORD.attenuationColor)
#define matIridescence         (MATERIAL_RECORD.iridescence)
#define matAnisotropy          (MATERIAL_RECORD.anisotropy)
#define matDiffuseTransmission (MATERIAL_RECORD.diffuseTransmission)
#define matSubsurfaceRadius    (MATERIAL_RECORD.subsurfaceRadius)
#define matSubsurfaceColor     (MATERIAL_RECORD.subsurfaceColor)
#define matTextures            (MATERIAL_RECORD.textures)

// The map of texture slot `slot`, read through the bindless tables.
#define materialMap(slot) prismTexture2D(none, MATERIAL_RECORD.maps[slot].x, MATERIAL_RECORD.maps[slot].y)

// Samples a map with the level bias of the frame: negative when the frame renders below its
// output size and the temporal upscaler restores the detail of the output size (std.prism.034).
// A visibility-buffer resolve samples with the gradients of its triangle instead.
#ifndef materialTexture
#define materialTexture(map, uv) texture(map, uv, viewport.w)
#endif

// Filter scalar lobe parameters over the shading footprint. Keep normal
// maps (including their separate Z plane) at the detail of the base color.
// filteredRoughness accounts for their unresolved slopes and derivatives.
#ifdef PASS_VISIBILITY_RESOLVE
#define lobeTexture(map, uv) textureGrad(map, uv, resolveUvDx, resolveUvDy)
#else
#define lobeTexture(map, uv) texture(map, uv)
#endif

#define baseColorMap                materialMap(SlotBaseColor)
#define metallicRoughnessMap        materialMap(SlotMetallicRoughness)
#define normalMap                   materialMap(SlotNormal)
#define occlusionMap                materialMap(SlotOcclusion)
#define emissiveMap                 materialMap(SlotEmissive)
#define clearcoatMap                materialMap(SlotClearcoat)
#define clearcoatRoughnessMap       materialMap(SlotClearcoatRoughness)
#define clearcoatNormalMap          materialMap(SlotClearcoatNormal)
#define sheenColorMap               materialMap(SlotSheenColor)
#define sheenRoughnessMap           materialMap(SlotSheenRoughness)
#define transmissionMap             materialMap(SlotTransmission)
#define thicknessMap                materialMap(SlotThickness)
#define specularMap                 materialMap(SlotSpecular)
#define specularColorMap            materialMap(SlotSpecularColor)
#define iridescenceMap              materialMap(SlotIridescence)
#define iridescenceThicknessMap     materialMap(SlotIridescenceThickness)
#define anisotropyMap               materialMap(SlotAnisotropy)
#define diffuseTransmissionMap      materialMap(SlotDiffuseTransmission)
#define diffuseTransmissionColorMap materialMap(SlotDiffuseTransmissionColor)
#define opacityMap                  materialMap(SlotOpacity)

#ifdef MATERIAL_TRANSMISSION
#define transmissionImage prismTexture2D(none, prismFrame.transmissionSource.x, prismFrame.transmissionSource.y)
#endif

// Texture slots, as Prism.TextureSlot numbers them.
const int SlotBaseColor                = 0;
const int SlotMetallicRoughness        = 1;
const int SlotNormal                   = 2;
const int SlotOcclusion                = 3;
const int SlotEmissive                 = 4;
const int SlotClearcoat                = 5;
const int SlotClearcoatRoughness       = 6;
const int SlotClearcoatNormal          = 7;
const int SlotSheenColor               = 8;
const int SlotSheenRoughness           = 9;
const int SlotTransmission             = 10;
const int SlotThickness                = 11;
const int SlotSpecular                 = 12;
const int SlotSpecularColor            = 13;
const int SlotIridescence              = 14;
const int SlotIridescenceThickness     = 15;
const int SlotAnisotropy               = 16;
const int SlotDiffuseTransmission      = 17;
#ifdef SHARED_TRANSMISSION_COLOR
const int SlotDiffuseTransmissionColor = SlotBaseColor;
#else
const int SlotDiffuseTransmissionColor = 18;
#endif
const int SlotOpacity                  = 19;

// The attributes of a surface point, interpolated by the rasterizer or rebuilt from a visibility buffer.
struct Surface
{
    vec3 position;        // World position.
    vec3 normal;          // World normal, not normalized.
    vec4 tangent;         // World tangent and bitangent sign; zero without a tangent frame.
    vec2 texCoords[4];    // Texture coordinate sets.
    vec4 color;           // Vertex color, white without one.
    bool frontFacing;     // Whether the front of the triangle faces the viewer.
};

// What the material is at one surface point, its textures read.
struct MaterialInfo
{
    vec4  baseColor;
    vec3  n;                        // Shading normal, toward the viewer's side.
    vec3  ng;                       // Interpolated normal, on the same side.
    vec3  t;                        // Tangent frame of the normal map.
    vec3  b;
    float metallic;
    float perceptualRoughness;
    float alphaRoughness;
    vec2  ggxAlbedo;                // Split sum shared by the environment and direct lights.
#ifdef MATERIAL_IRIDESCENCE
    vec3  filmMetal;
    vec3  filmDielectric;
#endif
    float ior;
    vec3  f0Dielectric;
    vec3  f90Dielectric;
    float specularWeight;
    float occlusion;                // Visibility of the diffuse ambient light.
    float nearSpecularVisibility;   // Visibility of the reflection within the screen-space occlusion radius.
    float specularOcclusion;        // Visibility of the specular ambient light.
    float ambientVisibility;        // Ambient visibility the stage provides, one without it; apart from `occlusion`.
    vec3  bentNormal;               // Average unoccluded direction, which ambient diffuse light is read along.
    vec3  emissive;
    float clearcoatFactor;
    float clearcoatRoughness;
    vec3  clearcoatNormal;
    float clearcoatF0;
    vec3  sheenColor;
    float sheenRoughness;
    float sheenAlbedo;              // View-dependent albedo shared by all light sources.
    float transmissionFactor;
    float thickness;
    bool  refractionPlane;
    vec3  attenuationColor;
    float attenuationDistance;
    float dispersion;
    float iridescenceFactor;
    float iridescenceIor;
    float iridescenceThickness;
    float anisotropyStrength;
    vec3  anisotropicT;
    vec3  anisotropicB;
    float diffuseTransmissionFactor;
    vec3  diffuseTransmissionColor;
#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    float diffuseTransmissionDirectionality;
    float subsurface;
    vec3  subsurfaceWidth;
    vec3  subsurfaceColor;
#endif
#ifdef MATERIAL_FIBER
    float fiberTilt;
    vec3  fiberAxis;
    vec2  fiberView;
    float fiberViewAngle;
    float fiberWidth;
    float fiberSpread;
    float fiberF0;
#endif
#ifdef MATERIAL_SPECULAR
    vec4 iris;
    vec3 irisPoint;
#endif
};

float maxComponent(vec3 value)
{
    return max(max(value.r, value.g), value.b);
}

// Returns the coordinates texture slot `slot` reads at `s`: its set, then its transform.
vec2 materialTexCoord(Surface s, int slot)
{
#if TEXCOORD_SETS == 1
    vec2 uv = s.texCoords[0];
#else
    vec2 uv = s.texCoords[clamp(int(matTextures[slot * 2].w), 0, 3)];
#endif
#if defined(MATERIAL_TEXTURE_TRANSFORM) || defined(FALLBACK_MATERIAL)
    vec4 row0 = matTextures[slot * 2];
    vec4 row1 = matTextures[slot * 2 + 1];
    uv = vec2(dot(row0.xy, uv) + row0.z, dot(row1.xy, uv) + row1.z);
#endif
#ifdef PASS_VISIBILITY_RESOLVE
    // The gradients of the lookup that reads these coordinates, through the same transform.
    int set = clamp(int(matTextures[slot * 2].w), 0, 3);
    resolveUvDx = resolveTexCoordDx[set];
    resolveUvDy = resolveTexCoordDy[set];
#if defined(MATERIAL_TEXTURE_TRANSFORM) || defined(FALLBACK_MATERIAL)
    resolveUvDx = vec2(dot(row0.xy, resolveUvDx), dot(row1.xy, resolveUvDx));
    resolveUvDy = vec2(dot(row0.xy, resolveUvDy), dot(row1.xy, resolveUvDy));
#endif
#endif
    return uv;
}

// The metallic-roughness map stores height in R when parallax depth is positive.
void applyParallax(inout Surface s)
{
    float depth = matSpecularColor.w;
    if (depth <= 0.0 || MATERIAL_RECORD.maps[SlotMetallicRoughness].x == 0u || dot(s.tangent.xyz, s.tangent.xyz) <= 1e-12)
        return;

    vec3 n = normalize(s.normal);
    vec3 t = s.tangent.xyz - n * dot(n, s.tangent.xyz);
    if (dot(t, t) <= 1e-12)
        return;
    t = normalize(t);
    vec3 b = cross(n, t) * (s.tangent.w < 0.0 ? -1.0 : 1.0);
    if (!s.frontFacing)
    {
        n = -n;
        t = -t;
        b = -b;
    }
    vec2 uv = materialTexCoord(s, SlotMetallicRoughness);
#ifdef PASS_VISIBILITY_RESOLVE
    vec2 dx = resolveUvDx;
    vec2 dy = resolveUvDy;
#else
    vec2 dx = dFdx(uv);
    vec2 dy = dFdy(uv);
#endif

    vec3 view = normalize(towardCamera(s.position));
    float z = dot(view, n);
    if (z <= 0.08)
        return;

    vec2 direction = vec2(dot(view, t), dot(view, b));
    float grazing = clamp((z - 0.08) / 0.14, 0.0, 1.0);
    vec2 travel = direction * (depth * grazing / max(z, 0.22));
    vec2 row0 = matTextures[SlotMetallicRoughness * 2].xy;
    vec2 row1 = matTextures[SlotMetallicRoughness * 2 + 1].xy;
    vec2 delta = vec2(dot(row0, travel), dot(row1, travel));
    float mipScale = exp2(viewport.w);
    uint count = uint(8.0 + 24.0 * (1.0 - clamp(z, 0.0, 1.0)));
    float step = 1.0 / float(count);
    float previous = clamp(textureGrad(metallicRoughnessMap, uv, dx * mipScale, dy * mipScale).r, 0.0, 1.0) - 1.0;
    if (previous >= 0.0)
        return;
    for (uint layer = 1u; layer <= count; ++layer)
    {
        float tLayer = float(layer) * step;
        float height = clamp(textureGrad(metallicRoughnessMap, uv - delta * tLayer, dx * mipScale, dy * mipScale).r, 0.0, 1.0);
        float hit = tLayer + height - 1.0;
        if (hit >= 0.0)
        {
            float fraction = clamp(hit / max(hit - previous, 1e-6), 0.0, 1.0);
            s.texCoords[0] -= travel * (tLayer - step * fraction);
            return;
        }
        previous = hit;
    }
    s.texCoords[0] -= travel;
}

// A rendered view stores display-encoded RGB in a plain RGBA8 target.
vec4 decodeViewColor(vec4 color, int slot)
{
#if defined(VIEW_TEXTURES) || defined(FALLBACK_MATERIAL)
    if ((uint(matEmissive.w) & (1u << uint(slot))) != 0u)
    {
        vec3 rgb = color.rgb;
        color.rgb = mix(rgb / 12.92, pow((rgb + 0.055) / 1.055, vec3(2.4)), greaterThan(rgb, vec3(0.04045)));
    }
#endif
    return color;
}

// Returns the base color and opacity at `s` from the factors, maps and vertex color.
vec4 evaluateBaseColor(Surface s)
{
    vec4 color = matBaseColor;
#ifdef HAS_BASE_COLOR_MAP
    color *= decodeViewColor(materialTexture(baseColorMap, materialTexCoord(s, SlotBaseColor)), SlotBaseColor);
#elif defined(FALLBACK_MATERIAL)
    if (MATERIAL_RECORD.maps[SlotBaseColor].x != 0u)
        color *= decodeViewColor(materialTexture(baseColorMap, materialTexCoord(s, SlotBaseColor)), SlotBaseColor);
#endif
#ifdef HAS_OPACITY_MAP
    color.a *= materialTexture(opacityMap, materialTexCoord(s, SlotOpacity)).r;
#elif defined(FALLBACK_MATERIAL)
    if (MATERIAL_RECORD.maps[SlotOpacity].x != 0u)
        color.a *= materialTexture(opacityMap, materialTexCoord(s, SlotOpacity)).r;
#endif
#ifdef HAS_VERTEX_COLOR
    color *= s.color;
#endif
    return color;
}

// Returns the alpha cutoff of a masked material.
float materialAlphaCutoff()
{
    return matDielectric.z;
}

vec3 decodeNormalMap(vec3 mapped, vec2 uv, int slot)
{
    // The companion carries the filtered Z and uses the same sampling state as the BC5 plane.
    uint normalZ = uint(matTextures[slot * 2 + 1].w);
    if (normalZ != 0u && (uint(matEmissive.w) & (1u << uint(slot))) == 0u)
    {
        mapped.b = materialTexture(prismTexture2D(none, normalZ, MATERIAL_RECORD.maps[slot].y), uv).r;
    }

    // A two-channel normal map has zero blue, including in cooked packs whose source
    // had no Z channel. Reconstruct the outward Z from XY. RGB normal maps encode an
    // outward Z at or above 0.5 and keep that value, including after mip filtering.
    if (mapped.b == 0.0)
    {
        vec2 xy = mapped.rg * 2.0 - 1.0;
        mapped.b = 0.5 + 0.5 * sqrt(max(1.0 - dot(xy, xy), 0.0));
    }
    return mapped;
}

struct TerrainSurfacePoint
{
    vec3 color;
    vec3 tangentNormal;
    float roughness, metallic, variance;
};

#define terrainLayerRecord(index) prismBuffer(prismMaterialTables, prismPush.materialTable).records[index]

vec4 terrainTexel(uint layer, int slot, vec2 uv, vec2 dx, vec2 dy, vec4 fallback)
{
    uvec2 map = terrainLayerRecord(layer).maps[slot];
    if (map.x == 0u)
        return fallback;

    vec4 first  = terrainLayerRecord(layer).textures[slot * 2];
    vec4 second = terrainLayerRecord(layer).textures[slot * 2 + 1];
    mat2 rows = transpose(mat2(first.xy, second.xy));
    vec2 at = rows * uv + vec2(first.z, second.z);
    vec2 sx = rows * dx;
    vec2 sy = rows * dy;
    vec4 result = textureGrad(prismTexture2D(none, map.x, map.y), at, sx, sy);
    if (slot == SlotNormal)
    {
        uint third = uint(second.w);
        if (third != 0u)
            result.b = textureGrad(prismTexture2D(none, third, map.y), at, sx, sy).r;
        else if (result.b == 0.0)
        {
            vec2 xy = result.rg * 2.0 - 1.0;
            result.b = 0.5 + 0.5 * sqrt(max(1.0 - dot(xy, xy), 0.0));
        }
    }
    return result;
}

TerrainSurfacePoint evaluateTerrainPlane(vec4 colorWeights, vec2 uv, vec2 dx, vec2 dy)
{
    float warp = MATERIAL_RECORD.terrainMacro;
    if (warp > 0.0)
    {
        vec2 at = terrainDetailUv(uv, warp);
        dx = terrainDetailUv(uv + dx, warp) - at;
        dy = terrainDetailUv(uv + dy, warp) - at;
        uv = at;
    }
    uvec4 layers = MATERIAL_RECORD.terrainLayers;
    vec4 paint = mix(vec4(0.0), clamp(colorWeights, 0.0, 1.0), notEqual(layers, uvec4(0u)));
    if (dot(paint, vec4(1.0)) <= 1e-6)
        paint = vec4(1.0, 0.0, 0.0, 0.0);

    vec4 sr[4];
    vec4 heights = vec4(0.0);
    for (int i = 0; i < 4; ++i)
    {
        if (layers[i] == 0u || paint[i] <= 0.0)
            continue;
        sr[i] = terrainTexel(layers[i] - 1u, SlotMetallicRoughness, uv, dx, dy, vec4(0.5, 1.0, 1.0, 1.0));
        heights[i] = clamp(sr[i].r, 0.0, 1.0);
    }

    vec4 relief = 1.0 + heights * MATERIAL_RECORD.terrainParameters.x;
    vec4 weights = paint * relief * relief;
    weights /= dot(weights, vec4(1.0));
    TerrainSurfacePoint result = TerrainSurfacePoint(vec3(0.0), vec3(0.0), 0.0, 0.0, 0.0);
    float scale = exp2(viewport.w);
    for (int i = 0; i < 4; ++i)
    {
        if (weights[i] <= 0.0)
            continue;
        uint layer = layers[i] - 1u;
        vec4 surface = terrainLayerRecord(layer).surface;
        vec3 color = terrainTexel(layer, SlotBaseColor, uv, dx * scale, dy * scale, vec4(1.0)).rgb;
        vec3 n = terrainTexel(layer, SlotNormal, uv, dx * scale, dy * scale, vec4(0.5, 0.5, 1.0, 1.0)).xyz * 2.0 - 1.0;
        float r = clamp(sr[i].g * surface.y, 0.0, 1.0);
        float m = clamp(sr[i].b * surface.x, 0.0, 1.0);
        result.color += color * terrainLayerRecord(layer).baseColor.rgb * weights[i];
        result.roughness += r * r * weights[i];
        result.metallic += m * weights[i];
        result.tangentNormal += vec3(n.xy * surface.z, n.z) * weights[i];
    }

    float meanLength = min(length(result.tangentNormal) + 0.0068, 1.0);
    result.variance = (1.0 - meanLength) / max(meanLength, 1e-4);
    result.color *= matBaseColor.rgb;
    result.roughness = sqrt(result.roughness);
    return result;
}

vec2 terrainPlanar(vec3 value, int axis)
{
    return axis == 0 ? value.zy : axis == 1 ? value.xz : value.xy;
}

vec3 terrainProjectedNormal(vec3 value, vec3 normal, int axis)
{
    vec3 tilt = axis == 0 ? vec3(0.0, value.y, value.x) :
                axis == 1 ? vec3(value.x, 0.0, value.y) : vec3(value.xy, 0.0);
    return normal * (value.z - dot(tilt, normal)) + tilt;
}

TerrainSurfacePoint evaluateTerrain(Surface s, vec3 normal)
{
    vec2 uv = s.texCoords[0];
#ifdef PASS_VISIBILITY_RESOLVE
    vec2 dx = resolveTexCoordDx[0];
    vec2 dy = resolveTexCoordDy[0];
    float zx = resolvePositionDx.y;
    float zy = resolvePositionDy.y;
#else
    vec2 dx = dFdx(uv);
    vec2 dy = dFdy(uv);
    float zx = dFdx(s.position.y);
    float zy = dFdy(s.position.y);
#endif
    float scale = MATERIAL_RECORD.terrainParameters.y;
    float macro = terrainMacroGain(uv, MATERIAL_RECORD.terrainMacro);
    if (scale == 0.0)
    {
        TerrainSurfacePoint flatSurface = evaluateTerrainPlane(s.color, uv, dx, dy);
        flatSurface.color *= macro;
        return flatSurface;
    }

    vec3 point = vec3(uv.x, s.position.y * scale, uv.y);
    vec3 gx = vec3(dx.x, zx * scale, dx.y);
    vec3 gy = vec3(dy.x, zy * scale, dy.y);
    vec3 square = normal * normal;
    vec3 weights = clamp(square * square - 0.015, 0.0, 1.0);
    float total = dot(weights, vec3(1.0));
    weights = total > 1e-6 ? weights / total : vec3(0.0, 1.0, 0.0);
    TerrainSurfacePoint result = TerrainSurfacePoint(vec3(0.0), vec3(0.0), 0.0, 0.0, 0.0);
    for (int axis = 0; axis < 3; ++axis)
    {
        float weight = weights[axis];
        if (weight <= 0.0)
            continue;
        TerrainSurfacePoint surface = evaluateTerrainPlane(s.color, terrainPlanar(point, axis), terrainPlanar(gx, axis), terrainPlanar(gy, axis));
        result.color += surface.color * weight;
        result.metallic += surface.metallic * weight;
        result.roughness += surface.roughness * surface.roughness * weight;
        result.tangentNormal += terrainProjectedNormal(surface.tangentNormal, normal, axis) * weight;
        result.variance += surface.variance * weight;
    }
    result.roughness = sqrt(result.roughness);
    result.color *= macro;
    return result;
}

// Returns the normal a tangent-space map tilts the frame `t`, `b`, `ng` to.
vec3 tiltNormal(vec3 mapped, float scale, vec3 t, vec3 b, vec3 ng, out float slopeVariance)
{
    vec3 tilted = mapped * 2.0 - 1.0;
    // Filtering unit normals shortens their mean. Its missing length measures
    // the unresolved spread of slopes (Toksvig). Allow for RGB8 quantization so
    // a constant tilted normal keeps the authored lobe at every mip level.
    float meanLength = min(length(tilted) + 0.0068, 1.0);
    slopeVariance = scale * scale * (1.0 - meanLength) / max(meanLength, 1e-4);
    vec3 n = mat3(t, b, ng) * vec3(tilted.xy * scale, tilted.z);
    float n2 = dot(n, n);
    return n2 > 1e-12 ? n * inversesqrt(n2) : ng;
}

#ifdef PASS_VISIBILITY_RESOLVE
// The step from a pixel to the other pixel of its pair in the pixel quad. The derivatives of the
// forward pass difference both pixels of a pair from the even one to the odd one.
#define resolveQuadStep vec2((int(gl_FragCoord.x) & 1) == 0 ? 1.0 : -1.0, (int(gl_FragCoord.y) & 1) == 0 ? 1.0 : -1.0)

// Build the neighboring frame from the same triangle as the center,
// even where another primitive occupies the neighboring pixel.
#define resolveMapNormal(map, uv, offset, slot, scale, ng, tangent) \
    resolveTiltedNormal(decodeNormalMap(materialTexture(map, (uv) + (offset)).rgb, (uv) + (offset), slot), scale, ng, tangent)
vec3 resolveTiltedNormal(vec3 mapped, float scale, vec3 ng, vec4 tangent)
{
    vec3 t = tangent.xyz - ng * dot(ng, tangent.xyz);
    float t2 = dot(t, t);
    if (t2 <= 1e-12)
        return ng;
    t *= (resolveFrontFacing ? 1.0 : -1.0) * inversesqrt(t2);
    vec3 b = cross(ng, t) * (tangent.w < 0.0 ? -1.0 : 1.0) * (resolveFrontFacing ? 1.0 : -1.0);
    float unused;
    return tiltNormal(mapped, scale, t, b, ng, unused);
}
#endif

// Widens a perceptual `roughness` by the variation of the unit normal `n` across the pixel, so
// that a lobe narrower than the normals it covers does not alias: Tokuyoshi and Kaplanyan,
// "Improved Geometric Specular Antialiasing" (2019), with their kernel variance and clamp.
float filteredRoughness(vec3 n, float roughness, float slopeVariance)
{
#ifdef PASS_VISIBILITY_RESOLVE
    vec3  dx       = resolveNormalDx;
    vec3  dy       = resolveNormalDy;
#else
    vec3  dx       = dFdx(n);
    vec3  dy       = dFdy(n);
#endif
    float variance = 0.15915494 * (dot(dx, dx) + dot(dy, dy));
    float kernel   = min(2.0 * variance + slopeVariance, 0.18);
    float alpha2   = roughness * roughness * roughness * roughness;
    return sqrt(sqrt(clamp(alpha2 + kernel, 0.0, 1.0)));
}

#ifdef PRISM_SURFACE_LAYERS
struct WetnessSource
{
    vec4 domain;
    vec4 field;
};
PRISM_BUFFER(WetnessSources) { WetnessSource sources[]; } PRISM_BUFFER_INSTANCE(prismWetnessTables);

float wetnessAt(uvec4 sources, vec3 position)
{
    float coverage = 0.0;
    float immersion = 0.0;
    for (uint i = 0u; i < sources.y; ++i)
    {
        WetnessSource field = prismBuffer(prismWetnessTables, sources.x).sources[i];
        vec2 uv = (position.xz - field.domain.xy) * field.domain.zw;
        if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0))))
            continue;

        vec4 column = textureLod(prismTexture2D(none, floatBitsToUint(field.field.x), sources.z), uv, 0.0);
        if (column.y > 0.001)
        {
            float height = position.y - field.field.y - column.x / column.y;
            coverage = max(coverage, column.y * (1.0 - smoothstep(-0.035, 0.09, height)));
        }

        // The film is at the air/solid interface. The live water surface
        // supplies the reflection and refraction on a submerged bed.
        float flooded = smoothstep(0.004, 0.008, column.w);
        float exposed = smoothstep(-0.005, 0.022, position.y - column.z);
        immersion = max(immersion, flooded * (1.0 - exposed));
    }
    return coverage * (1.0 - immersion);
}

// Grid origin, scale, cell counts, 3D cell ranges, inverse projection rows and ordered cell lists.
PRISM_BUFFER(DecalRecords) { vec4 rows[]; } PRISM_BUFFER_INSTANCE(prismDecalTables);

vec4 decalSample(uvec2 map, vec2 uv, vec2 dx, vec2 dy)
{
    return textureGrad(prismTexture2D(none, map.x, map.y), uv, dx, dy);
}

void projectDecals(inout MaterialInfo m, vec3 position)
{
    uint table = uint(matAttenuationColor.w);
    #define DECAL_ROW(i) prismBuffer(prismDecalTables, table).rows[i]
    vec3 size = DECAL_ROW(2).xyz;
    vec3 relative = (position - DECAL_ROW(0).xyz) * DECAL_ROW(1).xyz;
    uvec3 cell = uvec3(clamp(relative, vec3(0), size - 1.0));
    uint index = (cell.z * uint(size.y) + cell.y) * uint(size.x) + cell.x;
    uvec2 range = floatBitsToUint(DECAL_ROW(3u + index).xy);
#ifdef PASS_VISIBILITY_RESOLVE
    vec3 dx = resolvePositionDx;
    vec3 dy = resolvePositionDy;
#else
    vec3 dx = dFdx(position);
    vec3 dy = dFdy(position);
#endif
    for (uint i = range.x; i < range.y; ++i)
    {
        uint first = floatBitsToUint(DECAL_ROW(i).x);
        vec4 depth = DECAL_ROW(first);
        vec4 v = DECAL_ROW(first + 1u);
        vec4 u = DECAL_ROW(first + 2u);
        vec4 p = vec4(position, 1.0);
        vec3 local = vec3(dot(u, p), dot(v, p), dot(depth, p));
        if (any(greaterThan(abs(local), vec3(1.0))))
            continue;

        vec4 projector = DECAL_ROW(first + 3u);
        float coverage = projector.z == 0.0 ? 4.0 - 4.0 * abs(local.z) : dot(depth.xyz, m.ng) * projector.z;
        if (coverage <= 0.0)
            continue;
        uvec2 binding = uvec2(projector.xy);
        uint material = binding.x;
        #define PROJECTOR prismBuffer(prismMaterialTables, prismPush.materialTable).records[nonuniformEXT(material)]
        vec2 uv = local.xy * 0.5 + 0.5;
        vec2 du = vec2(dot(u.xyz, dx), dot(v.xyz, dx)) * 0.5;
        vec2 dv = vec2(dot(u.xyz, dy), dot(v.xyz, dy)) * 0.5;
        vec4 color = PROJECTOR.baseColor;
        uvec2 map = PROJECTOR.maps[SlotBaseColor];
        // A white placeholder has no coverage mask. Wait for the first resident mip.
        if (map.x != 0u && map.x == binding.y)
            continue;
        if (map.x != 0u)
            color *= decalSample(map, uv, du, dv);
        float weight = color.a * min(coverage, 1.0);
        m.baseColor.rgb = mix(m.baseColor.rgb, color.rgb, weight);
        vec2 surfaceFactors = PROJECTOR.surface.xy;
        map = PROJECTOR.maps[SlotMetallicRoughness];
        if (map.x != 0u)
            surfaceFactors *= decalSample(map, uv, du, dv).bg;
        m.metallic = mix(m.metallic, surfaceFactors.x, weight);
#ifndef REUSE_GBUFFER_NORMAL
        m.perceptualRoughness = mix(m.perceptualRoughness, surfaceFactors.y, weight);
        map = PROJECTOR.maps[SlotNormal];
        if (map.x != 0u)
        {
            vec2 slope = decalSample(map, uv, du, dv).xy * 2.0 - 1.0;
            vec3 tilt = normalize(u.xyz) * slope.x + normalize(v.xyz) * slope.y;
            m.n = normalize(m.n + (tilt - dot(tilt, m.n) * m.n) * (weight * PROJECTOR.surface.z));
        }
#endif
        #undef PROJECTOR
    }
    #undef DECAL_ROW
}
#endif

// Reads every input of the material at `s`.
MaterialInfo evaluateMaterial(inout Surface s)
{
    applyParallax(s);
    MaterialInfo m;
    m.baseColor = evaluateBaseColor(s);
#if defined(PASS_GBUFFER) && defined(ALPHA_MASK)
    // Reject holes in masked surfaces before fetching the normal and
    // reflectance maps for the G-buffer, whose levels in the rest of the quad still need this fragment.
    if (m.baseColor.a < materialAlphaCutoff())
        demote;
#endif

    // The tangent frame. Without texture coordinates the tangent is zero and any frame around
    // the normal serves the features that need one.
    m.ng = normalize(s.normal);
    vec3 t = s.tangent.xyz - m.ng * dot(m.ng, s.tangent.xyz);
    bool hasFrame = dot(t, t) > 1e-12;
    if (hasFrame)
    {
        m.t = normalize(t);
        m.b = cross(m.ng, m.t) * (s.tangent.w < 0.0 ? -1.0 : 1.0);
    }
    else
    {
        vec3 axis = abs(m.ng.y) < 0.999 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        m.t = normalize(cross(axis, m.ng));
        m.b = cross(m.ng, m.t);
    }

    // A back face is seen from the other side of the surface.
    if (!s.frontFacing)
    {
        m.ng = -m.ng;
        m.t  = -m.t;
        m.b  = -m.b;
    }

#ifdef REUSE_GBUFFER_NORMAL
    // The visibility IDs were captured alongside these values at the same depth.
    vec3 surface = texelFetch(prismTexture2D(none, prismPush.visibility.w, prismPush.visibilitySize.z), ivec2(gl_FragCoord.xy), 0).xyz;
    uvec2 oct = uvec2(round(surface.xy * 1023.0));
    m.n = clusterPageDirection(oct.x, oct.y, 10u);
#else
#ifdef PASS_VISIBILITY_RESOLVE
#ifdef FLAT_NORMALS
    vec3 nx = m.ng;
    vec3 ny = m.ng;
#else
    vec3 nx = dot(resolveNormalX, resolveNormalX) > 1e-12 ? normalize(resolveNormalX) * (s.frontFacing ? 1.0 : -1.0) : m.ng;
    vec3 ny = dot(resolveNormalY, resolveNormalY) > 1e-12 ? normalize(resolveNormalY) * (s.frontFacing ? 1.0 : -1.0) : m.ng;
#endif
    resolveNormalDx = resolveQuadStep.x * (nx - m.ng);
    resolveNormalDy = resolveQuadStep.y * (ny - m.ng);
#endif
    m.n = m.ng;
    float normalVariance = 0.0;
#ifdef HAS_NORMAL_MAP
    if (hasFrame)
    {
        vec2 uv = materialTexCoord(s, SlotNormal);
        vec3 mapped = decodeNormalMap(materialTexture(normalMap, uv).rgb, uv, SlotNormal);
        m.n = tiltNormal(mapped, matSurface.z, m.t, m.b, m.ng, normalVariance);
#ifdef PASS_VISIBILITY_RESOLVE
        resolveNormalDx = resolveQuadStep.x * (resolveMapNormal(normalMap, uv, resolveQuadStep.x * resolveUvDx, SlotNormal, matSurface.z, nx, resolveTangentX) - m.n);
        resolveNormalDy = resolveQuadStep.y * (resolveMapNormal(normalMap, uv, resolveQuadStep.y * resolveUvDy, SlotNormal, matSurface.z, ny, resolveTangentY) - m.n);
#endif
    }
#endif
#endif

    // Metallic-roughness core and the dielectric layer.
#ifdef MATERIAL_DIELECTRIC
    m.metallic            = 0.0;
#else
    m.metallic            = matSurface.x;
#endif
    m.perceptualRoughness = matSurface.y;
#ifdef HAS_METALLIC_ROUGHNESS_MAP
    vec4 metallicRoughness = lobeTexture(metallicRoughnessMap, materialTexCoord(s, SlotMetallicRoughness));
    m.perceptualRoughness *= metallicRoughness.g;
    m.metallic            *= metallicRoughness.b;
#endif
    if (MATERIAL_RECORD.terrainLayers.x != 0u)
    {
        TerrainSurfacePoint terrain = evaluateTerrain(s, m.ng);
        m.baseColor = vec4(terrain.color, 1.0);
        m.metallic = terrain.metallic;
        m.perceptualRoughness = terrain.roughness;
#ifndef REUSE_GBUFFER_NORMAL
        bool projected = MATERIAL_RECORD.terrainParameters.y != 0.0;
        vec3 n = projected ? terrain.tangentNormal : mat3(m.t, m.b, m.ng) * terrain.tangentNormal;
        m.n = (projected || hasFrame) && dot(n, n) > 1e-12 ? normalize(n) : m.ng;
        normalVariance = terrain.variance;
#endif
    }
    m.metallic            = clamp(m.metallic, 0.0, 1.0);
    m.perceptualRoughness = clamp(m.perceptualRoughness, 0.0, 1.0);
#ifdef PRISM_SURFACE_LAYERS
    if (matAttenuationColor.w != 0.0)
        projectDecals(m, s.position);
    float response = MATERIAL_RECORD.wetnessResponse;
    if (response > 0.0 && prismFrame.wetnessSources.y != 0u)
    {
        float wet = response * wetnessAt(prismFrame.wetnessSources, s.position);
        m.baseColor.rgb *= 1.0 - wet * (0.50 - 0.35 * m.metallic);
        m.perceptualRoughness = mix(m.perceptualRoughness, min(m.perceptualRoughness, 0.24), 0.78 * wet);
    }
#endif
#ifdef REUSE_GBUFFER_NORMAL
    m.perceptualRoughness = surface.z;
#else
    m.perceptualRoughness = filteredRoughness(m.n, m.perceptualRoughness, normalVariance);
#endif
    m.alphaRoughness      = m.perceptualRoughness * m.perceptualRoughness;

    m.ior            = matDielectric.x;
#ifdef MATERIAL_SPECULAR
    m.iris           = MATERIAL_RECORD.iris;
#endif
    float f0         = (m.ior - 1.0) / (m.ior + 1.0);
    m.f0Dielectric   = vec3(f0 * f0);
    m.specularWeight = 1.0;
#ifdef MATERIAL_SPECULAR
    vec4 specular = vec4(matSpecularColor.rgb, matDielectric.y);
#ifdef HAS_SPECULAR_MAP
    specular.a *= materialTexture(specularMap, materialTexCoord(s, SlotSpecular)).a;
#endif
#ifdef HAS_SPECULAR_COLOR_MAP
    specular.rgb *= materialTexture(specularColorMap, materialTexCoord(s, SlotSpecularColor)).rgb;
#endif
    m.f0Dielectric   = min(m.f0Dielectric * specular.rgb, vec3(1.0));
    m.specularWeight = specular.a;
#endif
    m.f90Dielectric = vec3(m.specularWeight);

    m.occlusion = 1.0;
#ifdef HAS_OCCLUSION_MAP
#ifdef SHARED_OCCLUSION_ROUGHNESS
    float ao = metallicRoughness.r;
#else
    float ao = lobeTexture(occlusionMap, materialTexCoord(s, SlotOcclusion)).r;
#endif
    m.occlusion = 1.0 + matSurface.w * (ao - 1.0);
#endif
    m.nearSpecularVisibility = 1.0;
    m.specularOcclusion = m.occlusion;
    m.ambientVisibility = 1.0;
    m.bentNormal        = m.n;

    m.emissive = matEmissive.rgb;
#ifdef HAS_EMISSIVE_MAP
    m.emissive *= decodeViewColor(materialTexture(emissiveMap, materialTexCoord(s, SlotEmissive)), SlotEmissive).rgb;
#elif defined(FALLBACK_MATERIAL)
    if (MATERIAL_RECORD.maps[SlotEmissive].x != 0u)
        m.emissive *= decodeViewColor(materialTexture(emissiveMap, materialTexCoord(s, SlotEmissive)), SlotEmissive).rgb;
#endif

    m.clearcoatFactor    = 0.0;
    m.clearcoatRoughness = 0.0;
    m.clearcoatNormal    = m.ng;
    m.clearcoatF0        = f0 * f0;
#ifdef MATERIAL_CLEARCOAT
    float coatVariance = 0.0;
    m.clearcoatFactor    = matClearcoat.x;
    m.clearcoatRoughness = matClearcoat.y;
#ifdef HAS_CLEARCOAT_MAP
    m.clearcoatFactor *= materialTexture(clearcoatMap, materialTexCoord(s, SlotClearcoat)).r;
#endif
#ifdef HAS_CLEARCOAT_ROUGHNESS_MAP
    m.clearcoatRoughness *= lobeTexture(clearcoatRoughnessMap, materialTexCoord(s, SlotClearcoatRoughness)).g;
#endif
#ifdef PASS_VISIBILITY_RESOLVE
    resolveNormalDx = resolveQuadStep.x * (nx - m.ng);
    resolveNormalDy = resolveQuadStep.y * (ny - m.ng);
#endif
#ifdef HAS_CLEARCOAT_NORMAL_MAP
    if (hasFrame)
    {
        vec2 uv = materialTexCoord(s, SlotClearcoatNormal);
        vec3 mapped = decodeNormalMap(materialTexture(clearcoatNormalMap, uv).rgb, uv, SlotClearcoatNormal);
        m.clearcoatNormal = tiltNormal(mapped, matClearcoat.z, m.t, m.b, m.ng, coatVariance);
#ifdef PASS_VISIBILITY_RESOLVE
        resolveNormalDx = resolveQuadStep.x * (resolveMapNormal(clearcoatNormalMap, uv, resolveQuadStep.x * resolveUvDx, SlotClearcoatNormal, matClearcoat.z, nx, resolveTangentX) - m.clearcoatNormal);
        resolveNormalDy = resolveQuadStep.y * (resolveMapNormal(clearcoatNormalMap, uv, resolveQuadStep.y * resolveUvDy, SlotClearcoatNormal, matClearcoat.z, ny, resolveTangentY) - m.clearcoatNormal);
#endif
    }
#endif
    m.clearcoatRoughness = clamp(m.clearcoatRoughness, 0.0, 1.0);
    m.clearcoatRoughness = filteredRoughness(m.clearcoatNormal, m.clearcoatRoughness, coatVariance);
#endif

    m.sheenColor     = vec3(0.0);
    m.sheenRoughness = 0.0;
#ifdef MATERIAL_SHEEN
    m.sheenColor     = matSheen.rgb;
    m.sheenRoughness = matSheen.a;
#ifdef HAS_SHEEN_COLOR_MAP
    m.sheenColor *= materialTexture(sheenColorMap, materialTexCoord(s, SlotSheenColor)).rgb;
#endif
#ifdef HAS_SHEEN_ROUGHNESS_MAP
    m.sheenRoughness *= lobeTexture(sheenRoughnessMap, materialTexCoord(s, SlotSheenRoughness)).a;
#endif
    m.sheenRoughness = clamp(m.sheenRoughness, 0.0, 1.0);
#endif

    m.transmissionFactor = 0.0;
#ifdef MATERIAL_TRANSMISSION
    m.transmissionFactor = matDielectric.w;
#ifdef HAS_TRANSMISSION_MAP
    m.transmissionFactor *= materialTexture(transmissionMap, materialTexCoord(s, SlotTransmission)).r;
#endif
#endif

    m.thickness           = 0.0;
    m.refractionPlane     = false;
    m.attenuationColor    = vec3(1.0);
    m.attenuationDistance = 0.0;
    m.dispersion          = 0.0;
#ifdef MATERIAL_VOLUME
    m.thickness           = matVolume.x;
    m.attenuationDistance = matVolume.y;
    m.attenuationColor    = matAttenuationColor.rgb;
    m.dispersion          = matVolume.z;
    m.refractionPlane     = matVolume.w > 0.0;
#ifdef HAS_THICKNESS_MAP
    m.thickness *= materialTexture(thicknessMap, materialTexCoord(s, SlotThickness)).g;
#endif
#endif

    m.iridescenceFactor    = 0.0;
    m.iridescenceIor       = 1.3;
    m.iridescenceThickness = 0.0;
#ifdef MATERIAL_IRIDESCENCE
    m.iridescenceFactor    = matIridescence.x;
    m.iridescenceIor       = matIridescence.y;
    m.iridescenceThickness = matIridescence.w;
#ifdef HAS_IRIDESCENCE_MAP
    m.iridescenceFactor *= materialTexture(iridescenceMap, materialTexCoord(s, SlotIridescence)).r;
#endif
#ifdef HAS_IRIDESCENCE_THICKNESS_MAP
    float film = materialTexture(iridescenceThicknessMap, materialTexCoord(s, SlotIridescenceThickness)).g;
    m.iridescenceThickness = mix(matIridescence.z, matIridescence.w, film);
#endif
    if (m.iridescenceThickness == 0.0)
        m.iridescenceFactor = 0.0;
#endif

    m.anisotropyStrength = 0.0;
    m.anisotropicT       = m.t;
    m.anisotropicB       = m.b;
#ifdef MATERIAL_FIBER
    m.fiberTilt = dot(s.tangent.xyz, s.tangent.xyz) > 1e-12 ? matAnisotropy.w : 0.0;
    if (m.fiberTilt > 0.0)
    {
        m.fiberAxis = normalize(s.tangent.xyz);
        m.anisotropyStrength = 1.0;
        m.anisotropicT = s.frontFacing ? m.t : -m.t;
        m.anisotropicB = cross(m.n, m.anisotropicT);
    }
#endif
#ifdef MATERIAL_ANISOTROPY
#ifdef MATERIAL_FIBER
    if (m.fiberTilt <= 0.0)
#endif
    {
        vec2  direction = vec2(1.0, 0.0);
        float strength  = 1.0;
#ifdef HAS_ANISOTROPY_MAP
        vec3 anisotropy = materialTexture(anisotropyMap, materialTexCoord(s, SlotAnisotropy)).rgb;
        direction = anisotropy.xy * 2.0 - 1.0;
        float length2 = dot(direction, direction);
        // Opposite directions can cancel in a mip. A neutral RG8 texel has
        // up to 2 / 255^2 residual squared length and no reliable direction.
        bool oriented = length2 > 3.1e-5;
        direction = oriented ? direction * inversesqrt(length2) : vec2(1.0, 0.0);
        strength = oriented ? anisotropy.z : 0.0;
#endif
        direction            = mat2(matAnisotropy.y, matAnisotropy.z, -matAnisotropy.z, matAnisotropy.y) * direction;
        vec3 axis = m.t * direction.x + m.b * direction.y;
#ifdef HAS_NORMAL_MAP
        // Rotate the fiber with the shading normal along the shortest arc.
        // GGX requires orthogonal axes even on a strongly tilted normal map.
        vec3 from = dot(m.ng, m.n) < 0.0 ? -m.ng : m.ng;
        axis -= (from + m.n) * (dot(axis, m.n) / (1.0 + dot(from, m.n)));
#endif
        m.anisotropicT       = axis;
        m.anisotropicB       = cross(m.n, axis);
        m.anisotropyStrength = clamp(matAnisotropy.x * strength, 0.0, 1.0);
    }
#endif

    m.diffuseTransmissionFactor = 0.0;
    m.diffuseTransmissionColor  = vec3(1.0);
#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    m.diffuseTransmissionDirectionality = matClearcoat.w;
    vec4 radius = matSubsurfaceRadius;
    m.subsurface = radius.w;
    if (m.subsurface > 0.0)
    {
        // Convert the scattering lengths to angular widths using the underlying smooth normal.
#ifdef PASS_VISIBILITY_RESOLVE
        vec3 dx = resolvePositionDx;
        vec3 dy = resolvePositionDy;
#ifdef FLAT_NORMALS
        vec3 nx = vec3(0.0);
        vec3 ny = vec3(0.0);
#else
        float side = s.frontFacing ? 1.0 : -1.0;
        vec3 nx = dot(resolveNormalX, resolveNormalX) > 1e-12 ? normalize(resolveNormalX) * side - m.ng : vec3(0.0);
        vec3 ny = dot(resolveNormalY, resolveNormalY) > 1e-12 ? normalize(resolveNormalY) * side - m.ng : vec3(0.0);
#endif
#else
        vec3 dx = dFdx(s.position);
        vec3 dy = dFdy(s.position);
        vec3 nx = dFdx(m.ng);
        vec3 ny = dFdy(m.ng);
#endif
        float curvature = sqrt((dot(nx, nx) + dot(ny, ny)) / max(dot(dx, dx) + dot(dy, dy), 1e-20));
        m.subsurfaceWidth = clamp(radius.xyz * curvature, 0.0, 1.0);
        vec4 color = matSubsurfaceColor;
        vec3 albedo = clamp(color.w > 0.0 ? color.xyz : m.baseColor.rgb, 0.0, 1.0);
        float index = max(m.ior, 1.0);
        // Light outside the escape cone returns into the medium and can be absorbed again.
        m.subsurfaceColor = albedo / (1.0 + (index * index - 1.0) * (1.0 - albedo));
    }

    m.diffuseTransmissionFactor = matDiffuseTransmission.a;
    m.diffuseTransmissionColor  = matDiffuseTransmission.rgb;
#ifdef HAS_DIFFUSE_TRANSMISSION_MAP
    m.diffuseTransmissionFactor *= materialTexture(diffuseTransmissionMap, materialTexCoord(s, SlotDiffuseTransmission)).a;
#endif
#ifdef HAS_DIFFUSE_TRANSMISSION_COLOR_MAP
    m.diffuseTransmissionColor *= materialTexture(diffuseTransmissionColorMap, materialTexCoord(s, SlotDiffuseTransmissionColor)).rgb;
#endif
#endif
    return m;
}

// Mixes `base` and `layer` by a colored weight, as the Sample Viewer's `rgb_mix`.
vec3 rgbMix(vec3 base, vec3 layer, vec3 weight)
{
    return (1.0 - maxComponent(weight)) * base + weight * layer;
}

// Thin-film interference of Belcour and Barla, the Sample Viewer's `evalIridescence`.
const mat3 XyzToRec709 = mat3(3.2404542, -0.9692660, 0.0556434,
                              -1.5371385, 1.8760108, -0.2040259,
                              -0.4985314, 0.0415560, 1.0572252);

vec3 fresnel0ToIor(vec3 f0)
{
    vec3 root = sqrt(f0);
    return (vec3(1.0) + root) / (vec3(1.0) - root);
}

vec3 iorToFresnel0(vec3 transmitted, float incident)
{
    vec3 ratio = (transmitted - vec3(incident)) / (transmitted + vec3(incident));
    return ratio * ratio;
}

float iorToFresnel0(float transmitted, float incident)
{
    float ratio = (transmitted - incident) / (transmitted + incident);
    return ratio * ratio;
}

vec3 iridescenceSensitivity(float opd, vec3 shift)
{
    float phase = 2.0 * Pi * opd * 1.0e-9;
    vec3  val   = vec3(5.4856e-13, 4.4201e-13, 5.2481e-13);
    vec3  pos   = vec3(1.6810e+06, 1.7953e+06, 2.2084e+06);
    vec3  var   = vec3(4.3278e+09, 9.3046e+09, 6.6121e+09);
    vec3  xyz   = val * sqrt(2.0 * Pi * var) * cos(pos * phase + shift) * exp(-phase * phase * var);
    xyz.x += 9.7470e-14 * sqrt(2.0 * Pi * 4.5282e+09) * cos(2.2399e+06 * phase + shift[0]) * exp(-4.5282e+09 * phase * phase);
    xyz /= 1.0685e-7;
    return XyzToRec709 * xyz;
}

vec3 evalIridescence(float outsideIor, float filmIor, float cosTheta1, float thickness, vec3 baseF0)
{
    // The film vanishes as it gets thinner.
    float iridescenceIor = mix(outsideIor, filmIor, smoothstep(0.0, 0.03, thickness));
    float sinTheta2Sq    = (outsideIor / iridescenceIor) * (outsideIor / iridescenceIor) * (1.0 - cosTheta1 * cosTheta1);
    float cosTheta2Sq    = 1.0 - sinTheta2Sq;
    if (cosTheta2Sq < 0.0)
        return vec3(1.0);
    float cosTheta2 = sqrt(cosTheta2Sq);

    // First interface.
    float r0    = iorToFresnel0(iridescenceIor, outsideIor);
    float r12   = fresnelSchlick(r0, 1.0, cosTheta1);
    float t121  = 1.0 - r12;
    float phi12 = iridescenceIor < outsideIor ? Pi : 0.0;
    float phi21 = Pi - phi12;

    // Second interface.
    vec3 baseIor = fresnel0ToIor(clamp(baseF0, 0.0, 0.9999));
    vec3 r1      = iorToFresnel0(baseIor, iridescenceIor);
    vec3 r23     = fresnelSchlick(r1, vec3(1.0), cosTheta2);
    vec3 phi23   = vec3(baseIor.r < iridescenceIor ? Pi : 0.0, baseIor.g < iridescenceIor ? Pi : 0.0, baseIor.b < iridescenceIor ? Pi : 0.0);

    // Phase shift and compound terms.
    float opd  = 2.0 * iridescenceIor * thickness * cosTheta2;
    vec3  phi  = vec3(phi21) + phi23;
    vec3  r123 = clamp(r12 * r23, 1e-5, 0.9999);
    vec3  root = sqrt(r123);
    vec3  rs   = t121 * t121 * r23 / (vec3(1.0) - r123);

    vec3 result = r12 + rs;
    vec3 cm     = rs - t121;
    for (int m = 1; m <= 2; ++m)
    {
        cm *= root;
        result += cm * 2.0 * iridescenceSensitivity(float(m) * opd, float(m) * phi);
    }

    // Out-of-gamut colors can come out negative.
    return max(result, vec3(0.0));
}

// Roughness of the refracted lobe, as the Sample Viewer's `applyIorToRoughness`.
float applyIorToRoughness(float roughness, float ior)
{
    return roughness * clamp(ior * 2.0 - 2.0, 0.0, 1.0);
}

// Scale of the draw's model transform along each of its axes.
vec3 modelScale()
{
    mat4 model = drawRecord().model;
    return vec3(length(model[0].xyz), length(model[1].xyz), length(model[2].xyz));
}

// The path refracted light takes through the volume, from the entry point to the exit point.
vec3 volumeTransmissionRay(vec3 n, vec3 v, float thickness, float ior, vec3 position, bool refractionPlane)
{
    DrawRecord draw = drawRecord();
    if (thickness <= 0.0 || draw.normalMatrix[0].w == 0.0)
        return vec3(0.0);

    vec3 refracted = refract(-v, normalize(n), 1.0 / ior);
    // Measure the ray in mesh units to scale its length without bending its world-space direction.
    mat3 worldToMesh = transpose(mat3(draw.normalMatrix));
    vec3 local = worldToMesh * refracted;
    float meshLength = length(local);
    if (meshLength <= 0.0)
        return vec3(0.0);

    float pathLength = thickness / meshLength;
    if (refractionPlane)
    {
        float height = dot(draw.normalMatrix[2].xyz, position - draw.model[3].xyz);
        if (height > 0.0 && -local.z * pathLength > height)
            pathLength = height / -local.z;
    }
    return refracted * pathLength;
}

vec3 volumeTransmissionRay(vec3 n, vec3 v, float thickness, float ior)
{
    return volumeTransmissionRay(n, v, thickness, ior, vec3(0.0), false);
}

// Light that travels through the volume. Dispersed wavelengths can travel different distances.
vec3 applyVolumeAttenuation(vec3 radiance, vec3 distance, vec3 attenuationColor, float attenuationDistance)
{
    if (attenuationDistance == 0.0)
        return radiance;
    return pow(attenuationColor, distance / attenuationDistance) * radiance;
}

vec3 applyVolumeAttenuation(vec3 radiance, float distance, vec3 attenuationColor, float attenuationDistance)
{
    return applyVolumeAttenuation(radiance, vec3(distance), attenuationColor, attenuationDistance);
}

#ifdef MATERIAL_TRANSMISSION
// Levels of detail the refracted lobe spans from a smooth to a fully rough surface.
//
// A lobe of roughness `r` spreads over `(2^(10 r) - 1) / 2^10` of the view's mean extent beyond
// the texel it lands on: nothing for a smooth surface, about the whole view for a rough one, and in
// between the share the Sample Viewer's `getTransmissionSample` gives it, whose source is 1024
// texels wide. The share does not depend on the resolution, so a surface blurs alike at every size
// of the view; the Sample Viewer's lobe is that share of the width and of the height, this one is
// round with the same area.
const float TransmissionLobeLevels = 10.0;

// Texels of the transmission source a lobe of `roughness` covers across, one for a smooth surface.
float transmissionFootprint(float roughness)
{
    return 1.0 + viewport.z * (exp2(TransmissionLobeLevels * roughness) - 1.0) / exp2(TransmissionLobeLevels);
}

// Bilinear mass inside the viewport at an individual transmission level.
float transmissionCoverage(vec2 uv, int level)
{
    vec2 edge = min(uv, 1.0 - uv) * vec2(textureSize(transmissionImage, level));
    vec2 inside = clamp(edge + 0.5, 0.0, 1.0);
    return inside.x * inside.y;
}

// Reads the scene at the projected exit point, undoing its exposure before material shading.
// At the viewport edge the environment supplies the uncovered part of the bilinear footprint.
vec3 transmissionSample(vec3 position, vec3 ray, vec3 v, float roughness, float ior)
{
    float refractedRoughness = applyIorToRoughness(roughness, ior);
    float lod = log2(transmissionFootprint(refractedRoughness));
    vec4 clip = viewProjection * vec4(position + ray, 1.0);
    vec2 uv = vec2(0.0);
    float coverage = 0.0;
    if (clip.w > 0.0)
    {
        uv = clip.xy / clip.w * 0.5 + 0.5;
        int last = textureQueryLevels(transmissionImage) - 1;
        int lower = min(int(lod), last);
        int upper = min(lower + 1, last);
        float fine = transmissionCoverage(uv, lower);
        float coarse = transmissionCoverage(uv, upper);
        coverage = mix(fine, coarse, fract(lod));

        // A projected exit can overlap a camera-visible foreground object. Check every
        // contributing depth in the bilinear footprint before using the shifted lookup.
        // The view straight through the pane is the available sample with valid visibility.
        if (coverage > 0.0 && transmissionDepth.x != 0u && dot(ray, ray) > 0.0)
        {
            vec4 opaque = textureGather(prismTexture2D(none, transmissionDepth.x, transmissionDepth.y), uv);
            vec2 f = fract(uv * viewport.xy - 0.5);
            // Gather order is bottom left, bottom right, top right, top left.
            vec4 weights = vec4((1.0 - f.x) * f.y, f.x * f.y, f.x * (1.0 - f.y), (1.0 - f.x) * (1.0 - f.y));
            vec4 foreground = vec4(lessThan(opaque + 1e-6, vec4(gl_FragCoord.z)));
            if (dot(weights, foreground) > 0.0)
            {
                uv = gl_FragCoord.xy / viewport.xy;
                fine = coarse = coverage = 1.0;
            }
        }

        if (coverage > 0.0)
        {
            // The two levels can contain different colors. Weight each by its own
            // footprint at the border, leaving the interior on hardware trilinear filtering.
            vec4 source;
            if (fine == coarse)
                source = textureLod(transmissionImage, uv, lod);
            else
                source = mix(textureLod(transmissionImage, uv, float(lower)) * fine,
                             textureLod(transmissionImage, uv, float(upper)) * coarse, fract(lod)) / coverage;
            vec3 scene = source.rgb * exposure.z;
            // A bent ray through a volume can leave the scene even inside the viewport.
            // Keep the display backdrop for straight views and the scene for covered exits.
            if (source.a < 1.0 && iblIntensity > 0.0 && dot(ray, ray) > 0.0)
            {
                float bend = length(normalize(ray) + v);
                float uncovered = (1.0 - source.a) * smoothstep(0.02, 0.15, bend);
                // Replace just the backdrop, preserving premultiplied layers and mip edges.
                vec3 backdrop = vec3(unpackUnorm2x16(prismFrame.transmissionSource.z),
                                     unpackUnorm2x16(prismFrame.transmissionSource.w).x) * exposure.z;
                vec3 sky = iblSpecularDirection(ray, refractedRoughness);
                scene = max(scene - uncovered * backdrop, vec3(0.0)) + uncovered * sky;
                return mix(sky, scene, coverage);
            }
            if (coverage >= 1.0)
                return scene;

            vec3 direction = dot(ray, ray) > 0.0 ? ray : -v;
            return mix(iblSpecularDirection(direction, refractedRoughness), scene, coverage);
        }
    }

    vec3 direction = dot(ray, ray) > 0.0 ? ray : -v;
    return iblSpecularDirection(direction, refractedRoughness);
}

#if defined(ALPHA_OPAQUE) && !defined(MATERIAL_DISPERSION)
vec4 tracedGlassExit(MaterialInfo m)
{
    if (glassExit.x == 0u || m.thickness <= 0.0 || !gl_FrontFacing)
        return vec4(0.0);

    ivec2 origin = ivec2(glassExit.z & 0xffffu, glassExit.z >> 16u);
    ivec2 texel = ivec2(gl_FragCoord.xy) - origin;
    ivec2 size = textureSize(prismTexture2D(none, glassExit.x, glassExit.y), 0);
    if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, size)))
        return vec4(0.0);

    vec4 exitLight = texelFetch(prismTexture2D(none, glassExit.x, glassExit.y), texel, 0);
    float depth = fragmentDepth;
    if (exitLight.a <= 0.0 || abs(decodeGuideDepth(exitLight.a) - depth) >= depth * 0.002)
        return vec4(0.0);

    return vec4(exitLight.rgb, uintBitsToFloat(glassExit.w));
}
#endif

// Light refracted through the surface and its volume, the Sample Viewer's
// `getIBLVolumeRefraction`, before the Fresnel mix.
vec3 iblVolumeRefraction(MaterialInfo m, vec3 position, vec3 v)
{
#ifdef MATERIAL_DISPERSION
    // Each channel refracts with its own index around the material's.
    float halfSpread = (m.ior - 1.0) * 0.025 * m.dispersion;
    vec3  iors       = vec3(m.ior - halfSpread, m.ior, m.ior + halfSpread);
    vec3  transmitted;
    vec3 rayLength;
    for (int i = 0; i < 3; ++i)
    {
        vec3 ray = volumeTransmissionRay(m.n, v, m.thickness, iors[i], position, m.refractionPlane);
        rayLength[i]   = length(ray);
        transmitted[i] = transmissionSample(position, ray, v, m.perceptualRoughness, iors[i])[i];
    }
#else
#ifdef ALPHA_OPAQUE
    vec4 exitLight = tracedGlassExit(m);
    if (exitLight.a >= 1.0)
        return exitLight.rgb * m.baseColor.rgb;
#endif
    vec3  ray         = volumeTransmissionRay(m.n, v, m.thickness, m.ior, position, m.refractionPlane);
    float rayLength   = length(ray);
    vec3  transmitted = transmissionSample(position, ray, v, m.perceptualRoughness, m.ior);
#endif
    transmitted = applyVolumeAttenuation(transmitted, rayLength, m.attenuationColor, m.attenuationDistance);
#if defined(ALPHA_OPAQUE) && !defined(MATERIAL_DISPERSION)
    transmitted = mix(transmitted, exitLight.rgb, exitLight.a);
#endif
    return transmitted * m.baseColor.rgb;
}
#endif

// Thickness a diffuse transmission crosses, in world units.
float diffuseTransmissionThickness(MaterialInfo m)
{
    vec3 scale = modelScale();
    return m.thickness * (scale.x + scale.y + scale.z) / 3.0;
}

// A probe can see a roof on its first update, before the whole cell has converged.
// Apply that sky occlusion to the fallback too, fading it out over the last two
// percent of coverage at the volume boundary. Local light still warms up normally.
float probeSkyConfidence(float coverage)
{
    return smoothstep(0.0, 0.02, coverage);
}

// The probe volume supplies diffuse light and rough reflections where it covers the surface.
// Only the share filled by the environment uses the material's baked occlusion.
vec3 probeDiffuseLight(vec3 n, vec4 probes, float environmentVisibility)
{
    // Full probe coverage needs none of the nine environment coefficients.
    vec3 radiance = probes.rgb / Pi;
    if (probes.a >= 1.0)
        return radiance;
    vec3 sky = iblDiffuseLight(n) * environmentVisibility;
    vec3 fallback = mix(sky, min(sky, radiance), probeSkyConfidence(probes.a));
    return mix(fallback, radiance, probes.a);
}

vec3 probeFilteredLight(vec3 environment, vec3 direction, float roughBlend, vec3 reflectedIrradiance,
                        float coverage, float environmentVisibility, float nearVisibility, float nearEmissiveCoverage)
{
    vec3 fallback = environment * environmentVisibility;
    if (coverage == 0.0)
        return fallback;

    vec3 radiance = reflectedIrradiance / Pi;
    if (iblIntensity == 0.0)
        return radiance * (coverage * (1.0 - nearEmissiveCoverage));
    vec3 skyRadiance = iblDiffuseLight(direction);
    float sky = dot(skyRadiance, vec3(0.2126, 0.7152, 0.0722));
    float visible = sky > 0.0 ? clamp(dot(radiance, vec3(0.2126, 0.7152, 0.0722)) / sky, 0.0, 1.0) : 1.0;
    // Keep the environment's directional detail and replace its low-frequency
    // contribution with the locally transported light. A polished conductor in
    // an interior still reflects local light when its screen ray misses.
    vec3 local = max(radiance - skyRadiance * visible, vec3(0.0));
    vec3 occluded = mix(environment * visible + local, radiance, roughBlend);
    if (nearVisibility < 1.0)
    {
        // The screen or a short transparent ray can hide the sky. Preserve the reflected
        // local radiance from the probes and the part already supplied by traced reflections.
        vec3 skyContribution = mix(environment * visible, radiance - local, roughBlend);
        occluded -= skyContribution * (1.0 - nearVisibility);
    }
    // A ray that reaches local emission replaces the probe's estimate for that part of the lobe.
    occluded -= local * nearEmissiveCoverage;
    fallback *= mix(1.0, visible, probeSkyConfidence(coverage));
    return mix(fallback, occluded, coverage);
}

vec3 probeSpecularLight(vec3 direction, float roughness, vec3 localIrradiance, vec4 sky, float coverage,
                        float environmentVisibility, float nearVisibility, float nearEmissiveCoverage)
{
    vec3 environment = iblSpecularDirection(direction, roughness);
    vec3 fallback = environment * environmentVisibility;
    if (coverage == 0.0)
        return fallback;

    // Only the sky rays determine visibility. Reflected local light cannot
    // reopen a blocked environment channel, even on a polished conductor.
    float visible = clamp(sky.a, 0.0, 1.0);
    vec3 local = localIrradiance / Pi * (1.0 - nearEmissiveCoverage);
    float roughBlend = smoothstep(0.5, 1.0, roughness);
    vec3 filtered = mix(environment * visible, sky.rgb / Pi, roughBlend);
#ifdef PASS_OPAQUE
    // At broad lobes the probe also averages local light across nearby
    // blockers. Apply the receiver's contact visibility to that share.
    // A polished reflection keeps the directional local light intact.
    local *= mix(1.0, nearVisibility, roughBlend);
#endif
    fallback *= mix(1.0, visible, probeSkyConfidence(coverage));
    return mix(fallback, local + filtered * nearVisibility, coverage);
}

// What the screen-space passes found at the shaded pixel (std.prism.023), read in the opaque pass
// through the one input `screenTextures` of the frame: the texture table entries of the ambient
// occlusion, of the reflections and of the diffuse light, then a clamped sampler; zero entries
// name what the frame does not compute.
struct ScreenLighting
{
    vec4 reflection;      // Light a reflection lobe gathers from the screen, and the share of the lobe it covers.
    vec4 indirect;        // Diffuse light gathered from the screen, and the share of the hemisphere it covers.
    bool diffuse;         // Whether the frame computes screen-space diffuse light.
    bool gathered;        // Whether the final gather computes it: its share covers the whole hemisphere.
};

ScreenLighting screenLighting()
{
    ScreenLighting result;
    result.reflection = vec4(0.0);
    result.indirect   = vec4(0.0);
    result.diffuse    = false;
    result.gathered   = false;
#ifdef PASS_OPAQUE
    if (screenTextures.w != 0u)
    {
        vec2 uv = gl_FragCoord.xy / viewport.xy;
        if (screenTextures.y != 0u)
            result.reflection = textureLod(prismTexture2D(none, screenTextures.y, screenTextures.w), uv, 0.0);
        if (screenTextures.z != 0u)
        {
            result.indirect = textureLod(prismTexture2D(none, screenTextures.z, screenTextures.w), uv, 0.0);
            result.diffuse  = true;
            result.gathered = contactShadows.w != 0u;
        }
    }
#endif
    return result;
}

#ifdef PRISM_LIGHTS
// Applies the contact mask only to the directional light whose rays were traced.
float contactShadowVisibility(SceneLight light, float receiverDepth)
{
#ifdef PASS_OPAQUE
    if (contactShadows.x != 0u && contactShadows.z == 0u && light.kind == LightDirectional && light.directionalSlot == contactShadows.y)
    {
        uint map = contactShadows.x;
        ivec2 size = textureSize(prismTextures2D[nonuniformEXT(map)], 0);
        ivec2 pixel = ivec2(gl_FragCoord.xy);
        float tolerance = max(0.02, receiverDepth * 0.02);
        if (all(equal(size, ivec2(viewport.xy))))
        {
            vec2 value = texelFetch(prismTextures2D[nonuniformEXT(map)], pixel, 0).rg;
            return abs(decodeGuideDepth(value.y) - receiverDepth) < tolerance ? value.x : 1.0;
        }

        // Half resolution samples even pixels. Odd coordinates lie halfway
        // between neighbors, so all nonzero tent weights cancel on normalization.
        ivec2 first = pixel / 2;
        ivec2 last = min((pixel + 1) / 2, size - 1);
        float visibility = 0.0;
        float total = 0.0;
        for (int y = first.y; y <= last.y; ++y)
        {
            for (int x = first.x; x <= last.x; ++x)
            {
                vec2 value = texelFetch(prismTextures2D[nonuniformEXT(map)], ivec2(x, y), 0).rg;
                float weight = max(1.0 - abs(decodeGuideDepth(value.y) - receiverDepth) / tolerance, 0.0);
                visibility += value.x * weight;
                total += weight;
            }
        }

        // A silhouette can have no matching depth in the low-resolution mask.
        return total > 1e-4 ? visibility / total : 1.0;
    }
#endif
    return 1.0;
}

// Returns the share of `light` that reaches `worldPosition`, at view depth `viewDepth`: the traced
// shadow of the light the frame traces it for, else the shadow map times the contact mask. The
// traced shadow is read at the pixel, or at the neighbor pixel whose surface lies nearest in depth
// when the pixel holds another surface.
vec3 sceneLightVisibility(SceneLight light, vec3 worldPosition, vec3 normal, mat2x3 footprint, float viewDepth, bool directional)
{
#ifdef PASS_OPAQUE
    if (contactShadows.z != 0u && directional && light.directionalSlot == contactShadows.y)
    {
        uint  map    = contactShadows.x;
        ivec2 pixel  = ivec2(gl_FragCoord.xy);
        vec4  traced = texelFetch(prismTextures2D[nonuniformEXT(map)], pixel, 0);
        float error  = abs(decodeGuideDepth(traced.r) - viewDepth);

        // A multisampled edge shades a surface the single-sampled pixel may not hold; a pixel
        // beside it does. Its shadow map, if the frame draws one, leaks more.
        if (error >= max(0.02, viewDepth * 0.02))
        {
            ivec2 last = textureSize(prismTextures2D[nonuniformEXT(map)], 0) - 1;
            for (int y = -1; y <= 1; y++)
            {
                for (int x = -1; x <= 1; x++)
                {
                    vec4  neighbor = texelFetch(prismTextures2D[nonuniformEXT(map)], clamp(pixel + ivec2(x, y), ivec2(0), last), 0);
                    float distance = abs(decodeGuideDepth(neighbor.r) - viewDepth);
                    if (distance < error)
                    {
                        traced = neighbor;
                        error  = distance;
                    }
                }
            }
        }

        return vec3(traced.a * lightMediumTransmittance(worldPosition, -light.direction));
    }
#endif
    float contact = directional ? contactShadowVisibility(light, viewDepth) : 1.0;
    return contact > 0.0 ? lightVisibility(directional, light, worldPosition, normal, footprint, viewDepth) * contact : vec3(0.0);
}
#endif

#if defined(PASS_OPAQUE) && !defined(PRISM_AMBIENT_OCCLUSION)
#define PRISM_AMBIENT_OCCLUSION

// The ambient occlusion of the screen-space passes (std.prism.023): the bent normal in world space
// and the cosine-weighted visibility at the shaded pixel, or no bent normal and full visibility
// when the frame computes none.
vec4 ambientOcclusion(Surface s)
{
    if (screenTextures.x == 0u || screenTextures.w == 0u)
        return vec4(0.0, 0.0, 0.0, 1.0);

    vec4 ao = textureLod(prismTexture2D(none, screenTextures.x, screenTextures.w), gl_FragCoord.xy / viewport.xy, 0.0);
    return vec4(dot(ao.rgb, ao.rgb) > 0.25 ? ao.rgb : vec3(0.0), ao.a);
}
#endif

// Visibility with the light that bounces inside the occluded crevices, for a surface of diffuse
// albedo `albedo` (Jimenez et al. 2016, fitted to ground truth).
vec3 multiBounceVisibility(float visibility, vec3 albedo)
{
    vec3 a = 2.0404 * albedo - 0.3324;
    vec3 b = -4.7951 * albedo + 0.6417;
    vec3 c = 2.7552 * albedo + 0.6903;
    return max(vec3(visibility), ((visibility * a + b) * visibility + c) * visibility);
}

// Share of a specular lobe that the unoccluded cone leaves visible (ground-truth specular
// occlusion, Jimenez et al. 2016): the cone of visibility around the bent normal, of aperture
// `asin(sqrt(visibility))`, against the cone of the lobe around the reflection `r`, whose aperture
// follows the roughness, by the intersection of the two spherical caps (Oat and Sander 2007).
float specularOcclusion(vec3 bentNormal, float visibility, vec3 r, float alphaRoughness)
{
    float cosVisible  = sqrt(clamp(1.0 - visibility, 0.0, 1.0));
    float cosSpecular = exp2(-3.32193 * alphaRoughness * alphaRoughness);
    float cosDistance = clamp(dot(bentNormal, r), -1.0, 1.0);
    float specularArea = 1.0 - cosSpecular;
    // A mirror lobe is a single direction. Dividing its zero area loses even a visible ray.
    if (specularArea == 0.0)
        return visibility > 0.0 ? step(cosVisible, cosDistance) : 0.0;

    float r0    = acos(cosVisible);
    float r1    = acos(cosSpecular);
    float d     = acos(cosDistance);
    float inner = 1.0 - max(cosVisible, cosSpecular);
    float area;
    if (min(r0, r1) <= max(r0, r1) - d)
        area = inner;
    else if (r0 + r1 <= d)
        area = 0.0;
    else
    {
        float delta = abs(r0 - r1);
        float x     = 1.0 - clamp((d - delta) / max(r0 + r1 - delta, 1e-4), 0.0, 1.0);
        area = x * x * (3.0 - 2.0 * x) * inner;
    }

    return clamp(area / specularArea, 0.0, 1.0);
}

// Prefiltered radiance reflected around a normal bent toward the anisotropy direction, the
// Sample Viewer's `getIBLRadianceAnisotropy`.
vec3 iblAnisotropicNormal(vec3 n, vec3 v, float roughness, float anisotropy, vec3 direction)
{
    vec3  tangent    = cross(direction, v);
    vec3  normal     = cross(tangent, direction);
    float bend       = 1.0 - anisotropy * (1.0 - roughness);
    float bend4      = bend * bend * bend * bend;
    vec3 bent = mix(normal, n, bend4);
    float length2 = dot(bent, bent);
    return length2 > 1e-12 ? bent * inversesqrt(length2) : n;
}

// Light the environment, or the probes that replace it, sends toward `v` from the surface, occlusion
// applied: the diffuse occlusion to diffuse light, read along the bent normal, the specular occlusion
// to reflections, and in the opaque pass what the screen-space passes found.
//
// Composition with the screen (std.prism.023). Specular: the fallback, times the specular
// occlusion, moves toward the screen-space reflection by the share of the lobe its hits cover.
// Diffuse: without screen-space diffuse light, the fallback is read along the bent normal and times
// the multiple-bounce visibility of the ambient occlusion; with it, the hits bring their light for
// the share `h` of the hemisphere they cover, and the fallback lights the rest, times the smaller of
// the ambient visibility and `1 - h`. Screen hits and occlusion both measure what the nearby
// geometry hides, so taking the stricter one keeps the fallback from leaking without darkening
// twice, and the bounce the multiple-bounce fit stands for is the light the hits bring. The final
// gather differs: its rays cover the whole hemisphere, and `h` measures their coverage.
// The fallback keeps `1 - h` of the light and its own occlusion. It also shores up dark
// estimates on newly visible or recently moving receivers while the gather settles. Material
// occlusion attenuates the environment share, since probe and screen hits already account for
// occluders along their rays.
//
// Over probes (std.prism.023), the screen measures only the near field: the renderer limits the
// occlusion radius and the reach of the diffuse rays to a fraction of the probe spacing, since the
// probes already hold how farther geometry hides the light (their rays, their Chebyshev
// visibility). The diffuse rule above then stands as it is.
// Apply the screen's short-range visibility only to the sky part of a probe reflection. The
// environment fallback already includes it in specularOcclusion, together with material AO.
vec3 shadeEnvironment(MaterialInfo m, vec3 position, vec3 v)
{
    vec3  n         = m.n;
    float nv        = clamp(dot(n, v), 0.0, 1.0);
    vec3  baseColor = m.baseColor.rgb;

    ScreenLighting screen = screenLighting();
#if defined(PASS_TRANSPARENT) && defined(MATERIAL_TRANSMISSION)
    screen.reflection = glassReflection(m.perceptualRoughness);
#endif
    vec3 diffuseNormal = m.bentNormal;
    float nearSpecular = 1.0;
    vec3 nearEmission = vec3(0.0);
    float nearEmissiveCoverage = 0.0;
#ifdef PRISM_TRANSPARENT_OCCLUSION
    float visibility = 1.0;
    if (m.metallic < 1.0 && m.transmissionFactor < 1.0 && m.diffuseTransmissionFactor < 1.0)
    {
        float unused;
        vec4 ambient = transparentVisibility(false, unused);
        visibility = ambient.w;
        // The unblocked cosine hemisphere has a first moment of two thirds along its normal.
        vec3 unblocked = (2.0 / 3.0) * diffuseNormal - ambient.xyz;
        if (visibility < 1.0 && dot(unblocked, diffuseNormal) > 0.0)
            diffuseNormal = normalize(unblocked);
    }
    else if (m.metallic >= 1.0 && screen.reflection.a < 1.0)
    {
        vec4 reflected = transparentVisibility(true, nearEmissiveCoverage);
        nearSpecular = reflected.w;
        nearEmission = reflected.xyz;
    }
#endif
    vec3 specularNormal = n;
#if defined(MATERIAL_ANISOTROPY) || defined(MATERIAL_FIBER)
    specularNormal = iblAnisotropicNormal(n, v, m.perceptualRoughness, m.anisotropyStrength, m.anisotropicB);
#endif
    vec3 reflection = iblReflectionDirection(specularNormal, v, m.perceptualRoughness, m.metallic);
    vec4 probes = vec4(0.0);
    vec3 reflected = vec3(0.0);
    vec4 reflectedSky = vec4(0.0);
    bool needsSpecular = screen.reflection.a < 1.0;
    // The final gather replaces the diffuse light of the probes, except where its history cannot
    // stand alone: `uncertain` tells how much they may support it there.
    float uncertain = 0.0;
    bool needsDiffuse = true;
#ifdef PASS_OPAQUE
    if (screen.gathered)
    {
        vec4 state = texelFetch(prismTextures2D[nonuniformEXT(contactShadows.w)], ivec2(gl_FragCoord.xy), 0);
        float shortHistory = 1.0 - smoothstep(2.0, 10.0, state.x);
        float recentMotion = smoothstep(0.05, 0.6, state.w);
        // A long history can survive a turn while its directions are
        // still settling. Support a large deficit during that interval
        // and give the probes more weight if the loss persists.
        float losingLight = smoothstep(0.1, 0.55, -state.z);
        uncertain = max(0.55 * shortHistory, recentMotion * mix(0.24, 0.45, losingLight));
#ifndef MATERIAL_SHEEN
        needsDiffuse = uncertain > 0.0 || screen.indirect.a < 0.998;   // A half float rounds a full history below one.
#endif
    }
#endif
#ifdef PRISM_PROBES
    if (prismPush.probeVolumeIndex != 0u)
    {
#ifdef PASS_OPAQUE
        float probeShare = probeReflectionShare(m.perceptualRoughness, m.metallic);
        needsSpecular = needsSpecular || probeShare > 0.0;
#endif
        probes = sampleProbeTransport(position, m.ng, diffuseNormal, reflection, needsDiffuse, needsSpecular, true, reflected, reflectedSky);
#ifdef PASS_OPAQUE
        // A probe across a thin wall can see open sky at a closed corner.
        // A covered screen receiver has its own visibility. Limit the volume's
        // excess energy there, preserving narrow reflection lobes.
        if (screen.gathered && reflectedSky.a > 0.0 && screen.indirect.a > 0.25)
        {
            vec3 local = screen.indirect.rgb * (Pi / screen.indirect.a);
            float reference = max(maxComponent(local), 1e-5);
            float support = smoothstep(0.25, 0.75, screen.indirect.a);
            float excess = smoothstep(2.0 * reference, 4.0 * reference, maxComponent(probes.rgb));
            probes.rgb = mix(probes.rgb, local, excess * support);
            float broad = smoothstep(0.5, 0.75, m.perceptualRoughness);
            float skyExcess = smoothstep(2.0 * reference, 4.0 * reference, maxComponent(reflectedSky.rgb));
            reflectedSky *= 1.0 - broad * skyExcess * support;
        }
        // Let traced radiance fill the fraction the cache cannot yet supply.
        screen.reflection *= 1.0 - probeShare * probes.a;
        needsSpecular = screen.reflection.a < 1.0;
#endif
    }
#endif
    vec3 albedo = baseColor;
#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    if (m.subsurface > 0.0)
        albedo = mix(albedo, m.subsurfaceColor, m.subsurface);
#endif
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
        albedo *= clamp(baseColor, 0.0, 1.0);  // Return through a neighboring fiber.
#endif
    vec3 diffuse = probeDiffuseLight(diffuseNormal, probes, m.occlusion) * albedo;
#ifdef PRISM_TRANSPARENT_OCCLUSION
    if (visibility < 1.0)
        diffuse *= multiBounceVisibility(visibility, baseColor);
#endif
    // Screen-space occlusion and bounce sample the front hemisphere. Apply them
    // before mixing in light transmitted from the other side of a thin sheet.
    if (screen.gathered)
    {
        vec3 visibility = multiBounceVisibility(m.ambientVisibility, baseColor);
        vec3 probeLight = diffuse * visibility;
        diffuse = screen.indirect.rgb * albedo + diffuse * (1.0 - screen.indirect.a) * visibility;
#ifdef PASS_OPAQUE
        if (probes.a > 0.25 && uncertain > 0.0)
        {
            const vec3 luma = vec3(0.2126, 0.7152, 0.0722);
            float probeLuma = dot(probeLight, luma);
            float deficit = dot(probeLight - diffuse, luma) / max(probeLuma, 1e-4);
            float probeWeight = uncertain * smoothstep(0.12, 0.55, deficit) * smoothstep(0.25, 0.75, probes.a);
            // A diffuse probe can see sky past a crease even if the reflected
            // lobe sees none. Reject that outlier on well covered receivers.
            if (iblIntensity > 0.0)
                probeWeight *= 1.0 - smoothstep(0.30, 0.55, deficit) * smoothstep(0.25, 0.75, screen.indirect.a);
            diffuse = mix(diffuse, probeLight, probeWeight);
        }
#endif
    }
    else if (screen.diffuse)
        diffuse = screen.indirect.rgb * albedo + diffuse * min(m.ambientVisibility, 1.0 - screen.indirect.a);
    else if (m.ambientVisibility < 1.0)
        diffuse *= multiBounceVisibility(m.ambientVisibility, baseColor * (1.0 - m.metallic));
#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    if (m.diffuseTransmissionFactor > 0.0)
    {
        vec4 back = vec4(0.0);
#ifdef PRISM_PROBES
        if (prismPush.probeVolumeIndex != 0u)
        {
            back = sampleProbeIrradiance(position, -m.ng, -n);
            vec4 sheet = sheetRadiance(position, m.ng, drawRecord().model[3].xyz);
            back = mix(back, vec4(sheet.rgb, 1.0), sheet.a);
        }
#endif
        vec3 scattered = probeDiffuseLight(-n, back, m.occlusion) * m.diffuseTransmissionColor;
#ifdef MATERIAL_VOLUME
        scattered = applyVolumeAttenuation(scattered, diffuseTransmissionThickness(m), m.attenuationColor, m.attenuationDistance);
#endif
        diffuse = mix(diffuse, scattered, m.diffuseTransmissionFactor);
    }
#endif
#ifdef MATERIAL_TRANSMISSION
    // The scene copy already contains shaded radiance. Surface occlusion belongs to the
    // reflected diffuse lobe and must not darken the objects viewed through the glass.
    diffuse = mix(diffuse, iblVolumeRefraction(m, position, v), m.transmissionFactor);
#endif

    vec3 specular = needsSpecular ? probeSpecularLight(reflection, m.perceptualRoughness, reflected, reflectedSky,
                                                      probes.a, m.specularOcclusion * nearSpecular,
                                                      min(nearSpecular, m.nearSpecularVisibility), nearEmissiveCoverage) : vec3(0.0);
    specular = screen.reflection.rgb + (specular + nearEmission) * (1.0 - screen.reflection.a);

#ifdef HAS_NORMAL_MAP
    // A tilted normal can send a reflection beneath the unperturbed surface.
    // Fade that lobe below the horizon without dimming a flat grazing mirror.
    float horizon = clamp(1.0 + dot(reflect(-v, specularNormal), m.ng), 0.0, 1.0);
    specular *= horizon * horizon;
#endif
    vec3 metal      = iblGgxReflectance(nv, m.perceptualRoughness, m.ggxAlbedo, baseColor, 1.0) * specular;
    vec3 dielectric = mix(diffuse, specular, iblGgxReflectance(nv, m.perceptualRoughness, m.ggxAlbedo, m.f0Dielectric, m.specularWeight));
#ifdef MATERIAL_IRIDESCENCE
    metal      = mix(metal, specular * m.filmMetal, m.iridescenceFactor);
    dielectric = mix(dielectric, rgbMix(diffuse, specular, m.filmDielectric), m.iridescenceFactor);
#endif

    vec3 color = mix(dielectric, metal, m.metallic);
#ifdef MATERIAL_SHEEN
    // The broad cloth lobe sees the same hemisphere as the diffuse layer. Retain the
    // Charlie sky filter, but transport local light even when the sky is disabled.
    vec3 sheenSky = iblSheenLight(n, v, m.sheenRoughness, 1.0);
    vec3 sheen = probeFilteredLight(sheenSky, diffuseNormal, 0.0, probes.rgb, probes.a,
                                    m.specularOcclusion, m.specularOcclusion, 0.0);
    color = sheen * m.sheenColor * m.sheenAlbedo + color * (1.0 - maxComponent(m.sheenColor) * m.sheenAlbedo);
#endif
#ifdef MATERIAL_CLEARCOAT
    vec4 coatProbes = vec4(0.0);
    vec4 coatSky = vec4(0.0);
#ifdef PRISM_PROBES
    if (prismPush.probeVolumeIndex != 0u && m.clearcoatFactor > 0.0)
    {
        vec3 coatReflection;
        coatProbes = sampleProbeTransport(position, m.ng, n, reflect(-v, m.clearcoatNormal), true, true, true, coatReflection, coatSky);
        coatProbes.rgb = coatReflection;
    }
#endif
    vec3 coat = probeSpecularLight(reflect(-v, m.clearcoatNormal), m.clearcoatRoughness, coatProbes.rgb, coatSky, coatProbes.a,
                                   m.specularOcclusion, m.nearSpecularVisibility, 0.0);
    color = mix(color, coat, m.clearcoatFactor);
#endif
    return color;
}

// Returns `bent`, the bent normal of visibility `visibility` at a surface of normal `n`, turned
// toward `n` as far as its cone of visibility needs to stay above the surface. The cone, of
// aperture `acos(sqrt(1 - visibility))`, lies in the hemisphere of `n` only within `asin(sqrt(1 -
// visibility))` of it: an open surface has its bent normal along `n`. A bent normal measured at a
// coarser resolution, or across a silhouette, leans further; its cone would then leave out the
// grazing reflections of a convex surface, and ring its silhouette with a dark band.
vec3 visibleBentNormal(vec3 n, vec3 bent, float visibility)
{
    float cosLimit = sqrt(visibility);
    float cosBent  = dot(bent, n);
    if (cosBent >= cosLimit)
        return bent;

    vec3  tangent = bent - n * cosBent;
    float length2 = dot(tangent, tangent);
    if (length2 < 1e-12)
        return n;
    return n * cosLimit + tangent * (inversesqrt(length2) * sqrt(1.0 - visibility));
}

// Applies to `m` the ambient occlusion the stage provides, and derives the specular occlusion
// seen from `v`: Lagarde and de Rousiers, "Moving Frostbite to Physically Based Rendering"
// (2014), which narrows the visible cone with roughness.
void applyOcclusion(inout MaterialInfo m, Surface s, vec3 v)
{
    float nv = clamp(dot(m.n, v), 0.0, 1.0);
    m.specularOcclusion = clamp(pow(nv + m.occlusion, exp2(-16.0 * m.alphaRoughness - 1.0)) - 1.0 + m.occlusion, 0.0, 1.0);
#ifdef PRISM_AMBIENT_OCCLUSION
    vec4 ambient = ambientOcclusion(s);
    if (dot(ambient.xyz, ambient.xyz) > 0.0)
    {
        // A bent normal comes with a visibility cone: the specular occlusion is the share of the
        // lobe inside it (ground-truth specular occlusion) rather than a guess from the visibility,
        // relative to the share the open hemisphere leaves, which the prefiltered light already has.
        // The horizon search resolves directions no finer than a few tens of degrees, and a mirror
        // lobe against its cone would turn each step of the measure into a hard edge: the lobe
        // compared with the cone is at least as wide as that.
        vec3  r     = reflect(-v, m.n);
        float lobe  = max(m.alphaRoughness, 0.25);
        float open  = specularOcclusion(m.n, 1.0, r, lobe);
        m.ambientVisibility = clamp(ambient.w, 0.0, 1.0);
        m.bentNormal        = visibleBentNormal(m.n, normalize(ambient.xyz), m.ambientVisibility);
        //
        // The cone places the hidden share of the hemisphere in a band all around its horizon. A
        // small share hides little in any one direction, yet the band would still remove a
        // grazing mirror reflection whole, as at the silhouette of a convex surface: until a
        // quarter of the hemisphere is hidden, the estimate moves from the one of Lagarde, which
        // does not place the occlusion, to the cone.
        float cone    = clamp(specularOcclusion(m.bentNormal, m.ambientVisibility, r, lobe) / max(open, 1e-4), 0.0, 1.0);
        float spread  = clamp(pow(nv + m.ambientVisibility, exp2(-16.0 * m.alphaRoughness - 1.0)) - 1.0 + m.ambientVisibility, 0.0, 1.0);
        m.nearSpecularVisibility = mix(spread, cone, smoothstep(0.0, 0.25, 1.0 - m.ambientVisibility));
        m.specularOcclusion *= m.nearSpecularVisibility;
    }
    else if (ambient.w < 1.0)
    {
        float visibility    = clamp(ambient.w, 0.0, 1.0);
        float occlusion     = m.occlusion * visibility;
        m.ambientVisibility = visibility;
        m.nearSpecularVisibility = clamp(pow(nv + visibility, exp2(-16.0 * m.alphaRoughness - 1.0)) - 1.0 + visibility, 0.0, 1.0);
        m.specularOcclusion = clamp(pow(nv + occlusion, exp2(-16.0 * m.alphaRoughness - 1.0)) - 1.0 + occlusion, 0.0, 1.0);
    }
#endif
}

// What one light brings to a surface point for each lobe of the material, integrated over the
// light's shape.
//
// For a punctual light, each lobe is evaluated toward the light; `shadeLight` then gives the
// Sample Viewer's punctual shading. A sized light fills the same terms with integrals: the form
// factor of its shape for the diffuse lobe, a linearly transformed cosine for the GGX lobes,
// with the split-sum table's magnitude and Fresnel split, and the representative point of the
// sun disk. The other lobes (sheen, transmission, diffuse transmission) are evaluated toward the
// light's center with the irradiance the diffuse lobe receives; anisotropic lobes are integrated
// as isotropic ones of the same area.
struct LightIncidence
{
    vec3  toLight;      // From the surface to the light's center, a unit direction for a directional light.
    vec3  l;            // Unit direction toward the light's center.
    vec3  intensity;    // Illuminance at normal incidence that a point at the center would bring.
    vec3  irradiance;   // Cosine-weighted irradiance on the shading normal: the diffuse lobe's light.
    vec3  specular;     // The base GGX lobe integrated over the light, before Fresnel.
    float fresnel;      // Weight of f90 against f0 in the base lobe's Fresnel: (1 - v.h)^5, or its average.
    vec3  coat;         // The clear coat's GGX lobe integrated over the light, before Fresnel.
    bool  reaches;      // Whether the light reaches the point at all.
#if defined(MATERIAL_FIBER) || defined(MATERIAL_SPECULAR)
    float radius;       // Apparent angular half-width of the light.
#endif
};

// Returns the base GGX lobe toward `l` times the cosine: distribution times visibility times n.l.
float baseLobe(MaterialInfo m, vec3 v, vec3 l, vec3 h, float alpha)
{
    vec3  n  = m.n;
    float nl = clamp(dot(n, l), 0.0, 1.0);
    float nv = clamp(dot(n, v), 0.0, 1.0);
    float nh = clamp(dot(n, h), 0.0, 1.0);
#ifdef MATERIAL_ANISOTROPY
    float alphaT = mix(alpha, 1.0, m.anisotropyStrength * m.anisotropyStrength);
    float alphaB = alpha;
    vec3  tA     = m.anisotropicT;
    vec3  bA     = m.anisotropicB;
    return nl * visibilityGgxAnisotropic(nl, nv, dot(bA, v), dot(tA, v), dot(tA, l), dot(bA, l), alphaT, alphaB)
              * distributionGgxAnisotropic(nh, dot(tA, h), dot(bA, h), alphaT, alphaB);
#else
    return nl * visibilityGgx(nl, nv, alpha) * distributionGgx(nh, alpha);
#endif
}

// Returns the clear coat's GGX lobe toward `l` times the cosine.
float coatLobe(MaterialInfo m, vec3 v, vec3 l, vec3 h, float alpha)
{
    vec3  cn    = m.clearcoatNormal;
    float cnl   = clamp(dot(cn, l), 0.0, 1.0);
    float cnv   = clamp(dot(cn, v), 0.0, 1.0);
    float cnh   = clamp(dot(cn, h), 0.0, 1.0);
    return cnl * visibilityGgx(cnl, cnv, alpha) * distributionGgx(cnh, alpha);
}

// Opposite directions have no half vector, as for a backlit sheet.
vec3 halfDirection(vec3 v, vec3 l)
{
    vec3 h = v + l;
    return h * inversesqrt(max(dot(h, h), 1e-20));
}

// Returns what a punctual light brings: `pointToLight` points from the surface to the light (a
// unit direction for a directional light), and `intensity` is its illuminance at normal incidence.
LightIncidence punctualIncidence(MaterialInfo m, vec3 v, vec3 pointToLight, vec3 intensity)
{
    LightIncidence li;
    li.reaches = maxComponent(intensity) > 0.0;
#ifdef MATERIAL_SPECULAR
    if (m.iris.x > 0.0)
    {
        li.reaches = li.reaches && dot(pointToLight, pointToLight) > 0.0;
        li.l = li.reaches ? normalize(pointToLight) : vec3(0.0);
        li.intensity = intensity;
        li.radius = 0.0;
        return li;
    }
#endif
#if !defined(MATERIAL_CLEARCOAT) && !defined(MATERIAL_TRANSMISSION) && !defined(MATERIAL_DIFFUSE_TRANSMISSION)
#ifdef MATERIAL_FIBER
    li.reaches = li.reaches && (m.fiberTilt > 0.0 || dot(m.n, pointToLight) > 0.0);
#else
    li.reaches = li.reaches && dot(m.n, pointToLight) > 0.0;
#endif
#endif
    if (!li.reaches)
        return li;

    li.toLight    = pointToLight;
    li.l          = normalize(pointToLight);
    li.intensity  = intensity;
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
    {
        li.radius = 0.0;
        return li;
    }
#endif
    li.irradiance = intensity * clamp(dot(m.n, li.l), 0.0, 1.0);
    vec3 h        = halfDirection(v, li.l);
    li.specular   = intensity * baseLobe(m, v, li.l, h, max(m.alphaRoughness, DirectMinAlpha));
    li.fresnel    = schlickWeight(dot(v, h));
    li.coat       = vec3(0.0);
#ifdef MATERIAL_CLEARCOAT
    li.coat = intensity * coatLobe(m, v, li.l, h, max(m.clearcoatRoughness * m.clearcoatRoughness, DirectMinAlpha));
#endif
    return li;
}

#ifdef PRISM_LIGHTS
// Returns what a directional light brings from the unit direction `l`, with its `illuminance`,
// when its disk has the angular radius of sine `sinRadius` and cosine `cosRadius`.
//
// Diffuse light is the clipped form factor of the disk. Each GGX lobe reflects the point of the
// disk closest to its mirror direction, widened as a roughness grown by half the angular radius
// would be, which keeps its energy (after Karis, "Real Shading in Unreal Engine 4", 2013).
LightIncidence sunIncidence(MaterialInfo m, vec3 v, vec3 l, vec3 illuminance, float sinRadius, float cosRadius)
{
    if (sinRadius <= 0.0)
        return punctualIncidence(m, v, l, illuminance);

    LightIncidence li;
    float sin2    = sinRadius * sinRadius;
    li.toLight    = l;
    li.l          = l;
    li.intensity  = illuminance;
    li.reaches    = maxComponent(illuminance) > 0.0;
#ifdef MATERIAL_SPECULAR
    if (m.iris.x > 0.0)
    {
        li.radius = sinRadius;
        return li;
    }
#endif
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
    {
        li.radius = sinRadius;
        return li;
    }
#endif
    li.irradiance = illuminance * lightSphereFormFactor(sin2, dot(m.n, l)) / sin2;

    vec3  r      = reflect(-v, m.n);
    vec3  toward = lightSunDirection(l, r, m.n, sinRadius, cosRadius);
    vec3  h       = halfDirection(v, toward);
    float alpha   = max(m.alphaRoughness, DirectMinAlpha);
    float widened = min(alpha + 0.5 * sinRadius, 1.0);
    float energy  = alpha / widened;
    li.specular = illuminance * baseLobe(m, v, toward, h, alpha) * energy * energy;
    li.fresnel  = schlickWeight(dot(v, h));
    li.coat     = vec3(0.0);
#ifdef MATERIAL_CLEARCOAT
    vec3  coatToward  = lightSunDirection(l, reflect(-v, m.clearcoatNormal), m.clearcoatNormal, sinRadius, cosRadius);
    float coatAlpha   = max(m.clearcoatRoughness * m.clearcoatRoughness, DirectMinAlpha);
    float coatWidened = min(coatAlpha + 0.5 * sinRadius, 1.0);
    float coatEnergy  = coatAlpha / coatWidened;
    li.coat = illuminance * coatLobe(m, v, coatToward, halfDirection(v, coatToward), coatAlpha) * coatEnergy * coatEnergy;
#endif
    return li;
}

// Returns what the light `light` of the light grid brings to the point `position`.
LightIncidence lightIncidence(MaterialInfo m, vec3 v, vec3 position, SceneLight light, bool directional)
{
    vec3 toLight = directional ? -light.direction : light.position - position;
#ifdef PRISM_PUNCTUAL_ONLY
    return punctualIncidence(m, v, toLight, lightIntensity(light, toLight));
#else
    if (directional)
        return sunIncidence(m, v, toLight, light.intensity, light.extentX, light.extentY);
    if (!lightIsSized(light))
        return punctualIncidence(m, v, toLight, lightIntensity(light, toLight));

    LightIncidence li;
    float distance = length(toLight);
    float fade     = lightRangeWindow(light.range, distance) * lightSpotFalloff(light, toLight);
    bool  oneSided = (light.kind == LightRect || light.kind == LightDisk) && !light.twoSided;
    if (oneSided && dot(light.direction, -toLight) <= 0.0)
        fade = 0.0;

    li.toLight    = toLight;
    li.l          = toLight / max(distance, 1e-6);
    li.intensity  = lightCenterIntensity(light, toLight) * fade;
    li.irradiance = vec3(0.0);
    li.specular   = vec3(0.0);
    li.fresnel    = 0.0;
    li.coat       = vec3(0.0);
    li.reaches    = fade > 0.0;
    if (!li.reaches)
        return li;

#ifdef MATERIAL_SPECULAR
    if (m.iris.x > 0.0)
    {
        float extent = max(light.extentX, light.extentY);
        li.radius = extent / max(distance, extent + 1e-6);
        li.reaches = distance > 0.0;
        return li;
    }
#endif
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
    {
        float extent = max(light.extentX, light.extentY);
        li.radius = extent / max(distance, extent + 1e-6);
        return li;
    }
#endif

    vec3 radiance = lightLuminance(light) * fade;
    li.irradiance = LightPi * radiance * lightShapeFormFactor(light, position, lightCosineTransform(m.n));

    // The base lobe: anisotropy is integrated as the isotropic lobe of the same area.
    float nv        = clamp(dot(m.n, v), 0.0, 1.0);
    float roughness = m.perceptualRoughness;
#ifdef MATERIAL_ANISOTROPY
    float alphaB = max(m.alphaRoughness, DirectMinAlpha);
    float alphaT = mix(alphaB, 1.0, m.anisotropyStrength * m.anisotropyStrength);
    roughness = sqrt(sqrt(alphaT * alphaB));
    vec2 albedo = iblGgxAlbedo(nv, roughness);
#else
    vec2 albedo = m.ggxAlbedo;
#endif
    mat3 frame  = lightLtcTransform(lightLtcEntry(nv, roughness), m.n, v);
    li.specular = radiance * lightShapeFormFactor(light, position, frame) * (albedo.x + albedo.y);
    li.fresnel  = albedo.y / max(albedo.x + albedo.y, 1e-6);
#ifdef MATERIAL_CLEARCOAT
    float cnv        = clamp(dot(m.clearcoatNormal, v), 0.0, 1.0);
    vec2  coatAlbedo = iblGgxAlbedo(cnv, m.clearcoatRoughness);
    mat3  coatFrame  = lightLtcTransform(lightLtcEntry(cnv, m.clearcoatRoughness), m.clearcoatNormal, v);
    li.coat = radiance * lightShapeFormFactor(light, position, coatFrame) * (coatAlbedo.x + coatAlbedo.y);
#endif
    return li;
#endif
}
#endif

#ifdef MATERIAL_DIFFUSE_TRANSMISSION
// A cosine averaged over a uniform range and renormalized over the sphere.
vec3 diffusedCosine(float facing, vec3 width)
{
    vec3 span = clamp(facing + width, vec3(0.0), width * 2.0);
    return (max(facing - width, 0.0) + span * span / max(4.0 * width, 1e-6)) / (1.0 + width * width / 3.0);
}
#endif

#ifdef MATERIAL_FIBER
// A normalized longitudinal Gaussian widened by the apparent size of the emitter.
float fiberLobe(float angle, float width, float variance, float logAzimuth)
{
    float inverse = inversesqrt(width * width + variance);
    float offset = angle * inverse;
    return 0.19947114 * inverse * exp(logAzimuth - 0.5 * offset * offset);
}

// Reflected, transmitted and internally reflected paths of a cylindrical fiber (Marschner et al.).
vec3 shadeFiber(MaterialInfo m, vec3 v, LightIncidence light)
{
    float sinLight   = clamp(dot(m.fiberAxis, light.l), -1.0, 1.0);
    float cosLight   = sqrt(max(1.0 - sinLight * sinLight, 0.0));
    float sinView    = m.fiberView.x;
    float cosView    = m.fiberView.y;
    float directions = dot(v, light.l);
    float along      = sinLight * sinView;
    float across     = cosLight * cosView;
    float cosAzimuth = clamp((directions - along) / max(across, 1e-4), -1.0, 1.0);
    float longitudinal = 0.5 * (asin(sinLight) + m.fiberViewAngle);

    float f0          = m.fiberF0;
    float towardHalf  = sqrt(max(0.5 + 0.5 * directions, 0.0));
    float innerSquare = max(0.5 + 0.5 * (along + across), 0.0);
    float fresnel = f0 + (1.0 - f0) * schlickWeight(towardHalf);
    float inside  = f0 + (1.0 - f0) * schlickWeight(sqrt(innerSquare));

    float tilt     = m.fiberTilt - 1.0;
    float width    = m.fiberWidth;
    float variance = 0.25 * light.radius * light.radius;
    vec3  tint     = clamp(m.baseColor.rgb, 0.0, 1.0);
    float pass     = 0.97 * (1.0 - inside) * (1.0 - inside);
    float reflected   = fresnel * fiberLobe(longitudinal + 2.0 * tilt, width, variance, 0.0) * (0.25 * sqrt(0.5 + 0.5 * cosAzimuth));
    // Project the light onto the cross section, then widen each azimuth lobe while
    // approximately preserving its integral.
    float azimuthVariance = m.fiberSpread + variance / max(cosLight * cosLight, 0.25);
    float ttSpread  = 1.0 / (1.0 + 3.65 * azimuthVariance);
    float trtSpread = 1.0 / (1.0 + 17.0 * azimuthVariance);
    float transmitted = pass * sqrt(ttSpread) * fiberLobe(longitudinal - tilt, 0.5 * width, variance, -3.65 * ttSpread * (1.0 + cosAzimuth) - 0.33);
    float bounced = pass * inside * sqrt(trtSpread) * fiberLobe(longitudinal - 4.0 * tilt, 2.0 * width, variance, -17.0 * trtSpread * (1.0 - cosAzimuth) + 0.22);
    // Convert the longitudinal response to projected solid angle. Near an axis the finite
    // width of a strand or card bounds the concentration. Redistribute a share over the groom.
    vec3 single   = (reflected + tint * (transmitted + tint * bounced)) / max(innerSquare, 0.25);
    vec3 multiple = tint * tint * ((1.0 - f0) / (Pi * Pi));
    return light.intensity * cosLight * mix(single, multiple, 0.08);
}
#endif

#ifdef MATERIAL_SPECULAR
// Local iris coordinates in corneal radii, centered on the sphere.
void prepareIris(inout MaterialInfo m, vec3 position)
{
    if (m.iris.x <= 0.0)
        return;

    DrawRecord draw = drawRecord();
    mat3 toLocal = transpose(mat3(draw.normalMatrix));
    m.irisPoint = (toLocal * (position - draw.model[3].xyz)) * m.iris.x - vec3(0.0, 0.0, m.iris.y);
    if (draw.normalMatrix[0].w == 0.0 || dot(m.irisPoint, m.irisPoint) >= 1.0)
        m.iris.x = 0.0;
}

// The diffuse view factor of the limbal aperture and the escape cone of
// its dielectric bound the irradiance of a broad, unresolved environment.
float irisAmbient(MaterialInfo m)
{
    float radius2 = m.iris.z * m.iris.z;
    float height = max(sqrt(max(1.0 - radius2, 0.0)) - m.irisPoint.z, 1e-4);
    float height2 = height * height;
    float offset = height2 + dot(m.irisPoint.xy, m.irisPoint.xy) - radius2;
    float aperture = 0.5 - 0.5 * offset * inversesqrt(offset * offset + 4.0 * radius2 * height2);
    float eta = 1.0 / clamp(m.ior, 1.0, 2.5);
    return aperture * eta * eta;
}

// The iris is evaluated on its own diffuse surface, before the cornea's
// independent GGX reflection is composited over the shaded scene.
vec3 shadeIris(MaterialInfo m, LightIncidence light)
{
    DrawRecord draw = drawRecord();
    mat3 toLocal = transpose(mat3(draw.normalMatrix));
    vec3 pupil = m.irisPoint;
    float inside = max(1.0 - dot(pupil, pupil), 0.0);
    vec3 outside = normalize(toLocal * light.l);
    vec3 ray = outside;
    float eta = 1.0 / clamp(m.ior, 1.0, 2.5);
    float axial = 0.0;
    float path = 0.0;
    vec3 entry = vec3(0.0);
    // Trace backwards to the cap, then refine the entry with the bent ray.
    for (int step = 0; step < 2; ++step)
    {
        float along = dot(pupil, ray);
        path = sqrt(along * along + inside) - along;
        entry = pupil + path * ray;
        axial = dot(entry, outside);
        ray = -refract(-outside, entry, eta);
    }

    float spread = max(path * light.radius, 0.025);
    float radius2 = dot(entry.xy, entry.xy);
    float opening = 1.0 - smoothstep(m.iris.z - spread, m.iris.z + spread, sqrt(radius2));
    float litCap = smoothstep(0.0, max(light.radius, 0.05), axial) * step(0.0, entry.z);
    float ratio = (1.0 - eta) / (1.0 + eta);
    float f0 = ratio * ratio;
    float transmission = (1.0 - f0) * (1.0 - schlickWeight(clamp(axial, 0.0, 1.0)));

    // Approximate the axial compression with a radial redistribution.
    // The squared-radius profile has zero mean over the aperture, so it
    // concentrates flux rather than lifting the entire iris.
    float focus = 1.0;
    if (m.iris.w > 0.0)
    {
        float scale = max(1.0 - (1.0 - eta) * (1.0 - pupil.z), 0.8);
        float compression = 1.0 / (scale * scale) - 1.0;
        float profile = 1.0 - 2.0 * clamp(radius2 / (m.iris.z * m.iris.z), 0.0, 1.0);
        focus += m.iris.w * compression * profile;
    }
    float facing = max(dot(m.n, normalize(mat3(draw.model) * ray)), 0.0);
    return light.intensity * (opening * litCap * transmission * focus * facing / Pi) * m.baseColor.rgb;
}
#endif

// Light a light sends toward `v` from the surface, from what it brings to each lobe.
vec3 shadeLight(MaterialInfo m, vec3 v, LightIncidence li)
{
#ifdef MATERIAL_SPECULAR
    if (m.iris.x > 0.0)
        return shadeIris(m, li);
#endif
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
        return shadeFiber(m, v, li);
#endif
    vec3  n         = m.n;
    vec3  baseColor = m.baseColor.rgb;
    vec3  l         = li.l;
    vec3  h         = halfDirection(v, l);
    float nl        = clamp(dot(n, l), 0.0, 1.0);
    float nv        = clamp(dot(n, v), 0.0, 1.0);
    float nh        = clamp(dot(n, h), 0.0, 1.0);

    vec3 dielectricF0      = m.f0Dielectric * m.specularWeight;
    vec3 dielectricFresnel = dielectricF0 + (m.f90Dielectric - dielectricF0) * li.fresnel;
    vec3 metalFresnel      = baseColor + (vec3(1.0) - baseColor) * li.fresnel;
    vec3 diffuse           = li.irradiance * baseColor / Pi;

#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    if (m.subsurface > 0.0)
    {
        float facing = dot(n, l);
        vec3 width = m.subsurfaceWidth;
        vec3 profile = 0.25 * diffusedCosine(facing, width) + 0.75 * diffusedCosine(facing, min(width * 3.0, 1.0));
        vec3 energy = max(li.irradiance + li.intensity * (profile - nl), 0.0);
        diffuse = mix(diffuse, energy * m.subsurfaceColor / Pi, m.subsurface);
    }

    diffuse *= 1.0 - m.diffuseTransmissionFactor;
    if (m.diffuseTransmissionFactor > 0.0 && dot(n, l) < 0.0)
    {
        // Light from behind scatters through, seen as if mirrored on the surface.
        float behind    = clamp(dot(-n, l), 0.0, 1.0);
        vec3  scattered = li.intensity * behind * m.diffuseTransmissionColor / Pi;
        if (m.diffuseTransmissionDirectionality > 0.0)
        {
            // Centering both directions about the cosine-weighted mean preserves total energy.
            vec3 mean = n * (2.0 / 3.0);
            float alignment = dot(-l - mean, v - mean);
            scattered *= max(0.0, 1.0 + m.diffuseTransmissionDirectionality * alignment);
        }
        vec3  mirrored  = normalize(l + 2.0 * n * dot(-l, n));
        dielectricFresnel = fresnelSchlick(dielectricF0, m.f90Dielectric, clamp(dot(v, halfDirection(v, mirrored)), 0.0, 1.0));
#ifdef MATERIAL_VOLUME
        scattered = applyVolumeAttenuation(scattered, diffuseTransmissionThickness(m), m.attenuationColor, m.attenuationDistance);
#endif
        diffuse += scattered * m.diffuseTransmissionFactor;
    }
#endif

#ifdef MATERIAL_TRANSMISSION
    {
        // Light that crosses the volume reaches the viewer through the refracted lobe.
        vec3 refracted = vec3(0.0);
        if (dot(m.ng, li.l) < 0.0)
        {
            vec3 ray = volumeTransmissionRay(n, v, m.thickness, m.ior);
            vec3 toLight = li.toLight - ray;
            if (dot(m.ng, toLight) < 0.0)
            {
                vec3  through   = normalize(toLight);
                vec3  mirrored  = normalize(through + 2.0 * n * dot(-through, n));
                vec3  hm        = halfDirection(v, mirrored);
                float roughness = max(applyIorToRoughness(m.alphaRoughness, m.ior), DirectMinAlpha);
                float lobe      = distributionGgx(clamp(dot(n, hm), 0.0, 1.0), roughness) * visibilityGgx(clamp(dot(n, mirrored), 0.0, 1.0), nv, roughness);
                refracted = li.intensity * baseColor * lobe;
#ifdef MATERIAL_VOLUME
                refracted = applyVolumeAttenuation(refracted, length(ray), m.attenuationColor, m.attenuationDistance);
#endif
            }
        }
        diffuse = mix(diffuse, refracted, m.transmissionFactor);
    }
#endif

    // The energy the single-scattering lobe loses comes back by multiple scattering, tinted by
    // F0 (Kulla and Conty; Fdez-Aguera's term for the environment).
    float lost = 1.0 / max(m.ggxAlbedo.x + m.ggxAlbedo.y, 1e-4) - 1.0;
    vec3 metalSpecular = li.specular * (vec3(1.0) + baseColor * lost);
    vec3 specular      = li.specular * (vec3(1.0) + dielectricF0 * lost);

    vec3 metal      = metalFresnel * metalSpecular;
    vec3 dielectric = mix(diffuse, specular, dielectricFresnel);
#ifdef MATERIAL_IRIDESCENCE
    metal      = mix(metal, metalSpecular * m.filmMetal, m.iridescenceFactor);
    dielectric = mix(dielectric, rgbMix(diffuse, specular, m.filmDielectric), m.iridescenceFactor);
#endif

    vec3 color = mix(dielectric, metal, m.metallic);
#ifdef MATERIAL_SHEEN
    vec3  sheen      = li.irradiance * m.sheenColor * distributionCharlie(m.sheenRoughness, nh) * visibilitySheen(nl, nv, m.sheenRoughness);
    float sheenTaken = maxComponent(m.sheenColor) * max(m.sheenAlbedo, iblSheenAlbedo(nl, m.sheenRoughness));
    color = sheen + color * (1.0 - sheenTaken);
#endif
#ifdef MATERIAL_CLEARCOAT
    color = mix(color, li.coat, m.clearcoatFactor);
#endif
    return color;
}

// All lights see the same surface and view direction. Evaluate the film,
// coat and split sum once, before entering the light grid.
void prepareLighting(inout MaterialInfo m, vec3 v)
{
    float nv = clamp(dot(m.n, v), 0.0, 1.0);
    m.ggxAlbedo = iblGgxAlbedo(nv, m.perceptualRoughness);
#ifdef MATERIAL_FIBER
    if (m.fiberTilt > 0.0)
    {
        float sine = clamp(dot(m.fiberAxis, v), -1.0, 1.0);
        m.fiberView = vec2(sine, sqrt(max(1.0 - sine * sine, 0.0)));
        m.fiberViewAngle = asin(sine);
        // Convert the longitudinal deviation to the half-angle used by shadeFiber.
        m.fiberWidth = max(0.363 * m.perceptualRoughness + 0.406 * m.alphaRoughness, 0.045);
        // The Chiang azimuthal logistic variance, less its value at roughness 0.5.
        float scale = 0.166 * m.perceptualRoughness + 0.748 * m.alphaRoughness;
        m.fiberSpread = max((Pi * Pi / 3.0) * scale * scale - 0.24, 0.0);
        float index = clamp(m.ior, 1.01, 2.5);
        float ratio = (index - 1.0) / (index + 1.0);
        m.fiberF0 = ratio * ratio;
    }
#endif
#ifdef MATERIAL_SHEEN
    m.sheenAlbedo = iblSheenAlbedo(nv, m.sheenRoughness);
#endif
#ifdef MATERIAL_IRIDESCENCE
    m.filmMetal = m.filmDielectric = vec3(0.0);
    if (m.iridescenceFactor > 0.0)
    {
        if (m.metallic > 0.0)
            m.filmMetal = evalIridescence(1.0, m.iridescenceIor, nv, m.iridescenceThickness, m.baseColor.rgb);
        if (m.metallic < 1.0)
            m.filmDielectric = evalIridescence(1.0, m.iridescenceIor, nv, m.iridescenceThickness, m.f0Dielectric);
    }
#endif
#ifdef MATERIAL_CLEARCOAT
    m.clearcoatFactor *= fresnelSchlick(m.clearcoatF0, 1.0, clamp(dot(m.clearcoatNormal, v), 0.0, 1.0));
    m.emissive *= 1.0 - m.clearcoatFactor;
#endif
}

#ifdef PRISM_LIGHTS
vec3 directLighting(MaterialInfo m, vec3 v, Surface s, SceneLight light, mat2x3 footprint, float viewDepth, bool directional)
{
    LightIncidence incident = lightIncidence(m, v, s.position, light, directional);
    if (!incident.reaches)
        return vec3(0.0);

    vec3 shadowNormal = m.ng;
#ifdef MATERIAL_DIFFUSE_TRANSMISSION
    if (m.diffuseTransmissionFactor > 0.0 && dot(shadowNormal, incident.l) < 0.0)
        shadowNormal = -shadowNormal;
#endif
    // A clipped emitter can reach the surface yet contribute to no lobe.
    // Test the full response, including transmission and coat, before PCSS.
    // Transparent receivers still have to mark their virtual shadow pages.
    vec3 incoming = shadeLight(m, v, incident);
#ifndef PRISM_SURFACE_MARKS
    if (all(equal(incoming, vec3(0.0))))
        return vec3(0.0);
#endif
    vec3 shadow = sceneLightVisibility(light, s.position, shadowNormal, footprint, viewDepth, directional);
    if (any(greaterThan(shadow, vec3(0.0))))
        return incoming * shadow;
    return vec3(0.0);
}
#endif

// Returns the radiance the surface sends toward the viewer at `s`, and its opacity in alpha.
vec4 shadeSurface(Surface s)
{
    MaterialInfo m = evaluateMaterial(s);
#ifdef ALPHA_BLEND
    if (m.baseColor.a <= 0.0)
        return vec4(0.0);
#endif
#ifdef MATERIAL_UNLIT
    return m.baseColor;
#else
    vec3 v = normalize(towardCamera(s.position));
    prepareLighting(m, v);
    applyOcclusion(m, s, v);
#ifdef MATERIAL_SPECULAR
    prepareIris(m, s.position);
#endif
    vec3 color = shadeEnvironment(m, s.position, v);
#ifdef MATERIAL_SPECULAR
    if (m.iris.x > 0.0)
        color *= irisAmbient(m);
#endif
    if (maxComponent(lightColor.rgb) > 0.0)
    {
        LightIncidence headlight = punctualIncidence(m, v, lightDirection.xyz, lightColor.rgb);
        if (headlight.reaches)
            color += shadeLight(m, v, headlight);
    }
#ifdef PRISM_LIGHTS
    // The scene's lights that reach the point, with their shadows (lights.glsl).
#ifdef PASS_VISIBILITY_RESOLVE
    mat2x3 footprint = mat2x3(resolvePositionDx, resolvePositionDy);
#else
    mat2x3 footprint = mat2x3(dFdx(s.position), dFdy(s.position));
#endif
    LightList lights = lightList(s.position, gl_FragCoord.xy);
    // Directionals precede the cluster list. Keep the two loops separate so
    // local lights never carry cascade, virtual page or contact mask state.
    for (uint i = 0u; i < lights.directional; ++i)
    {
        SceneLight light = lightRecord(lightDirectional(i).x);
        color += directLighting(m, v, s, light, footprint, lights.viewDepth, true);
    }
    for (uint i = 0u; i < lights.count; ++i)
    {
        SceneLight light = lightRecord(lightClusterLight(lights.first + i));
        color += directLighting(m, v, s, light, footprint, lights.viewDepth, false);
    }
#endif
    color += m.emissive;
    return vec4(color, m.baseColor.a);
#endif
}
