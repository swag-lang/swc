// The lights of a Prism.LightGrid and their shadows. Punctual lights follow the Khronos glTF
// Sample Viewer (source/shaders/punctual.glsl); sized lights are integrated over their shape with
// linearly transformed cosines. Inserted after the prelude of a stage that defines PRISM_LIGHTS;
// Prism.LightGrid.bind supplies the data.
//
// Nothing here depends on the pass: the forward pass, the transparent pass and a compute resolve
// of a visibility buffer give each function the world position and the pixel, and light the
// surface with what they read:
//
//     LightList lights = lightList(position, pixel);
//     for (uint i = 0u; i < lightListCount(lights); i++)
//     {
//         SceneLight light   = lightListLight(lights, i);
//         vec3       toLight = lightPointToLight(light, position);
//         vec3       arrives = lightIntensity(light, toLight) * lightShadow(light, position, normal, lights.viewDepth, pixel);
//     }
//
// A punctual light gives its illuminance with lightIntensity. A sized light (a sphere, tube,
// rectangle or disk, or a sun with an angular diameter) is integrated over its shape for each
// lobe: lightShapeFormFactor gives the share of a linearly transformed cosine its shape covers,
// horizon clipped, and lightSunDirection the representative point of the sun disk; the material
// functions turn them into radiance.
//
// The light data is one storage buffer of texels of four 32-bit words, read through lightTexel:
// a header, the lights, the shadow views, the cluster ranges and the light index list. Its index
// in the buffer table is the first push constant, and the prelude's PRISM_BUFFER reaches the
// table. The shadow atlas is a depth texture read through a comparison sampler, and through a
// plain one to find the casters of a soft shadow; the table of linearly transformed cosines is a
// 32-bit float texture read texel by texel.

#ifdef PRISM_LIGHTS

// A stage whose prelude declares a larger push constant block starts it with lightDataIndex.
#ifndef PRISM_PUSH_DECLARED
PRISM_PUSH_CONSTANTS
{
    uint lightDataIndex;
    uint probeVolumeIndex;   // Constants of the probe volume, zero when shading does not read it (probes.glsl).
    uint probeDataIndex;     // Data of its probes.
} prismPush;
#endif

PRISM_BUFFER(LightData) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(prismLightBuffers);

uvec4 lightTexel(uint index)
{
    return prismBuffer(prismLightBuffers, prismPush.lightDataIndex).texels[index];
}

// The textures, through the table entries of header texel 14.
uvec4 lightTextures() { return lightTexel(14u); }
#define lightShadowAtlas(atlas) prismTexture2DShadow(atlas, lightTextures().z)   // A shadow atlas, compared with a depth.
#define lightLtcTable    prismTexture2D(none, lightTextures().y, lightTextures().w)   // Inverse LTC matrices of Prism.LtcTable.
#define lightShadowDepth(atlas) prismTexture2D(none, atlas, lightTextures().w)   // Depths of a shadow atlas, for the caster search.

const uint  LightDirectional = 0u;
const uint  LightPoint       = 1u;
const uint  LightSpot        = 2u;
const uint  LightTube        = 3u;
const uint  LightRect        = 4u;
const uint  LightDisk        = 5u;
const uint  LightNoShadow    = 0xFFFFFFFFu;
const float LightPi          = 3.14159265358979;

// The header: the first fifteen texels.
vec4  lightViewDepthRow()  { return uintBitsToFloat(lightTexel(0u)); }   // dot(vec4(p, 1), row) is the depth of p in front of the camera.
vec4  lightClusterScale()  { return uintBitsToFloat(lightTexel(1u)); }   // Tiles per pixel in X and Y, then the scale and bias of the slice of a log depth.
uvec4 lightClusterCounts() { return lightTexel(2u); }                    // Tiles across, tiles down, slices, directional lights.
uvec4 lightSections()      { return lightTexel(3u); }                    // First texel of the lights, the shadow views, the clusters, the light indices.
uvec4 lightDirectional(uint slot) { return lightTexel(4u + slot); }      // Light index, first shadow view, cascade count, virtual shadow record (zero for none).
vec4  lightShadowParams()  { return uintBitsToFloat(lightTexel(12u)); }  // One over the atlas size, the atlas size, the filter radius, the widest soft filter, in texels.
vec4  lightMedium()        { return uintBitsToFloat(lightTexel(13u)); }  // Fog density at the base height, base height, height falloff, reach; zero density for none.

// One light: six texels of the light data.
struct SceneLight
{
    vec3  position;         // Center of a point, spot or area light.
    float range;            // Distance where the light ends, zero for none.
    vec3  direction;        // Unit direction the light travels, or that a rect or disk faces.
    uint  kind;             // LightDirectional to LightDisk.
    vec3  intensity;        // Color times intensity: lux, candela, or nits for a rect or disk.
    uint  shadowView;       // First shadow view, LightNoShadow without a shadow.
    float spotScale;        // The spot falloff is clamp(cos * spotScale + spotOffset, 0, 1) squared.
    float spotOffset;
    uint  shadowViewCount;  // Shadow views: one for a spot, one per lit cube face around other local lights, the cascades of a directional light.
    uint  directionalSlot;  // Index of a directional light among the directional lights; for other local lights, shadowFaces.
    uint  shadowFaces;      // Cube faces with a view, a bit each in the order +X, -X, +Y, -Y, +Z, -Z.
    vec3  axisX;            // Unit axis of a tube, width axis of a rectangle.
    float extentX;          // Sphere or disk radius, half tube length, half width, or sine of the sun's angular radius.
    vec3  axisY;            // Unit height axis of a rectangle.
    float extentY;          // Tube radius, half height, disk radius, or cosine of the sun's angular radius.
    bool  twoSided;         // Whether a rect or disk emits from both faces.
};

// Returns the light of index `index`.
SceneLight lightRecord(uint index)
{
    uint  base = lightSections().x + index * 6u;
    uvec4 t0   = lightTexel(base);
    uvec4 t2   = lightTexel(base + 2u);
#ifdef PRISM_POINT_LIGHTS_ONLY
    uvec4 t1   = uvec4(0u, 0u, 0u, LightPoint);
    uvec4 t3   = uvec4(0u);
    uvec4 t4   = uvec4(0u);
    uvec4 t5   = uvec4(0u);
#else
    uvec4 t1   = lightTexel(base + 1u);
    uvec4 t3   = lightTexel(base + 3u);
    uvec4 t4   = lightTexel(base + 4u);
    uvec4 t5   = lightTexel(base + 5u);
#endif
    SceneLight light;
    light.position        = uintBitsToFloat(t0.xyz);
    light.range           = uintBitsToFloat(t0.w);
    light.direction       = uintBitsToFloat(t1.xyz);
    light.kind            = t1.w & 0xFFu;
    light.twoSided        = (t1.w & 0x100u) != 0u;
    light.intensity       = uintBitsToFloat(t2.xyz);
    light.shadowView      = t2.w;
    light.spotScale       = uintBitsToFloat(t3.x);
    light.spotOffset      = uintBitsToFloat(t3.y);
    light.shadowViewCount = t3.z;
    light.directionalSlot = t3.w;
    light.shadowFaces     = t3.w;
    light.axisX           = uintBitsToFloat(t4.xyz);
    light.extentX         = uintBitsToFloat(t4.w);
    light.axisY           = uintBitsToFloat(t5.xyz);
    light.extentY         = uintBitsToFloat(t5.w);
    return light;
}

// Returns the depth of `worldPosition` in front of the camera of the grid.
float lightViewDepth(vec3 worldPosition)
{
    return dot(vec4(worldPosition, 1.0), lightViewDepthRow());
}

// Returns the cluster of a point at `viewDepth` seen at `pixel`, in pixels from the bottom left
// corner of the viewport.
uint lightCluster(vec2 pixel, float viewDepth)
{
    vec4  scale  = lightClusterScale();
    uvec4 counts = lightClusterCounts();
    vec2  tile   = clamp(floor(pixel * scale.xy), vec2(0.0), vec2(counts.xy) - 1.0);
    float slice  = floor(log(max(viewDepth, 1e-6)) * scale.z + scale.w);
    slice = clamp(slice, 0.0, float(counts.z) - 1.0);
    return uint(tile.x) + uint(tile.y) * counts.x + uint(slice) * counts.x * counts.y;
}

// Returns entry `entry` of the light index list.
uint lightClusterLight(uint entry)
{
    uvec4 texel = lightTexel(lightSections().w + entry / 4u);
    uint  word  = entry & 3u;
    return word == 0u ? texel.x : word == 1u ? texel.y : word == 2u ? texel.z : texel.w;
}

// The lights reaching one point: the directional lights, then the lights of its cluster.
struct LightList
{
    uint  directional;      // Directional lights, listed first.
    uint  first;            // First entry of the cluster in the light index list.
    uint  count;            // Entries of the cluster.
    float viewDepth;        // Depth of the point in front of the camera, which selects cascades.
};

// Returns the lights that may reach `worldPosition`, seen at `pixel`.
LightList lightList(vec3 worldPosition, vec2 pixel)
{
    LightList list;
    list.viewDepth   = lightViewDepth(worldPosition);
#ifdef PRISM_POINT_LIGHTS_ONLY
    list.directional = 0u;
#else
    list.directional = lightClusterCounts().w;
#endif
    uint  cluster = lightCluster(pixel, list.viewDepth);
    uvec4 texel   = lightTexel(lightSections().z + cluster / 2u);
    uvec2 range   = (cluster & 1u) == 0u ? texel.xy : texel.zw;
    list.first = range.x;
    list.count = range.y;
    return list;
}

// Returns the number of lights of `list`.
uint lightListCount(LightList list)
{
    return list.directional + list.count;
}

// Returns light `i` of `list`.
SceneLight lightListLight(LightList list, uint i)
{
    if (i < list.directional)
        return lightRecord(lightDirectional(i).x);
    return lightRecord(lightClusterLight(list.first + i - list.directional));
}

// KHR_lights_punctual: the smooth window that brings a light to zero at its range.
float lightRangeWindow(float range, float distance)
{
    if (range <= 0.0)
        return 1.0;
    float ratio = distance / range;
    float ratio2 = ratio * ratio;
    return max(1.0 - ratio2 * ratio2, 0.0);
}

// KHR_lights_punctual: the inverse square law, windowed smoothly to zero at the range.
float lightRangeAttenuation(float range, float distance)
{
    return lightRangeWindow(range, distance) / max(distance * distance, 1e-8);
}

// Returns the spot falloff of `light` toward the point `pointToLight` away from it, one for a
// light that is not a spot.
float lightSpotFalloff(SceneLight light, vec3 pointToLight)
{
    if (light.kind != LightSpot)
        return 1.0;
    float cone = clamp(dot(light.direction, normalize(-pointToLight)) * light.spotScale + light.spotOffset, 0.0, 1.0);
    return cone * cone;
}

// Returns the illuminance of a punctual `light` at the point `pointToLight` away from it.
vec3 lightIntensity(SceneLight light, vec3 pointToLight)
{
    if (light.kind == LightDirectional)
        return light.intensity;
    return lightRangeAttenuation(light.range, length(pointToLight)) * lightSpotFalloff(light, pointToLight) * light.intensity;
}

// Returns the vector from `worldPosition` to `light`.
vec3 lightPointToLight(SceneLight light, vec3 worldPosition)
{
    return light.kind == LightDirectional ? -light.direction : light.position - worldPosition;
}

// Reports whether `light` has a size: a sun with an angular diameter, a sphere, a tube, a
// rectangle or a disk.
bool lightIsSized(SceneLight light)
{
    return light.kind >= LightTube || light.extentX > 0.0;
}

// Returns the luminance of the surface of a sized local light, in nits: a rect or disk emits its
// intensity; a sphere or tube is a Lambertian surface that emits the flux of a point light of
// its intensity, four times the intensity over its area.
vec3 lightLuminance(SceneLight light)
{
    if (light.kind == LightRect || light.kind == LightDisk)
        return light.intensity;
    float r = light.kind == LightTube ? light.extentY : light.extentX;
    float h = light.kind == LightTube ? light.extentX : 0.0;
    return light.intensity / (LightPi * r * (r + h));
}

// Returns the illuminance at normal incidence that a point light at the center of the sized
// local `light` would bring from `pointToLight` away: what a lobe evaluated toward the center
// alone receives.
vec3 lightCenterIntensity(SceneLight light, vec3 pointToLight)
{
    float d2 = max(dot(pointToLight, pointToLight), 1e-8);
    if (light.kind == LightRect || light.kind == LightDisk)
    {
        float facing = dot(light.direction, -pointToLight) * inversesqrt(d2);
        float area   = light.kind == LightRect ? 4.0 * light.extentX * light.extentY : LightPi * light.extentX * light.extentX;
        return light.intensity * area * (light.twoSided ? abs(facing) : max(facing, 0.0)) / d2;
    }

    return light.intensity / d2;
}

// The sun disk -----------------------------------------------------------------------------------

// Returns the direction of the sun disk of angular radius given by its sine and cosine, around
// the unit direction `l`, closest to the unit reflected direction `r`: its representative point.
vec3 lightSunDirection(vec3 l, vec3 r, vec3 normal, float sinRadius, float cosRadius)
{
    float lr = dot(l, r);
    if (lr >= cosRadius)
        return r;
    vec3 tangent = r - lr * l;
    // At the antipode every rim point is equally close. Prefer the lit side.
    if (dot(tangent, tangent) < 1e-12)
    {
        tangent = normal - dot(normal, l) * l;
        if (dot(tangent, tangent) < 1e-12)
            tangent = cross(l, abs(l.z) < 0.9 ? vec3(0, 0, 1) : vec3(0, 1, 0));
    }
    return normalize(l * cosRadius + normalize(tangent) * sinRadius);
}

// Linearly transformed cosines -------------------------------------------------------------------

// Returns the entry of Prism.LtcTable for a view at cosine `nv` and a perceptual `roughness`,
// blended between its four nearest texels.
vec4 lightLtcEntry(float nv, float roughness)
{
    ivec2 size = textureSize(lightLtcTable, 0);
    vec2  last = vec2(size - 1);
    vec2  at   = clamp(vec2(roughness, sqrt(max(1.0 - nv, 0.0))) * last, vec2(0.0), last);
    ivec2 base = min(ivec2(at), size - 2);
    vec2  f    = at - vec2(base);
    vec4  low  = mix(texelFetch(lightLtcTable, base, 0), texelFetch(lightLtcTable, base + ivec2(1, 0), 0), f.x);
    vec4  high = mix(texelFetch(lightLtcTable, base + ivec2(0, 1), 0), texelFetch(lightLtcTable, base + ivec2(1, 1), 0), f.x);
    return mix(low, high, f.y);
}

// Returns the transform from world directions around the unit normal `n`, seen from the unit
// view `v`, into the frame of the cosine of the table entry `entry`.
mat3 lightLtcTransform(vec4 entry, vec3 n, vec3 v)
{
    vec3 t1 = v - n * dot(v, n);
    if (dot(t1, t1) < 1e-10)
        t1 = abs(n.x) < 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
    t1 = normalize(t1 - n * dot(t1, n));
    vec3 t2      = cross(n, t1);
    mat3 inverse = mat3(vec3(entry.x, 0.0, entry.z), vec3(0.0, 1.0, 0.0), vec3(entry.y, 0.0, entry.w));
    return inverse * transpose(mat3(t1, t2, n));
}

// Returns the transform from world directions into the frame of the clamped cosine around the
// unit normal `n`, which integrates a diffuse lobe.
mat3 lightCosineTransform(vec3 n)
{
    vec3 t1 = abs(n.x) < 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
    t1 = normalize(t1 - n * dot(t1, n));
    return transpose(mat3(t1, cross(n, t1), n));
}

// Returns the form factor of a spherical cap of half angle sigma, given by the square of its
// sine, at the cosine `cosOmega` from the normal, clipped by the horizon (Snyder 1996).
float lightSphereFormFactor(float sin2Sigma, float cosOmega)
{
    float sin2   = clamp(sin2Sigma, 0.0, 1.0);
    float cosW   = clamp(cosOmega, -1.0, 1.0);
    float sinS   = sqrt(sin2);
    // Compare in cosine space. Only a disk straddling the horizon needs angles.
    if (cosW <= -sinS)
        return 0.0;
    if (cosW >= sinS)
        return sin2 * cosW;

    // Compute cos²(gamma) directly: 1 - sin²(gamma) loses the small cap of a distant sun.
    float cos2W = cosW * cosW;
    float sin2W = 1.0 - cos2W;
    float cos2G = clamp((sin2 - cos2W) / sin2W, 0.0, sin2);
    float cosG  = sqrt(cos2G);
    float sinG  = sqrt((1.0 - sin2) / sin2W);

    // Circular segment asin(x) - x sqrt(1 - x²), x = cos(gamma). Its leading
    // term is cubic, so subtracting the linear terms can erase sunrise entirely.
    float segment = cosG < 0.125
        ? cosG * cos2G * (2.0 / 3.0 + cos2G * (0.2 + cos2G * (3.0 / 28.0)))
        : asin(cosG) - cosG * sinG;
    float correction = segment + cos2W * cosG * sinG - abs(cosW) * sin2 * asin(min(cosG / sinS, 1.0));
    return sin2 * max(cosW, 0.0) + max(correction, 0.0) / LightPi;
}

// Returns the form factor of a shape of vector form factor `f`, clipped by the horizon of +Z as
// a sphere of the same vector form factor would be.
float lightClippedFormFactor(vec3 f)
{
    float len = length(f);
    return len > 0.0 ? lightSphereFormFactor(len, f.z / len) : 0.0;
}

// Returns the integral over the great arc from `a` to `b`, unit directions, of the vector form
// factor, times two pi.
vec3 lightLtcEdge(vec3 a, vec3 b)
{
    vec3  c = cross(a, b);
    float s = length(c);
    float t = atan(s, dot(a, b));
    return s > 1e-7 ? c * (t / s) : c;
}

// Returns the horizon-clipped form factor of the quadrilateral `p0` to `p3` around the shading
// point, through the transform `m` into the frame of a cosine.
float lightLtcPolygon(mat3 m, vec3 p0, vec3 p1, vec3 p2, vec3 p3)
{
    vec3 q0 = normalize(m * p0);
    vec3 q1 = normalize(m * p1);
    vec3 q2 = normalize(m * p2);
    vec3 q3 = normalize(m * p3);
    vec3 f  = (lightLtcEdge(q0, q1) + lightLtcEdge(q1, q2) + lightLtcEdge(q2, q3) + lightLtcEdge(q3, q0)) / (2.0 * LightPi);

    // The vector points toward the polygon when the point is behind its winding.
    if (dot(cross(p1 - p0, p3 - p0), p0 + p2) < 0.0)
        f = -f;
    return lightClippedFormFactor(f);
}

// Returns the vector form factor of the elliptic cone through the ellipse of center `c` and
// conjugate half axes `a` and `b`: its axis times the form factor around that axis, unclipped.
vec3 lightEllipseFormFactor(vec3 c, vec3 a, vec3 b)
{
    vec3  normal = cross(a, b);
    float area   = length(normal);
    if (area < 1e-12)
        return vec3(0.0);
    normal /= area;
    float distance = dot(c, normal);
    if (distance < 0.0)
    {
        normal   = -normal;
        distance = -distance;
    }

    // Directions through the ellipse make the quadratic form q = g1 g1' + g2 g2' - n n' negative.
    float volume = dot(cross(a, b), normal);
    vec3  dualA  = cross(b, normal) / volume;
    vec3  dualB  = cross(normal, a) / volume;
    vec3  g1     = dualA * distance - normal * dot(c, dualA);
    vec3  g2     = dualB * distance - normal * dot(c, dualB);
    mat3  q      = outerProduct(g1, g1) + outerProduct(g2, g2) - outerProduct(normal, normal);
    float scale  = max(max(max(abs(q[0][0]), abs(q[1][1])), abs(q[2][2])), max(max(abs(q[0][1]), abs(q[0][2])), abs(q[1][2])));
    q /= scale;

    // Eigenvalues of the symmetric form, by the trigonometric solution of its cubic.
    float mean = (q[0][0] + q[1][1] + q[2][2]) / 3.0;
    float off  = q[0][1] * q[0][1] + q[0][2] * q[0][2] + q[1][2] * q[1][2];
    vec3  diag = vec3(q[0][0], q[1][1], q[2][2]) - mean;
    float p    = sqrt((dot(diag, diag) + 2.0 * off) / 6.0);
    if (p < 1e-12)
        return vec3(0.0);
    mat3  shifted = (q - mat3(mean)) / p;
    float phi     = acos(clamp(determinant(shifted) * 0.5, -1.0, 1.0)) / 3.0;
    float high    = mean + 2.0 * p * cos(phi);
    float low     = mean + 2.0 * p * cos(phi + 2.0 * LightPi / 3.0);
    float middle  = 3.0 * mean - high - low;
    if (low >= 0.0 || middle <= 0.0)
        return vec3(0.0);

    // The axis is the eigenvector of the negative eigenvalue: the longest cross product of two
    // rows of the shifted form.
    mat3 r    = q - mat3(low);
    vec3 c01  = cross(r[0], r[1]);
    vec3 c02  = cross(r[0], r[2]);
    vec3 c12  = cross(r[1], r[2]);
    vec3 axis = dot(c01, c01) > dot(c02, c02) ? c01 : c02;
    axis = dot(c12, c12) > dot(axis, axis) ? c12 : axis;
    axis = normalize(axis);
    if (dot(axis, c) < 0.0)
        axis = -axis;

    float t1 = -low / middle;
    float t2 = -low / high;
    return axis * sqrt(t1 * t2 / ((1.0 + t1) * (1.0 + t2)));
}

// Returns the horizon-clipped form factor of the ellipse of center `c` and conjugate half axes
// `a` and `b` around the shading point, through the transform `m` into the frame of a cosine.
float lightLtcEllipse(mat3 m, vec3 c, vec3 a, vec3 b)
{
    return lightClippedFormFactor(lightEllipseFormFactor(m * c, m * a, m * b));
}

// Returns the horizon-clipped form factor of the shape of the sized local `light`, seen from
// `worldPosition` through the transform `m` into the frame of a cosine: the rectangle, the disk,
// the outline of the sphere, or a rectangle facing the point that stands for the tube, as long
// as the tube and its caps and as wide.
float lightShapeFormFactor(SceneLight light, vec3 worldPosition, mat3 m)
{
    vec3 c = light.position - worldPosition;
    if (light.kind == LightRect)
    {
        vec3 x = light.axisX * light.extentX;
        vec3 y = light.axisY * light.extentY;
        return lightLtcPolygon(m, c - x - y, c + x - y, c + x + y, c - x + y);
    }

    if (light.kind == LightDisk)
        return lightLtcEllipse(m, c, light.axisX * light.extentX, light.axisY * light.extentY);

    if (light.kind == LightTube)
    {
        float radius = light.extentY;
        vec3  across = cross(light.axisX, c);
        if (dot(across, across) < 1e-12)
            across = cross(light.axisX, abs(light.axisX.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0));
        vec3 x = light.axisX * (light.extentX + 0.25 * LightPi * radius);
        vec3 y = normalize(across) * radius;
        return lightLtcPolygon(m, c - x - y, c + x - y, c + x + y, c - x + y);
    }

    // The outline of a sphere is the circle where its tangent cone touches it.
    float d2 = max(dot(c, c), 1e-8);
    float s2 = min(light.extentX * light.extentX / d2, 0.9999);
    vec3  w  = c * inversesqrt(d2);
    vec3  t  = normalize(cross(w, abs(w.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0)));
    float r  = light.extentX * sqrt(1.0 - s2);
    return lightLtcEllipse(m, c * (1.0 - s2), t * r, cross(w, t) * r);
}

// Soft shadows -----------------------------------------------------------------------------------

// Returns the radius that stands for the light's surface in a soft shadow, as
// Prism.RenderLight.shadowRadius: meters for a local light, the tangent of the angular radius
// of a sun, zero for a punctual light.
float lightShadowRadius(SceneLight light)
{
    if (light.kind == LightDirectional)
        return light.extentY > 0.0 ? light.extentX / light.extentY : 0.0;
    if (light.kind == LightTube)
        return 0.5 * (light.extentX + light.extentY);
    if (light.kind == LightRect)
        return sqrt(4.0 * light.extentX * light.extentY / LightPi);
    return light.extentX;
}

// Returns the radius in texels of the penumbra a caster at distance `blocker` from the light
// casts on a receiver at distance `receiver`, as Prism.ShadowMaps.penumbraTexels.
float lightPenumbraTexels(float receiver, float blocker, float radius, float texelSize, bool perspective)
{
    float gap = max(receiver - blocker, 0.0);
    if (perspective)
        return radius * gap / (max(blocker, 1e-6) * texelSize * max(receiver, 1e-6));
    return gap * radius / texelSize;
}

// A fixed golden-angle disk in the light's texel space. Neighboring receivers use the same
// footprint orientation, including when a camera move shifts the raster sample on a surface.
const vec2 LightShadowDisk[16] = vec2[16](
    vec2( 0.176777,  0.000000), vec2(-0.225772,  0.206826),
    vec2( 0.034558, -0.393771), vec2( 0.284571,  0.371173),
    vec2(-0.522223, -0.092374), vec2( 0.494695, -0.314685),
    vec2(-0.165466,  0.615525), vec2(-0.315561, -0.607594),
    vec2( 0.684642,  0.250030), vec2(-0.712256,  0.294009),
    vec2( 0.343355, -0.733729), vec2( 0.253730,  0.808932),
    vec2(-0.764746, -0.443186), vec2( 0.897134, -0.197232),
    vec2(-0.547507,  0.778772), vec2(-0.126487, -0.976090));

// Blocked weight of a search whose sixteen taps all lie behind casters, less their rounding.
const float LightUmbra = 15.999;

// Receiver depths in textureGather order, starting at the bottom-left texel.
vec4 lightReceiverDepths(float depth, vec2 slope)
{
    return depth + vec4(slope.y, slope.x + slope.y, slope.x, 0.0);
}

vec4 lightShadowTapWeights(vec2 f)
{
    return vec4((1.0 - f.x) * f.y, f.x * f.y, f.x * (1.0 - f.y), (1.0 - f.x) * (1.0 - f.y));
}

// Reads the depths of the two by two block of an atlas `atlasSize` wide whose first texel is
// `base`, in textureGather order. The coordinates name the corner the four texels share, so the
// fixed-point rounding of the sampler cannot select another block than the one the weights are for.
vec4 lightShadowGather(uint atlas, vec2 base, float atlasSize)
{
    return textureGather(lightShadowDepth(atlas), (base + 1.0) / atlasSize);
}

// Each texel in the bilinear footprint compares against the plane above that texel.
float lightShadowCompare(uint atlas, vec2 uv, vec3 receiver, vec2 slope, float atlasSize)
{
    if (all(equal(slope, vec2(0.0))))
        return textureLod(lightShadowAtlas(atlas), vec3(uv, receiver.z), 0.0);

    vec2 position = uv * atlasSize - 0.5;
    vec2 base = floor(position);
    vec2 f = position - base;
    vec4 depth = lightShadowGather(atlas, base, atlasSize);
    float first = receiver.z + dot(slope, (uv - receiver.xy) * atlasSize - f);
    return dot(step(lightReceiverDepths(first, slope), depth), lightShadowTapWeights(f));
}

// Compares a block of four gathered depths and applies their separable weights.
float lightShadowQuad(uint atlas, vec2 base, float atlasSize, float depth, vec2 slope, vec2 weightX, vec2 weightY)
{
    vec4 depths = lightShadowGather(atlas, base, atlasSize);
    vec4 weights = vec4(weightX.x * weightY.y, weightX.y * weightY.y,
                       weightX.y * weightY.x, weightX.x * weightY.x);
    return dot(step(lightReceiverDepths(depth, slope), depths), weights);
}

// With unit spacing, the nine bilinear comparisons share a four by four footprint.
// Each interior texel has unit weight on its axis. The outer two have fractional weights.
float lightShadowUnitPcf(uint atlas, vec3 receiver, vec2 slope, vec2 size, float magnification)
{
    if (magnification == 1.0)
        return lightShadowCompare(atlas, receiver.xy, receiver, slope, size.y);

    vec2 position = receiver.xy * size.y - 0.5;
    vec2 cell = floor(position);
    vec2 f = position - cell;
    vec2 base = cell - 1.0;
    float firstDepth = receiver.z - dot(slope, 1.0 + f);
    vec2 dxdy = 2.0 * slope;
    vec2 left = vec2(1.0 - f.x, 1.0);
    vec2 right = vec2(1.0, f.x);
    vec2 lower = vec2(1.0 - f.y, 1.0);
    vec2 upper = vec2(1.0, f.y);
    // Fold the center comparison into the same four gathers during the transition.
    // The weights on each axis still sum to three.
    left  = mix(left,  vec2(0.0, 3.0 * (1.0 - f.x)), magnification);
    right = mix(right, vec2(3.0 * f.x, 0.0), magnification);
    lower = mix(lower, vec2(0.0, 3.0 * (1.0 - f.y)), magnification);
    upper = mix(upper, vec2(3.0 * f.y, 0.0), magnification);
    float sum = lightShadowQuad(atlas, base, size.y, firstDepth, slope, left, lower);
    sum += lightShadowQuad(atlas, base + vec2(2.0, 0.0), size.y, firstDepth + dxdy.x, slope, right, lower);
    sum += lightShadowQuad(atlas, base + vec2(0.0, 2.0), size.y, firstDepth + dxdy.y, slope, left, upper);
    sum += lightShadowQuad(atlas, base + 2.0, size.y, firstDepth + dxdy.x + dxdy.y, slope, right, upper);
    return sum / 9.0;
}

// A point or spot shadow compares a single receiver depth. The comparison sampler
// can sum each 2x2 group of the unit PCF kernel by bilinear interpolation.
float lightLocalUnitPcf(uint atlas, vec3 receiver, vec2 size)
{
    vec2 position = receiver.xy * size.y - 0.5;
    vec2 f = fract(position);
    vec2 lowWeight = 2.0 - f;
    vec2 highWeight = 1.0 + f;
    vec2 center = floor(position) + 0.5;
    vec2 low = (center - 1.0 + 1.0 / lowWeight) * size.x;
    vec2 high = (center + 1.0 + f / highWeight) * size.x;
    float lower = lowWeight.x * textureLod(lightShadowAtlas(atlas), vec3(low, receiver.z), 0.0)
                + highWeight.x * textureLod(lightShadowAtlas(atlas), vec3(high.x, low.y, receiver.z), 0.0);
    float upper = lowWeight.x * textureLod(lightShadowAtlas(atlas), vec3(low.x, high.y, receiver.z), 0.0)
                + highWeight.x * textureLod(lightShadowAtlas(atlas), vec3(high, receiver.z), 0.0);
    return (lower * lowWeight.y + upper * highWeight.y) / 9.0;
}

#ifdef PRISM_FILTERED_SHADOWS
// A single filtered sample interpolates coverage, textile color and the depth of the sheet.
vec3 lightFilter(uvec2 entries, vec3 point, vec4 rect)
{
    vec2 uv = (point.xy - rect.xy) / (rect.zw - rect.xy);
    vec4 filterValue = textureLod(prismTexture2D(none, entries.x, entries.y), uv, 0.0);
    float absorption = dot(filterValue.rgb, vec3(1.0 / 3.0));
    // Allow one half-float ulp in the depth comparison on the sheet itself.
    return filterValue.a > (1.0 - point.z) * absorption * 1.002 ? 1.0 - filterValue.rgb : vec3(1.0);
}
#endif

// Returns the change of the depth of an orthographic shadow view, `toView` from the world to its
// atlas of `atlasSize` texels of `texelSize` meters whose depth grows by `depthScale` meters per
// unit, from one texel to the next across the receiver's triangle: the triangle's footprint
// `footprint`, or the plane of `normal` without one. The inverse is limited at grazing incidence,
// where the plane is edge-on.
vec2 lightOrthographicSlope(mat3 toLightSpace, vec3 normal, mat2x3 projected, float texelSize, float atlasSize, float depthScale)
{
    vec3 meters = vec3(vec2(texelSize * atlasSize), depthScale);
    vec3 plane = cross(projected[0] * meters, projected[1] * meters);
    if (dot(plane, plane) <= 0.0)
        plane = (toLightSpace * normal) * meters;
    float inverse = plane.z / max(plane.z * plane.z, max(0.01 * dot(plane, plane), 1e-30));
    return -plane.xy * (texelSize / depthScale) * inverse;
}

// Filter the opaque depth atlas `atlas` for a receiver inside a shadow view. `shadow` holds one over
// the atlas size, the atlas size, the filter radius and the widest soft filter, in texels.
float lightOpaqueVisibility(uint atlas, vec4 shadow, vec3 p, vec4 rect, vec4 params, vec4 toDepth, mat4 toView, vec3 normal,
                            mat2x3 footprint, float lightRadius, bool perspective)
{
    // The overlap only blends visibility. In each map, the taps depend on the receiver's
    // footprint, so sliding a cascade over it does not sweep through intermediate tap radii.
    vec2 taps = vec2(shadow.z);
    float magnification = 0.0;
    vec2 texel  = vec2(shadow.x);
    vec2 low    = rect.xy + texel * 0.5;
    vec2 high   = rect.zw - texel * 0.5;
    vec2 depthSlope = vec2(0.0);
    bool soft = lightRadius > 0.0 && shadow.w > shadow.z;
    if (perspective && (soft || shadow.z > 1.0))
    {
        // Project both tangents with the quotient rule. Their common 1/w
        // cancels in dz/du and dz/dv. A triangle is planar in atlas depth
        // even for a perspective projection, unlike its linear distance.
        vec4 dx = toView * vec4(footprint[0], 0.0);
        vec4 dy = toView * vec4(footprint[1], 0.0);
        vec3 plane = cross(dx.xyz - p * dx.w, dy.xyz - p * dy.w);
        // Limit the correction at grazing incidence to ten texel widths
        // along the light axis, converted back to depth at the receiver.
        float depthPerTexel = params.x * abs(p.z + toDepth.y / toDepth.x);
        float limit = 10.0 * depthPerTexel;
        if (abs(plane.z) > 1e-20)
            depthSlope = clamp(-plane.xy * (shadow.x / plane.z), -limit, limit);
    }
    else if (!perspective)
    {
        // Fit the receiver to its triangle, using the same projected derivatives as the
        // filter. A sloped receiver needs a different comparison depth under each texel.
        mat3 toLightSpace = mat3(toView);
        mat2x3 projected = toLightSpace * footprint;
        depthSlope = lightOrthographicSlope(toLightSpace, normal, projected, params.x, shadow.y, toDepth.x);

        // A screen pixel can cover many shadow texels on a receding surface. Filter the
        // projected pixel footprint instead of point-sampling its fine occlusion pattern.
        vec2 halfPixel = 0.5 * shadow.y * (abs(projected[0].xy) + abs(projected[1].xy));
        // Use the bilinear comparison alone at high magnification. Crossfade over
        // half a texel of projected footprint to keep cascade transitions smooth.
        float span = 2.0 * max(halfPixel.x, halfPixel.y);
        if (shadow.z == 1.0 && span > 0.0)
            magnification = 1.0 - smoothstep(0.125, 0.625, span);
        taps = clamp(halfPixel, vec2(shadow.z), vec2(max(shadow.z, 8.0)));
    }

    float diskWeight = 0.0;
    float diskLit = 0.0;
#ifndef PRISM_PUNCTUAL_ONLY
    if (soft && shadow.w > min(taps.x, taps.y))
    {
        float receiver = perspective ? 1.0 / (toDepth.x * p.z + toDepth.y) : toDepth.x * p.z + toDepth.y;
        float nearest  = perspective ? 1.0 / toDepth.y : toDepth.y;

        // Casters between the light and the point lie where their penumbra would reach it: no
        // farther than the penumbra of a caster at the near plane, nor than the widest filter.
        float search  = clamp(lightPenumbraTexels(receiver, nearest, lightRadius, params.x, perspective), 1.0, shadow.w);
        float casters = 0.0;
        float found   = 0.0;
        vec2 searchStep = texel * search;
        for (int i = 0; i < LightShadowDisk.length(); i++)
        {
            vec2 uv = clamp(p.xy + LightShadowDisk[i] * searchStep, low, high);
            vec2 position = uv * shadow.y - 0.5;
            vec2 base = floor(position);
            vec4 depth = lightShadowGather(atlas, base, shadow.y);
            vec2 f = position - base;
            // Compare each depth before weighting it. Interpolating the actual depths would
            // create an imaginary blocker between a caster edge and the clear value.
            float firstDepth = p.z + dot(depthSlope, (uv - p.xy) * shadow.y - f);
            vec4 weights = lightShadowTapWeights(f) * (1.0 - step(lightReceiverDepths(firstDepth, depthSlope), depth));
            vec4 distances = toDepth.x * depth + toDepth.y;
            if (perspective)
                distances = 1.0 / max(distances, vec4(1e-6));
            casters += dot(distances, weights);
            found += dot(weights, vec4(1.0));
        }

        // A sparse search can miss a nearby edge. Keep the compact PCF
        // footprint until the penumbra grows beyond it, then blend over one
        // texel so a new blocker cannot switch kernels abruptly.
        float blocker = casters / max(found, 1e-6);
        float penumbra = lightPenumbraTexels(receiver, blocker, lightRadius, params.x, perspective);
        vec2 radius = mix(taps, clamp(vec2(penumbra), taps, max(taps, shadow.w)), min(found, 1.0));

        // Casters cover the whole search. A kernel that spans most of it lies in their umbra; a
        // narrower one is still sampled, as it can hold a hole smaller than the spacing of the search.
        if (found >= LightUmbra && min(radius.x, radius.y) >= 0.5 * search && max(radius.x, radius.y) <= search)
            return 0.0;

        vec2 growth = radius - taps;
        diskWeight = smoothstep(0.0, 1.0, max(growth.x, growth.y));
        if (diskWeight > 0.0)
        {
            if (all(equal(radius, vec2(search))))
            {
                // Identical positions and comparison depths: the weighted
                // blocker count already gives the complement of visibility.
                diskLit = clamp(1.0 - found / float(LightShadowDisk.length()), 0.0, 1.0);
            }
            else
            {
                vec2 stepUv = texel * radius;
                for (int i = 0; i < LightShadowDisk.length(); i++)
                {
                    vec2 uv = clamp(p.xy + LightShadowDisk[i] * stepUv, low, high);
                    diskLit += lightShadowCompare(atlas, uv, p, depthSlope, shadow.y);
                }

                diskLit /= float(LightShadowDisk.length());
            }

            if (diskWeight >= 1.0)
                return diskLit;
        }
    }
#endif

    float fixedLit;
    if (all(equal(taps, vec2(1.0))) && all(greaterThanEqual(p.xy - texel, low)) && all(lessThanEqual(p.xy + texel, high)))
    {
        fixedLit = perspective && !soft ? lightLocalUnitPcf(atlas, p, shadow.xy) : lightShadowUnitPcf(atlas, p, depthSlope, shadow.xy, magnification);
    }
    else
    {
        fixedLit = 0.0;
        for (int y = -1; y <= 1; y++)
        {
            for (int x = -1; x <= 1; x++)
            {
                vec2 uv = clamp(p.xy + vec2(x, y) * texel * taps, low, high);
                fixedLit += lightShadowCompare(atlas, uv, p, depthSlope, shadow.y);
            }
        }

        fixedLit /= 9.0;
    }

    return mix(fixedLit, diskLit, diskWeight);
}

// Returns RGB light visibility in shadow view `view` at `worldPosition`, or -1 when the point falls
// outside the view. A punctual light filters over three by three bilinear comparisons. A light
// of shadow radius `lightRadius` casts a contact-hardening shadow: the casters found around the
// point give the width of the penumbra, which the comparisons then cover.
vec3 lightShadowView(uint view, vec3 worldPosition, vec3 normal, mat2x3 footprint, float distanceToLight, float lightRadius,
                      float directionalTexel, bool perspective, out float coverage)
{
    coverage = 0.0;
    uint base   = lightSections().y + view * 8u;
    mat4 toView = mat4(uintBitsToFloat(lightTexel(base)),
                       uintBitsToFloat(lightTexel(base + 1u)),
                       uintBitsToFloat(lightTexel(base + 2u)),
                       uintBitsToFloat(lightTexel(base + 3u)));
    vec4 rect    = uintBitsToFloat(lightTexel(base + 4u));
    vec4 params  = uintBitsToFloat(lightTexel(base + 5u));
    uvec4 depthRecord = lightTexel(base + 6u);
    vec4 toDepth = uintBitsToFloat(depthRecord);

    // A receiver keeps the same world-space offset across a directional light's cascades.
    // A local shadow scales the offset by the texel footprint at the receiver.
    float texelSize   = perspective ? params.x * distanceToLight : directionalTexel;
    vec4  clip        = toView * vec4(worldPosition + normal * texelSize * params.z, 1.0);
    if (clip.w <= 0.0 || clip.z < 0.0 || clip.z > clip.w)
        return vec3(-1.0);

    vec3  p           = clip.xyz / clip.w;
    if (p.x < rect.x || p.y < rect.y || p.x > rect.z || p.y > rect.w)
        return vec3(-1.0);

    coverage = 1.0;
    if (params.w > 0.0)
    {
        vec2 edge = min(p.xy - rect.xy, rect.zw - p.xy);
        float margin = min(edge.x, edge.y);
        float blend = (rect.z - rect.x) * 0.075;
        coverage = smoothstep(params.w, params.w + blend, margin);
        if (coverage <= 0.0)
            return vec3(-1.0);
    }

    float lit = lightOpaqueVisibility(lightTextures().x, lightShadowParams(), p, rect, params, toDepth, toView, normal, footprint, lightRadius, perspective);
#ifdef PRISM_FILTERED_SHADOWS
    if (lit > 0.0 && depthRecord.z != 0u)
    {
        vec3 filtered = lit * lightFilter(depthRecord.zw, p, rect);
        uint second = lightTexel(base + 7u).x;
        if (second != 0u)
            filtered *= lightFilter(uvec2(second, depthRecord.w), p, rect);
        return filtered;
    }
#endif
    return vec3(lit);
}

//@height integral: begin
// Integrate from the lower endpoint so the exponential never grows,
// including for long downward rays crossing the constant layer.
float heightOpticalDepth(vec3 medium, float height, float slope, float distance)
{
    if (medium.z <= 0.0)
        return medium.x * distance;
    float low = height - medium.y + min(slope, 0.0) * distance;
    float rise = abs(slope);
    float lengthBelow = low < 0.0 ? (rise > 0.0 ? min(-low / rise, distance) : distance) : 0.0;
    float lengthAbove = distance - lengthBelow;
    float rate = medium.z * rise;
    float span = rate * lengthAbove;
    float integral = span < 1e-3 ? lengthAbove * (1.0 - 0.5 * span) : (1.0 - exp(-span)) / rate;
    return medium.x * (lengthBelow + exp(-max(low, 0.0) * medium.z) * integral);
}
//@height integral: end

// Returns the transmittance of the volumetric fog's height profile (lightMedium) from
// `worldPosition` toward a directional light along the unit `towardLight`, over the fog's reach:
// constant below the base height, decaying exponentially above it, as the fog's own light
// (renderer/shaders/volumetricfog.comp) finds it.
float lightMediumTransmittance(vec3 worldPosition, vec3 towardLight)
{
    vec4 medium = lightMedium();
    if (medium.x <= 0.0)
        return 1.0;

    return exp(-heightOpticalDepth(medium.xyz, worldPosition.y, towardLight.y, medium.w));
}

// Virtual shadow maps -----------------------------------------------------------------------------
//
//@virtual pages: begin
// The page addressing of the virtual shadow maps, which reads the light data through lightTexel
// alone: the lights below, the marking pass (virtualmark.comp) and the volumetric fog
// (renderer/postprocess/shaders/volumetricfog.comp) share it (Prism.LightGrid.virtualPagesSource).
//
// A directional light with a virtual shadow map (Prism.VirtualShadowMaps) names its record in the
// fourth word of its header texel. The record holds, as texels:
//   +0, +1, +2  the world position dotted with them gives the light-space X and Y in meters, and
//               the depth from zero to one;
//   +3          the camera position and the footprint of a pixel per meter of distance;
//   +4          the exponent of the texel size of level zero, the level count, the pages across
//               the physical pool and its table entry;
//   +5          one over the pool size, the pool size, the filter radius and the widest soft filter
//               within a page, in texels;
//   +6          the scale and bias from a depth to a distance, the normal offset in texels, and the
//               level bias;
//   +7          the widest soft filter in texels of the level of a pixel, zero for hard shadows,
//               the coarser levels a wide penumbra may be filtered from, the share of a level
//               blended with the next one toward its end, and the light's shadow radius;
//   +8          the table entries of the filter pool and of its second layer, zero for none, the
//               sampler they are read with, and the buffer entry of the frame's marks, zero when
//               the frame does not mark;
//   +9 + level  the first page of the level's window across and down, as integers, then the
//               texel of its page table from the record, LightVirtualNone without a page.
// A level of texels 2^(exponent + level) meters wide covers a window of VirtualPagesAcross pages
// around the camera, each page VirtualPageInterior texels drawn into a tile of VirtualPageTexels
// with a border on each side, so that filtering inside the tile reads real depths past the page.
// A page table holds one 16-bit entry per page of the window, two per word, addressed by the page
// coordinates modulo the window: zero, or one plus the physical page. The filter pool has the
// layout of the depth pool at a lower resolution: the same coordinates, from zero to one, address
// the tint of a page and its depths.

const uint  LightVirtualNone      = 0xFFFFFFFFu;
const int   VirtualPagesAcross    = 128;
const float VirtualPageTexels     = 128.0;
const float VirtualPageBorder     = 8.0;
const float VirtualPageInterior   = 112.0;
const float VirtualSoftTexels     = VirtualPageBorder - 2.0;   // Widest soft filter within the border of a page.
const uint  VirtualRecordTexels   = 9u;
const uint  VirtualMarkBits       = 16u * uint(VirtualPagesAcross * VirtualPagesAcross);   // Marks of one light.

// Returns the level of the virtual shadow map of record `record` whose texels are `footprint`
// meters wide, as a real number whose integer part is the level; it may lie outside the levels.
float lightVirtualLevelOf(uint record, float footprint)
{
    float bias = uintBitsToFloat(lightTexel(record + 6u).w);
    return log2(max(footprint, 1e-30)) + bias - float(int(lightTexel(record + 4u).x));
}

// Returns the level of the virtual shadow map of record `record` whose texel matches the footprint
// of a pixel at `worldPosition`, before its window is tested; it may lie outside the levels.
float lightVirtualLevelAt(uint record, vec3 worldPosition)
{
    vec4 eye = uintBitsToFloat(lightTexel(record + 3u));
    // A negative scale is the footprint of every pixel of an orthographic view.
    return lightVirtualLevelOf(record, eye.w < 0.0 ? -eye.w : distance(worldPosition, eye.xyz) * eye.w);
}

int lightVirtualLevel(uint record, vec3 worldPosition)
{
    return int(floor(lightVirtualLevelAt(record, worldPosition)));
}

// Returns the width in meters of a texel of level `level` of record `record`.
float lightVirtualTexel(uint record, int level)
{
    return exp2(float(int(lightTexel(record + 4u).x) + level));
}

// Returns whether the window of level `level` of record `record` holds the light-space point
// `meters`, and its page there.
bool lightVirtualPage(ivec2 origin, float texel, vec2 meters, out ivec2 page)
{
    page = ivec2(floor(meters / (texel * VirtualPageInterior)));
    ivec2 local = page - origin;
    return all(greaterThanEqual(local, ivec2(0))) && all(lessThan(local, ivec2(VirtualPagesAcross)));
}

bool lightVirtualPage(uint record, int level, vec2 meters, out ivec2 page)
{
    uvec4 window = lightTexel(record + VirtualRecordTexels + uint(level));
    return lightVirtualPage(ivec2(window.xy), lightVirtualTexel(record, level), meters, page);
}

// Returns the light-space X and Y of the world point `position`, in meters.
vec2 lightVirtualMeters(uint record, vec4 position)
{
    return vec2(dot(position, uintBitsToFloat(lightTexel(record))), dot(position, uintBitsToFloat(lightTexel(record + 1u))));
}

// Reads the physical page plus one from the supplied level table. A zero entry is undrawn.
uint lightVirtualEntry(uint record, uint table, ivec2 page)
{
    if (table == LightVirtualNone)
        return 0u;

    uint  index = uint(page.x & (VirtualPagesAcross - 1)) + uint(page.y & (VirtualPagesAcross - 1)) * uint(VirtualPagesAcross);
    uvec4 texel = lightTexel(record + table + index / 8u);
    uint  word  = texel[(index / 2u) & 3u];
    return (word >> ((index & 1u) * 16u)) & 0xFFFFu;
}

// A receiver placed on the drawn page of a level: its position in the pool, with its depth, the
// tile of the page in the pool, the transform from the world to the pool, and the texel size.
struct VirtualPlacement
{
    vec3  p;
    vec4  rect;
    mat4  toView;
    float texel;
};

// Places the receiver at `worldPosition`, moved along `normal` by the normal offset of level
// `level`, on the page of that level; returns false when the window does not hold it or its page
// is not drawn.
bool lightVirtualPlace(uint record, int level, vec3 worldPosition, vec3 normal, out VirtualPlacement placed)
{
    uvec4 info   = lightTexel(record + 4u);
    uvec4 window = lightTexel(record + VirtualRecordTexels + uint(level));
    if (window.z == LightVirtualNone)
        return false;

    vec4  axisX  = uintBitsToFloat(lightTexel(record));
    vec4  axisY  = uintBitsToFloat(lightTexel(record + 1u));
    float texel  = exp2(float(int(info.x) + level));
    vec4  receiver = vec4(worldPosition + normal * texel * uintBitsToFloat(lightTexel(record + 6u).z), 1.0);
    vec2  meters   = vec2(dot(receiver, axisX), dot(receiver, axisY));
    ivec2 page;
    if (!lightVirtualPage(ivec2(window.xy), texel, meters, page))
        return false;

    uint entry = lightVirtualEntry(record, window.z, page);
    if (entry == 0u)
        return false;

    vec4 pool = uintBitsToFloat(lightTexel(record + 5u));
    vec4 axisZ = uintBitsToFloat(lightTexel(record + 2u));
    uint  physical = entry - 1u;
    vec2  tile     = vec2(float(physical % info.z), float(physical / info.z)) * VirtualPageTexels;
    vec2  inside   = (meters - vec2(page) * texel * VirtualPageInterior) / texel + VirtualPageBorder;
    float scale    = 1.0 / (texel * pool.y);
    placed.p      = vec3((tile + inside) * pool.x, dot(receiver, axisZ));
    placed.rect   = vec4(tile * pool.x, (tile + VirtualPageTexels) * pool.x);
    placed.toView = transpose(mat4(axisX * scale, axisY * scale, axisZ, vec4(0.0, 0.0, 0.0, 1.0)));
    placed.texel  = texel;
    return true;
}

// Returns the share of the light of record `record` that reaches the world point `position`,
// from a bilinear comparison of the depths of the first drawn page from level `continuous` on,
// read with the sampler of entry `samplerEntry`, and whether a drawn page held the point: the
// shadow of a point of a medium, which has no surface to filter over.
float lightVirtualPointVisibility(uint record, vec3 position, float continuous, uint samplerEntry, out bool found)
{
    found = false;
    int levels = int(lightTexel(record + 4u).y);
    for (int level = max(int(floor(continuous)), 0); level < levels; level++)
    {
        VirtualPlacement placed;
        if (!lightVirtualPlace(record, level, position, vec3(0.0), placed))
            continue;

        found = true;
        vec4 pool    = uintBitsToFloat(lightTexel(record + 5u));
        vec2 f       = fract(placed.p.xy * pool.y - 0.5);
        vec4 depths  = textureGather(prismTexture2D(none, lightTexel(record + 4u).w, samplerEntry), placed.p.xy);
        vec4 weights = vec4((1.0 - f.x) * f.y, f.x * f.y, f.x * (1.0 - f.y), (1.0 - f.x) * (1.0 - f.y));
        return dot(step(vec4(placed.p.z - 1e-4), depths), weights);
    }

    return 1.0;
}

#ifdef PRISM_VIRTUAL_MARKS
// The marks of a frame: bits, one per page of every window, in the order of the lights, the
// levels, then the rows and columns of the window taken modulo its size, as the page tables
// address them. The frames after read them back and draw the pages they ask for.
PRISM_BUFFER(VirtualMarks) { uint words[]; } PRISM_BUFFER_INSTANCE(virtualMarks);

// Marks page `page` of level `level` of the light whose marks start at bit `first` of the marks
// of buffer entry `marks`.
void virtualMark(uint marks, uint first, int level, ivec2 page)
{
    uint index = first + uint(level) * uint(VirtualPagesAcross * VirtualPagesAcross) +
                 uint(page.y & (VirtualPagesAcross - 1)) * uint(VirtualPagesAcross) + uint(page.x & (VirtualPagesAcross - 1));
    // Neighboring surfaces mark the same few pages: reading the word first leaves the atomic to the
    // first of them, where an atomic from every pixel queues on the same words.
    uint bit = 1u << (index & 31u);
    if ((prismBuffer(virtualMarks, marks).words[index >> 5u] & bit) == 0u)
        atomicOr(prismBuffer(virtualMarks, marks).words[index >> 5u], bit);
}

// Intersect the receiver guard with the level window and mark each page only once.
void virtualMarkAround(uint marks, uint first, uint record, int level, vec2 meters)
{
    float radius = max(2.0, abs(uintBitsToFloat(lightTexel(record + 6u).z)));
    float texel = lightVirtualTexel(record, level);
    float guard = radius * texel;
    ivec2 origin = ivec2(lightTexel(record + VirtualRecordTexels + uint(level)).xy);
    float pitch = texel * VirtualPageInterior;
    ivec2 lo = max(origin, ivec2(floor((meters - guard) / pitch)));
    ivec2 hi = min(origin + VirtualPagesAcross - 1, ivec2(floor((meters + guard) / pitch)));
    for (int y = lo.y; y <= hi.y; ++y)
        for (int x = lo.x; x <= hi.x; ++x)
            virtualMark(marks, first, level, ivec2(x, y));
}

// Marks the pages a surface at the world point `position` samples from the light of slot `slot`
// and record `record`. The level whose texels match the surface's footprint at level `continuous`,
// or the first coarser one whose window holds it, marks the pages within the receiver guard.
// Toward the end of the footprint's level,
// where the shading blends with the next level, the next level marks its pages too, and so do the
// coarser levels a sized light filters its wide penumbrae from. The page of the same point two
// levels coarser is marked too: a frame that reaches a page before it is drawn falls back to it.
void virtualMarkSurface(uint marks, uint slot, uint record, vec4 position, float continuous)
{
    uint  first      = slot * VirtualMarkBits;
    int   levels     = int(lightTexel(record + 4u).y);
    vec4  soft       = uintBitsToFloat(lightTexel(record + 7u));
    vec2  meters     = lightVirtualMeters(record, position);
    int   pixelLevel = int(floor(continuous));
    int   wide       = soft.w > 0.0 && soft.x > VirtualSoftTexels ? int(soft.y) : 0;
    for (int level = max(pixelLevel, 0); level < levels; level++)
    {
        ivec2 page;
        if (!lightVirtualPage(record, level, meters, page))
            continue;

        virtualMarkAround(marks, first, record, level, meters);
        bool blends = level == pixelLevel && soft.z > 0.0 && continuous - float(level) > 1.0 - soft.z;
        for (int coarser = level + 1; coarser <= level + wide + (blends ? 1 : 0) && coarser < levels; coarser++)
            virtualMarkAround(marks, first, record, coarser, meters);

        ivec2 coarse;
        if (level + 2 < levels && lightVirtualPage(record, level + 2, meters, coarse))
            virtualMark(marks, first, level + 2, coarse);
        break;
    }
}

// Marks the pages lightVirtualPointVisibility reads at the world point `position` from level
// `continuous` on, for the light of slot `slot` and record `record`, and the page two levels
// coarser.
void virtualMarkPoint(uint marks, uint slot, uint record, vec4 position, float continuous)
{
    uint first  = slot * VirtualMarkBits;
    int  levels = int(lightTexel(record + 4u).y);
    vec2 meters = lightVirtualMeters(record, position);
    for (int level = max(int(floor(continuous)), 0); level < levels; level++)
    {
        ivec2 page;
        if (!lightVirtualPage(record, level, meters, page))
            continue;

        virtualMark(marks, first, level, page);
        if (level + 2 < levels && lightVirtualPage(record, level + 2, meters, page))
            virtualMark(marks, first, level + 2, page);
        break;
    }
}
#endif
//@virtual pages: end

// Returns the mean distance in meters between the receiver `placed` and the casters within
// `search` texels of it, zero without a caster there, and in `umbra` whether they cover it all.
float lightVirtualGap(uint record, VirtualPlacement placed, vec3 normal, mat2x3 footprint, float search, out bool umbra)
{
    uint  atlas  = lightTexel(record + 4u).w;
    vec4  pool   = uintBitsToFloat(lightTexel(record + 5u));
    vec4  depths = uintBitsToFloat(lightTexel(record + 6u));
    mat3 toLightSpace = mat3(placed.toView);
    vec2  slope  = lightOrthographicSlope(toLightSpace, normal, toLightSpace * footprint, placed.texel, pool.y, depths.x);
    vec2  texel  = vec2(pool.x);
    vec2  low    = placed.rect.xy + texel * 0.5;
    vec2  high   = placed.rect.zw - texel * 0.5;
    float casters = 0.0;
    float found   = 0.0;
    for (int i = 0; i < LightShadowDisk.length(); i++)
    {
        vec2  uv      = clamp(placed.p.xy + LightShadowDisk[i] * texel * search, low, high);
        vec2  position = uv * pool.y - 0.5;
        vec2  base     = floor(position);
        vec4  depth    = lightShadowGather(atlas, base, pool.y);
        vec2  f        = position - base;
        float first   = placed.p.z + dot(slope, (uv - placed.p.xy) * pool.y - f);
        vec4  weights = lightShadowTapWeights(f) * (1.0 - step(lightReceiverDepths(first, slope), depth));
        casters += dot(depths.x * depth + depths.y, weights);
        found   += dot(weights, vec4(1.0));
    }

    umbra = found >= LightUmbra;
    if (found <= 0.0)
        return 0.0;
    return max(depths.x * placed.p.z + depths.y - casters / found, 0.0);
}

// Returns the light visibility at `worldPosition` through level `level` of the virtual shadow
// map of record `record` alone, and whether its page was drawn. The penumbra of a sized light
// that spans more texels than the border of a page holds is filtered from a coarser level, where
// it spans fewer: the casters found around the point on the coarsest level it may take give its
// width.
vec3 lightVirtualLevelVisibility(uint record, int level, vec3 worldPosition, vec3 normal, mat2x3 footprint, float lightRadius, out bool found)
{
    VirtualPlacement placed;
    found = lightVirtualPlace(record, level, worldPosition, normal, placed);
    if (!found)
        return vec3(1.0);

    vec4  soft   = uintBitsToFloat(lightTexel(record + 7u));
    float widest = soft.x;
    if (lightRadius > 0.0 && widest > VirtualSoftTexels && soft.y > 0.0)
    {
        int coarse = min(level + int(soft.y), int(lightTexel(record + 4u).y) - 1);
        VirtualPlacement wide;
        if (coarse > level && lightVirtualPlace(record, coarse, worldPosition, normal, wide))
        {
            bool  umbra;
            float texels = lightVirtualGap(record, wide, normal, footprint, VirtualSoftTexels, umbra) * lightRadius / placed.texel;

            // Casters cover the search and their penumbra spans most of it: the kernel would lie in
            // their umbra. Without a caster, or with a penumbra narrower than the fixed kernel, that
            // kernel alone filters the point, and a second search would find nothing more.
            if (umbra && texels * placed.texel >= 0.5 * VirtualSoftTexels * wide.texel)
                return vec3(0.0);
            if (texels <= 0.5)
                lightRadius = 0.0;

            int   shift  = clamp(int(ceil(log2(max(texels / VirtualSoftTexels, 1.0)))), 0, coarse - level);
            VirtualPlacement shifted;
            if (shift > 0 && lightVirtualPlace(record, level + shift, worldPosition, normal, shifted))
            {
                placed = shifted;
                widest /= exp2(float(shift));
            }
        }
    }

    uint  atlas  = lightTexel(record + 4u).w;
    vec4  pool   = uintBitsToFloat(lightTexel(record + 5u));
    vec4  depths = uintBitsToFloat(lightTexel(record + 6u));
    pool.w = min(widest, VirtualSoftTexels);
    float lit = lightOpaqueVisibility(atlas, pool, placed.p, placed.rect, vec4(placed.texel, 0.0, depths.z, 0.0), vec4(depths.xy, 0.0, 0.0),
                                      placed.toView, normal, footprint, lightRadius, false);
#ifdef PRISM_FILTERED_SHADOWS
    // The light-filtering casters of the page tint what passes them, from the filter pool, whose
    // coordinates are those of the depth pool.
    uvec4 filters = lightTexel(record + 8u);
    if (lit > 0.0 && filters.x != 0u)
    {
        vec3 filtered = lit * lightFilter(filters.xz, placed.p, vec4(0.0, 0.0, 1.0, 1.0));
        if (filters.y != 0u)
            filtered *= lightFilter(filters.yz, placed.p, vec4(0.0, 0.0, 1.0, 1.0));
        return filtered;
    }
#endif
    return vec3(lit);
}

// Returns the light visibility at `worldPosition` through the virtual shadow map of record
// `record`, and whether a drawn page held the point: from the level of the pixel's footprint, a
// level whose page was not drawn yet falls back to the coarser levels. Toward the end of the
// footprint's level, the visibility blends with that of the next level, so that the pixels
// where the footprint reaches it show no seam.
vec3 lightVirtualVisibility(uint record, vec3 worldPosition, vec3 normal, mat2x3 footprint, float lightRadius, out bool found)
{
    found = false;
    int   levels     = int(lightTexel(record + 4u).y);
    float blend      = uintBitsToFloat(lightTexel(record + 7u).z);
    float continuous = lightVirtualLevelAt(record, worldPosition);
    int   pixelLevel = int(floor(continuous));
    for (int level = max(pixelLevel, 0); level < levels; level++)
    {
        vec3 lit = lightVirtualLevelVisibility(record, level, worldPosition, normal, footprint, lightRadius, found);
        if (!found)
            continue;

        float toward = (continuous - float(level) - 1.0 + blend) / max(blend, 1e-6);
        if (level == pixelLevel && blend > 0.0 && toward > 0.0 && level + 1 < levels)
        {
            bool next;
            vec3 coarser = lightVirtualLevelVisibility(record, level + 1, worldPosition, normal, footprint, lightRadius, next);
            if (next)
                lit = mix(lit, coarser, min(toward, 1.0));
        }

        return lit;
    }

    return vec3(1.0);
}

// Returns the fraction of `light` that reaches `worldPosition` past the shadow casters, one
// without a shadow. Directional shadows select the finest usable window in light space.
vec3 lightCasterVisibility(bool directional, SceneLight light, vec3 worldPosition, vec3 normal, mat2x3 footprint, float viewDepth)
{
    // A directional light with a virtual shadow map reads its drawn pages first, and the cascades
    // where no page holds the point.
    if (directional)
    {
        uint record = lightDirectional(light.directionalSlot).w;
        if (record != 0u)
        {
#ifdef PRISM_SURFACE_MARKS
            // A surface that no depth marks, such as a transparent one, marks the pages it reads.
            uint marks = lightTexel(record + 8u).w;
            if (marks != 0u)
                virtualMarkSurface(marks, light.directionalSlot, record, vec4(worldPosition, 1.0), lightVirtualLevelAt(record, worldPosition));
#endif
            bool found;
            vec3 lit = lightVirtualVisibility(record, worldPosition, normal, footprint, lightShadowRadius(light), found);
            if (found)
                return lit;
        }
    }

    if (light.shadowView == LightNoShadow)
        return vec3(1.0);

    float radius = lightShadowRadius(light);
    if (directional)
    {
        vec4 splits = uintBitsToFloat(lightTexel(8u + light.directionalSlot));
        if (viewDepth > splits[light.shadowViewCount - 1u])
            return vec3(1.0);
        uint first = lightSections().y + light.shadowView * 8u;
        float directionalTexel = uintBitsToFloat(lightTexel(first + 5u).x);
        vec3 visibility = vec3(0.0);
        float remaining = 1.0;
        for (uint cascade = 0u; cascade < light.shadowViewCount && remaining > 0.0; cascade++)
        {
            uint view = light.shadowView + cascade;
            float coverage;
            vec3 lit = lightShadowView(view, worldPosition, normal, footprint, 1.0, radius, directionalTexel, false, coverage);
            if (lit.x < 0.0)
                continue;

            visibility += remaining * coverage * lit;
            remaining *= 1.0 - coverage;
        }

        return visibility + remaining;
    }

    vec3  fromLight = worldPosition - light.position;
    float distance  = length(fromLight);
    uint  view      = light.shadowView;
    if (light.kind != LightSpot)
    {
        // The cube face of the major axis, in the order +X, -X, +Y, -Y, +Z, -Z. A one-sided light
        // has no view on the faces wholly behind it, where it lights nothing.
        vec3 a = abs(fromLight);
        uint face;
        if (a.x >= a.y && a.x >= a.z)
            face = fromLight.x > 0.0 ? 0u : 1u;
        else if (a.y >= a.z)
            face = fromLight.y > 0.0 ? 2u : 3u;
        else
            face = fromLight.z > 0.0 ? 4u : 5u;
        if ((light.shadowFaces & (1u << face)) == 0u)
            return vec3(1.0);
        view += uint(bitCount(light.shadowFaces & ((1u << face) - 1u)));
    }

    float coverage;
    vec3 lit = lightShadowView(view, worldPosition, normal, footprint, distance, radius, 0.0, true, coverage);
    return lit.x < 0.0 ? vec3(1.0) : lit;
}

// Returns the fraction of `light` that reaches `worldPosition` past the shadow casters, one
// without a shadow, and for a directional light past the fog's height profile. Directional
// shadows select the finest usable window in light space.
vec3 lightVisibility(bool directional, SceneLight light, vec3 worldPosition, vec3 normal, mat2x3 footprint, float viewDepth)
{
    float medium = directional ? lightMediumTransmittance(worldPosition, -light.direction) : 1.0;
#ifdef PRISM_NO_SHADOW_MAPS
    return vec3(medium);
#else
    return lightCasterVisibility(directional, light, worldPosition, normal, footprint, viewDepth) * medium;
#endif
}

vec3 lightVisibility(SceneLight light, vec3 worldPosition, vec3 normal, mat2x3 footprint, float viewDepth)
{
    return lightVisibility(light.kind == LightDirectional, light, worldPosition, normal, footprint, viewDepth);
}

float lightShadow(SceneLight light, vec3 worldPosition, vec3 normal, mat2x3 footprint, float viewDepth)
{
    return lightVisibility(light, worldPosition, normal, footprint, viewDepth).r;
}

float lightShadow(SceneLight light, vec3 worldPosition, vec3 normal, float viewDepth, vec2 pixel)
{
    return lightShadow(light, worldPosition, normal, mat2x3(0.0), viewDepth);
}

#endif
