// Declarations shared by the screen-space lighting passes (std.prism.023): the view they work in,
// the decoding of the G-buffer, position reconstruction, noise, the sampling of reflection and
// diffuse rays, and the hierarchical depth tracer. Inserted after the Prism prelude, before the
// pass's own source.
//
// Conventions. A texel `p` of a full-resolution image has the coordinates `uv = (p + 0.5) / size`,
// and `ndc.xy = uv * 2 - 1`: row zero is clip y -1, as the device rasterizes. A stored depth `d`
// runs from 0 at the near plane to 1 at the far plane, `ndc.z = d * 2 - 1`. View space looks down
// -Z; a linear depth is the positive distance along the view axis. Normals of the G-buffer are in
// world space.

const float Pi = 3.14159265358979;

// The frame as the screen-space passes see it, one record of the view buffer per frame in flight,
// in std430 layout. Matrices hold the row-vector transforms of Prism, which GLSL multiplies as
// `matrix * vector`.
struct ScreenView
{
    mat4  viewProjection;            // World to clip, jittered as this frame draws.
    mat4  inverseViewProjection;     // Clip to world, of the jittered transform.
    mat4  view;                      // World to view.
    mat4  inverseView;               // View to world.
    mat4  previousViewProjection;    // World to clip of the previous frame, without jitter.
    vec4  projection;                // Scales of view X and Y to clip, then the depth terms m22 and m32.
    vec4  viewport;                  // Width and height of the full-resolution images, then their inverses.
    vec4  jitter;                    // Offset of this frame's projection in clip units, then the previous one's.
    vec4  camera;                    // World position of the camera, then the frame index.
    vec4  exposure;                  // Exposure of this frame, of the previous one, their ratio and the previous clear depth.
    uvec4 samplers;                  // Nearest and linear clamped samplers, in the sampler table.
    vec4  lens;                      // Near plane and depth range of an orthographic view, then those of the previous one; zero ranges in perspective.
};

PRISM_BUFFER(ScreenViews) { ScreenView record; } PRISM_BUFFER_INSTANCE(prismScreenViews);

#define SCREEN_VIEW(index) prismBuffer(prismScreenViews, index).record

// Storage images of the table, by format: the screen-space passes write their results as storage
// textures, which needs a device with storage textures.
PRISM_IMAGE(rgba16f, image2D, prismImagesRgba16f);
PRISM_IMAGE(rgba32f, image2D, prismImagesRgba32f);
PRISM_IMAGE(rg32f, image2D, prismImagesRg32f);
PRISM_IMAGE(r32f, image2D, prismImagesR32f);

#define IMAGE_RGBA16F(index) prismImage(prismImagesRgba16f, index)
#define IMAGE_RGBA32F(index) prismImage(prismImagesRgba32f, index)
#define IMAGE_RG32F(index) prismImage(prismImagesRg32f, index)
#define IMAGE_R32F(index) prismImage(prismImagesR32f, index)

// Reads texel `p` of level `level` of a 2D texture of the table.
vec4 fetchTexel(uint textureIndex, ivec2 p, int level)
{
    return texelFetch(prismTextures2D[nonuniformEXT(textureIndex)], p, level);
}

// Samples a 2D texture of the table with a sampler of the table at level `lod`.
vec4 sampleTexture(uint textureIndex, uint samplerIndex, vec2 uv, float lod)
{
    return textureLod(prismTexture2D(none, textureIndex, samplerIndex), uv, lod);
}

// Maximum change after a Reinhard curve, evaluated as a single fraction.
// Coverage catches dark transparent draws over an unlit background.
float transparencyChange(vec4 color, vec4 opaque)
{
    vec3 delta = abs(color.rgb - opaque.rgb) / ((1.0 + color.rgb) * (1.0 + opaque.rgb));
    return max(max(delta.r, delta.g), max(delta.b, abs(color.a - opaque.a)));
}

vec4 toYCoCg(vec4 c)
{
    return vec4(0.25 * c.r + 0.5 * c.g + 0.25 * c.b, 0.5 * c.r - 0.5 * c.b, -0.25 * c.r + 0.5 * c.g - 0.25 * c.b, c.a);
}

vec4 fromYCoCg(vec4 c)
{
    return vec4(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z, c.a);
}

// Only borrow motion from foreground. Test ties in raster order so the
// silhouette follows the same surface when several depths match.
void considerDepth(float d, ivec2 q, inout float nearest, inout ivec2 closest)
{
    if (d < nearest)
    {
        nearest = d;
        closest = q;
    }
}

// Four overlapping gathers cover all eight neighbors of a sky texel.
// Gather components are bottom left, bottom right, top right, top left.
// The sampler clamps the depth reads. Clamp the winning motion address too.
void nearestForeground(ScreenView view, uint depthTexture, ivec2 center, inout float nearest, inout ivec2 closest)
{
    vec2 uv0 = vec2(center) * view.viewport.zw;
    vec2 uv1 = vec2(center + 1) * view.viewport.zw;
    vec4 a = textureGather(prismTexture2D(d0, depthTexture, view.samplers.x), uv0);
    vec4 b = textureGather(prismTexture2D(d1, depthTexture, view.samplers.x), vec2(uv1.x, uv0.y));
    vec4 c = textureGather(prismTexture2D(d2, depthTexture, view.samplers.x), vec2(uv0.x, uv1.y));
    vec4 d = textureGather(prismTexture2D(d3, depthTexture, view.samplers.x), uv1);
    considerDepth(a.w, center + ivec2(-1, -1), nearest, closest);
    considerDepth(a.z, center + ivec2( 0, -1), nearest, closest);
    considerDepth(b.z, center + ivec2( 1, -1), nearest, closest);
    considerDepth(a.x, center + ivec2(-1,  0), nearest, closest);
    considerDepth(b.y, center + ivec2( 1,  0), nearest, closest);
    considerDepth(c.x, center + ivec2(-1,  1), nearest, closest);
    considerDepth(c.y, center + ivec2( 0,  1), nearest, closest);
    considerDepth(d.y, center + ivec2( 1,  1), nearest, closest);
    closest = clamp(closest, ivec2(0), ivec2(view.viewport.xy) - 1);
}

// A slope of 0.5 gives Catmull-Rom. Sample the history at `uv` with five bilinear taps (Jimenez 2016):
// the corners of the four by four footprint, whose weights are smallest, are left out.
vec4 sampleCubicHistory(uint historyIndex, uint linear, vec2 uv, vec2 size, float slope)
{
    vec2 position = uv * size;
    vec2 center   = floor(position - 0.5) + 0.5;
    vec2 f        = position - center;
    vec2 outer    = slope * f * (f - 1.0);
    vec2 w0       = outer * (1.0 - f);
    vec2 w2       = f * (slope + f * (3.0 - 2.0 * slope + (slope - 2.0) * f));
    vec2 w3       = outer * f;
    vec2 w12      = 1.0 - outer;
    vec2 t0       = (center - 1.0) / size;
    vec2 t3       = (center + 2.0) / size;
    vec2 t12      = (center + w2 / w12) / size;

    vec4  result = sampleTexture(historyIndex, linear, vec2(t12.x, t0.y), 0.0) * (w12.x * w0.y);
    result      += sampleTexture(historyIndex, linear, vec2(t0.x, t12.y), 0.0) * (w0.x * w12.y);
    vec4 core    = sampleTexture(historyIndex, linear, t12, 0.0);
    result      += core * (w12.x * w12.y);
    result      += sampleTexture(historyIndex, linear, vec2(t3.x, t12.y), 0.0) * (w3.x * w12.y);
    result      += sampleTexture(historyIndex, linear, vec2(t12.x, t3.y), 0.0) * (w12.x * w3.y);
    // Only the four omitted corners are missing from the unit sum.
    result /= 1.0 - outer.x * outer.y;
    // Negative lobes beside a bright gap in a canopy can drive the
    // next leaf to black. Limit that undershoot using the central tap.
    result.rgb = max(result.rgb, 0.65 * core.rgb);
    return result;
}

vec4 sampleCatmullRom(uint historyIndex, uint linear, vec2 uv, vec2 size)
{
    return sampleCubicHistory(historyIndex, linear, uv, size, 0.5);
}

// Returns the size of level `level` of a 2D texture of the table.
ivec2 textureExtent(uint textureIndex, int level)
{
    return textureSize(prismTextures2D[nonuniformEXT(textureIndex)], level);
}

// Returns the texture coordinates of the center of texel `p` of an image of `size` texels.
vec2 texelCenter(ivec2 p, vec2 size)
{
    return (vec2(p) + 0.5) / size;
}

// Reports whether this frame's projection keeps sizes at every depth.
bool isOrthographic(ScreenView view)
{
    return view.lens.y != 0.0;
}

// Returns how many times wider the view is at view depth `depth` than at depth one.
float viewSpread(ScreenView view, float depth)
{
    return isOrthographic(view) ? 1.0 : depth;
}

// Returns the length that tolerances at view depth `depth` are shares of: the depth, or in an
// orthographic view, whose image does not depend on how far the camera stands, its height.
float viewReach(ScreenView view, float depth)
{
    return isOrthographic(view) ? 2.0 / abs(view.projection.y) : depth;
}

// Returns a vector from world point `position` toward the camera, of any length.
vec3 towardCamera(ScreenView view, vec3 position)
{
    return isOrthographic(view) ? view.inverseView[2].xyz : view.camera.xyz - position;
}

// Returns the distance the view ray through world point `position` covers for each unit of the
// view depth `depth` of the point.
float viewStretch(ScreenView view, vec3 position, float depth)
{
    return isOrthographic(view) ? 1.0 : length(view.camera.xyz - position) / depth;
}

// Returns the positive view depth of a stored depth `d`.
float linearDepth(ScreenView view, float d)
{
    if (isOrthographic(view))
        return view.lens.x + d * view.lens.y;
    return view.projection.w / (d * 2.0 - 1.0 + view.projection.z);
}

// Returns the view-space position seen at texture coordinates `uv` with stored depth `d`.
vec3 viewPosition(ScreenView view, vec2 uv, float d)
{
    float depth = linearDepth(view, d);
    vec2  ndc   = uv * 2.0 - 1.0 - view.jitter.xy;
    return vec3(ndc * viewSpread(view, depth) / view.projection.xy, -depth);
}

// Returns the world position seen at texture coordinates `uv` with stored depth `d`.
vec3 worldPosition(ScreenView view, vec2 uv, float d)
{
    vec4 world = view.inverseViewProjection * vec4(uv * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);
    return world.xyz / world.w;
}

// Returns texture coordinates and stored depth of world point `world`, as this frame projects it.
vec3 projectWorld(ScreenView view, vec3 world)
{
    vec4 clip = view.viewProjection * vec4(world, 1.0);
    vec3 ndc  = clip.xyz / clip.w;
    return vec3(ndc.xy * 0.5 + 0.5, ndc.z * 0.5 + 0.5);
}

// Returns the texture coordinates of world point `world` in the previous frame.
vec2 previousCoordinates(ScreenView view, vec3 world)
{
    vec4 clip = view.previousViewProjection * vec4(world, 1.0);
    return clip.xy / clip.w * 0.5 + 0.5;
}

// Returns the texture coordinates, without jitter, at which the previous frame saw the background
// seen at texture coordinates `uv` of this frame's jittered raster: the direction of the view ray,
// built from the projection and turned by the camera, as at infinity. A point on the far plane,
// rebuilt through the inverse of the jittered transform, would carry its rounding into a motion
// of a still view. The parallel rays of an orthographic view all see the same background, which
// no motion displaces.
vec2 previousBackgroundCoordinates(ScreenView view, vec2 uv)
{
    if (view.lens.y != 0.0 || view.lens.w != 0.0)
        return uv - view.jitter.xy * 0.5;

    vec2 ndc       = uv * 2.0 - 1.0 - view.jitter.xy;
    vec3 direction = mat3(view.inverseView) * vec3(ndc / view.projection.xy, -1.0);
    vec4 clip      = view.previousViewProjection * vec4(direction, 0.0);
    return clip.xy / clip.w * 0.5 + 0.5;
}

// Returns the positive view depth of clip position `clip` of the previous frame.
float previousClipDepth(ScreenView view, vec4 clip)
{
    return view.lens.w == 0.0 ? clip.w : view.lens.z + (clip.z * 0.5 + 0.5) * view.lens.w;
}

// Returns the positive view depth world point `world` had in the previous frame, for a static point.
float previousDepth(ScreenView view, vec3 world)
{
    return previousClipDepth(view, view.previousViewProjection * vec4(world, 1.0));
}

// Finds where the previous frame saw the static points along the view ray of texture coordinates
// `uv` of this frame's jittered raster: one that had the depth `d` then lay at
// `base + baseline * previousParallax(view, d)`, without jitter.
void previousRay(ScreenView view, vec2 uv, out vec2 base, out vec2 baseline)
{
    if (!isOrthographic(view))
    {
        base = previousBackgroundCoordinates(view, uv);
        vec4 eye = view.previousViewProjection * vec4(view.camera.xyz, 1.0);
        baseline = 0.5 * eye.xy - (base - 0.5) * eye.w;
        return;
    }

    vec2 ndc   = uv * 2.0 - 1.0 - view.jitter.xy;
    vec4 start = view.previousViewProjection * (view.inverseView * vec4(ndc / view.projection.xy, 0.0, 1.0));
    vec4 along = view.previousViewProjection * vec4(-view.inverseView[2].xyz, 0.0);
    float rate = along.z * 0.5 * view.lens.w;
    baseline   = rate > 0.0 ? 0.5 * along.xy / rate : vec2(0.0);
    base       = start.xy / start.w * 0.5 + 0.5 - baseline * previousClipDepth(view, start);
}

float previousParallax(ScreenView view, float depth)
{
    return isOrthographic(view) ? depth : 1.0 / depth;
}

// Reports whether the camera is where the previous frame had it, whatever it turned.
bool isEyeStill(ScreenView view)
{
    vec4 eye = view.previousViewProjection * vec4(view.camera.xyz, 1.0);
    if (!isOrthographic(view))
        return max(max(abs(eye.x), abs(eye.y)), abs(eye.w)) < 1e-5;

    vec4 along = view.previousViewProjection * vec4(view.inverseView[2].xyz, 0.0);
    return max(max(abs(eye.x), abs(eye.y)), max(abs(along.x), abs(along.y)) * view.lens.y) < 1e-5;
}

// Distance from the entering edge in frames of local screen motion.
// The first edge reached when tracing back also handles diagonal entry.
float framesInsideView(vec2 uv, vec2 motion)
{
    vec2 inward = mix(1.0 - uv, uv, greaterThan(motion, vec2(0.0)));
    vec2 age = inward / max(abs(motion), vec2(1e-6));
    return min(age.x, age.y);
}

// Motion is measured without jitter. History textures are stored on the rasterized grid.
//
// The jitter alone moves the pixels along the border of a still view up to a pixel out of the
// previous raster, which held their surface on its border: they stay on it. Without this, these
// pixels lose their history on the frames whose jitter points outward, and the border flickers.
vec2 previousRasterUV(ScreenView view, vec2 uv, vec2 motion, uint depthTexture)
{
    vec2 previous = uv - motion + (view.jitter.zw - view.jitter.xy) * 0.5;
    vec2 edge = depthTexture != 0u ? 0.5 / vec2(textureExtent(depthTexture, 0)) : 0.5 * view.viewport.zw;
    vec2 inside   = clamp(previous, edge, 1.0 - edge);
    return all(lessThanEqual(abs(previous - inside), 2.0 * edge)) ? inside : previous;
}

// A single previous depth tap alternates between foreground and background
// along a moving silhouette. Measure how much of the bilinear footprint
// could see the receiver, on the previous render grid even after a resize.
float visibleSupport(ScreenView view, uint depthTexture, vec2 uv, vec2 motion, float expected, float tolerance)
{
    vec4 depths = textureGather(prismTexture2D(previous, depthTexture, view.samplers.x), uv);
    vec4 visible = step(vec4(expected * (1.0 - tolerance)), depths.wzxy);
    if (all(equal(visible, vec4(1.0))))
        return 1.0;

    // A jitter step can expose a gap between leaves or railings even in
    // a pure rotation. Depth alone would restart those pixels with every
    // change of coverage. Compare the projected motion of the layers.
    vec2 previous = uv - 0.5 * view.jitter.zw;
    vec2 current = previous + motion + 0.5 * view.jitter.xy;
    vec2 base, baseline;
    previousRay(view, current, base, baseline);
    vec2 residual = (base + baseline * previousParallax(view, expected) - previous) * view.viewport.xy;
    float stationary = 1.0 - smoothstep(0.0625, 0.5625, dot(residual, residual));
    vec4 apart = isOrthographic(view) ? depths.wzxy - expected : 1.0 / max(depths.wzxy, vec4(1e-5)) - 1.0 / expected;
    vec4 separation = length(baseline * view.viewport.xy) * abs(apart);
    visible = max(visible, stationary * (1.0 - smoothstep(0.15, 0.8, separation)));
    vec2 f = fract(uv * vec2(textureExtent(depthTexture, 0)) - 0.5);
    vec2 rows = mix(visible.xz, visible.yw, f.x);
    return mix(rows.x, rows.y, f.y);
}

// Returns the unit vector a G-buffer stores in two octahedral coordinates of the range 0 to 1.
vec3 decodeOctahedral(vec2 encoded)
{
    vec2  f = encoded * 2.0 - 1.0;
    vec3  n = vec3(f, 1.0 - abs(f.x) - abs(f.y));
    float t = clamp(-n.z, 0.0, 1.0);
    n.xy += vec2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    return normalize(n);
}

// Returns the octahedral coordinates of unit vector `n`, in the range 0 to 1.
vec2 encodeOctahedral(vec3 n)
{
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    vec2 folded = n.z >= 0.0 ? n.xy : (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return folded * 0.5 + 0.5;
}

// One texel of the G-buffer: the world-space shading normal, perceptual roughness and metallicity.
struct GBufferSample
{
    vec3  normal;
    float roughness;
    float metallic;
};

GBufferSample readGBuffer(uint normalsIndex, ivec2 p)
{
    vec4 texel = fetchTexel(normalsIndex, p, 0);
    GBufferSample result;
    result.normal    = decodeOctahedral(texel.xy);
    result.roughness = texel.z;
    result.metallic  = texel.w;
    return result;
}

// For metallic hits, estimate the overlap of the two reflected lobes by evaluating the
// GGX distribution at half the angle between the camera and the ray's outgoing direction.
float specularHistoryConfidence(vec3 toCamera, vec3 rayDirection, float roughness, float metallic)
{
    if (metallic == 0.0)
        return 1.0;

    float sinHalf2 = 0.5 * (1.0 + clamp(dot(normalize(toCamera), rayDirection), -1.0, 1.0));
    float alpha = max(roughness * roughness, 0.005);
    float alpha2 = alpha * alpha;
    float overlap = alpha2 / (alpha2 + (1.0 - alpha2) * sinHalf2);
    return mix(1.0, overlap * overlap, metallic);
}

// Returns the offset, within its block of `scale` by `scale` pixels, of the pixel a texel of a
// reduced-resolution signal stands for this frame: a half-resolution signal takes each frame
// another pixel of its two by two block.
ivec2 signalOffset(ScreenView view, uint scale)
{
    uint frame = uint(view.camera.w);
    return scale > 1u ? ivec2(frame & 1u, (frame >> 1) & 1u) : ivec2(0);
}

// Returns the pixel texel `cell` of a signal of `scale` stands for, with `offset` from `signalOffset`.
ivec2 signalPixel(ScreenView view, ivec2 cell, uint scale, ivec2 offset)
{
    return min(cell * int(scale) + offset, ivec2(view.viewport.xy) - 1);
}

// Returns the world position seen at texture coordinates `uv` at positive view depth `depth`.
vec3 worldFromLinearDepth(ScreenView view, vec2 uv, float depth)
{
    vec2 ndc = uv * 2.0 - 1.0 - view.jitter.xy;
    return (view.inverseView * vec4(ndc * viewSpread(view, depth) / view.projection.xy, -depth, 1.0)).xyz;
}

// One texel of a signal guide, written by `guide.comp` at the resolution of a signal: the linear
// depth, the normal and the roughness of the pixel the signal texel stands for, so that the
// passes that compare signal texels read one texel each instead of the depth and the normals of
// the G-buffer. A depth of zero marks the sky.
struct SignalGuide
{
    float depth;
    vec3  normal;
    float roughness;
};

SignalGuide readGuide(uint guideIndex, ivec2 cell)
{
    vec4 texel = fetchTexel(guideIndex, cell, 0);
    SignalGuide result;
    result.depth     = texel.x;
    result.normal    = decodeOctahedral(texel.yz);
    result.roughness = texel.w;
    return result;
}

// Returns how alike two surfaces are, from 0 to 1, by their linear depths and normals: the
// depth term halves, about, at a relative difference `depthSigma`, the normal term is the cosine
// to the eighth power.
float geometricSimilarity(float depth, vec3 normal, float otherDepth, vec3 otherNormal, float depthSigma)
{
    float depthTerm = exp(-abs(otherDepth - depth) / (depthSigma * depth));
    float cosine    = max(dot(normal, otherNormal), 0.0);
    float squared   = cosine * cosine;
    float fourth    = squared * squared;
    return depthTerm * (fourth * fourth);
}

// A hash of a texel and a frame to a number from 0 to 1, after Jimenez's interleaved gradient
// noise, which spreads its error to high frequencies that a small blur and accumulation remove.
float interleavedGradientNoise(vec2 p, uint frame)
{
    p += float(frame % 64u) * 5.588238;
    return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

// Two numbers from 0 to 1 for texel `p` and sample `index` of frame `frame`: a hashed start
// stepped along the R2 sequence, so successive samples of one texel stay well spread.
vec2 sampleNoise(ivec2 p, uint frame, uint index)
{
    uvec2 q    = uvec2(p) * uvec2(1597334677u, 3812015801u);
    uint  hash = (q.x ^ q.y) * 1597334677u;
    vec2  base = vec2(hash >> 16, hash & 0xffffu) / 65536.0;
    return fract(base + float((index + frame) & 4095u) * vec2(0.7548776662, 0.5698402910));
}

// Stratify GGX directions over each 4x4 neighborhood. Each 2x2 quad also
// covers all four quadrants. Rotate the strata together along the R2 sequence
// so a moving footprint gets a range of directions even without history.
vec2 reflectionNoise(ivec2 cell, uint frame, uint index)
{
    ivec2 local = cell & 3;
    ivec2 stratum = (local & 1) * 2 + (local.yx >> 1);
    vec2 shift = sampleNoise(cell >> 2, frame, index);
    return fract(shift + vec2(stratum) * 0.25);
}

// Returns a frame of unit vectors whose third axis is `n`.
mat3 tangentFrame(vec3 n)
{
    vec3 up        = abs(n.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    vec3 tangent   = normalize(cross(up, n));
    vec3 bitangent = cross(n, tangent);
    return mat3(tangent, bitangent, n);
}

// GGX distribution of the half vector at `nh`, for `alpha` the square of the perceptual roughness.
float ggxDistribution(float nh, float alpha)
{
    // Match distributionGgx even if the normalized dot rounds above one.
    nh = min(nh, 1.0);
    float a = nh * alpha;
    float f = (1.0 - nh) * (1.0 + nh) + a * a;
    float d = alpha / f;
    return d * d / Pi;
}

// Smith masking of one direction at cosine `nx` for GGX.
float smithMasking(float nx, float alpha)
{
    float a2 = alpha * alpha;
    return 2.0 * nx / (nx + sqrt(a2 + (1.0 - a2) * nx * nx));
}

// Height-correlated Smith visibility, the denominator of the specular term included.
float smithVisibility(float nl, float nv, float alpha)
{
    float a2 = alpha * alpha;
    float gv = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float gl = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    return 0.5 / max(gv + gl, 1e-6);
}

// Samples a half vector of the GGX distribution of normals visible from `v`, in the tangent frame
// where the normal is +Z (Heitz 2018), for two numbers `u` from 0 to 1.
vec3 sampleVisibleNormal(vec3 v, float alpha, vec2 u)
{
    vec3  vh   = normalize(vec3(alpha * v.x, alpha * v.y, v.z));
    float len2 = vh.x * vh.x + vh.y * vh.y;
    vec3  t1   = len2 > 0.0 ? vec3(-vh.y, vh.x, 0.0) * inversesqrt(len2) : vec3(1.0, 0.0, 0.0);
    vec3  t2   = cross(vh, t1);
    float r    = sqrt(u.x);
    float phi  = 2.0 * Pi * u.y;
    float p1   = r * cos(phi);
    float p2   = r * sin(phi);
    float s    = 0.5 * (1.0 + vh.z);
    p2 = (1.0 - s) * sqrt(1.0 - p1 * p1) + s * p2;
    vec3 nh = p1 * t1 + p2 * t2 + sqrt(max(0.0, 1.0 - p1 * p1 - p2 * p2)) * vh;
    return normalize(vec3(alpha * nh.x, alpha * nh.y, max(0.0, nh.z)));
}

// The finite density used to weight glossy samples must not spread a
// perfect mirror over a different cone each frame. The G-buffer already
// includes roughness from unresolved geometry and normal maps.
vec3 sampleReflectionDirection(GBufferSample surface, vec3 v, float minAlpha, ivec2 cell, uint frame, uint stream)
{
    vec3 n = surface.normal;
    if (surface.roughness == 0.0)
        return reflect(-v, n);

    mat3 frameT = tangentFrame(n);
    float alpha = max(surface.roughness * surface.roughness, minAlpha);
    vec3 local = sampleVisibleNormal(transpose(frameT) * v, alpha, reflectionNoise(cell, frame, stream));
    return reflect(-v, frameT * local);
}

// Density of a reflected direction `l` drawn by `sampleVisibleNormal`, per solid angle.
float visibleNormalDensity(float nv, float nh, float alpha)
{
    return ggxDistribution(nh, alpha) * smithMasking(nv, alpha) / (4.0 * max(nv, 1e-4));
}

// Samples a direction of the cosine-weighted hemisphere around +Z.
vec3 sampleCosine(vec2 u)
{
    float r   = sqrt(u.x);
    float phi = 2.0 * Pi * u.y;
    return vec3(r * cos(phi), r * sin(phi), sqrt(max(0.0, 1.0 - u.x)));
}

// Hierarchical depth tracing.
//
// The hierarchical depth holds, for each level, the nearest and farthest stored depth of the
// texels it covers in R and G. Its first level is half the size of the next power of two above
// the full-resolution image, so texel `c` of level `l` covers texels `c * 2^(l+1)` to
// `(c + 1) * 2^(l+1) - 1` of the image exactly; texels past the image repeat its edge.
//
// A ray is a segment in the space of texture coordinates and stored depth, where a straight line
// of the world stays straight. The tracer climbs to coarser levels while the ray passes in front
// of the nearest depth of its cell, and descends where it may meet a surface; on the finest level
// a crossing within `thickness` of the surface's view depth is a hit.

struct TraceResult
{
    bool  hit;
    vec3  position;     // Texture coordinates and stored depth where the ray stopped.
    ivec2 texel;
    float storedDepth;
    float roughness;
    float metallic;
};

// Returns the parameter along `direction` where the ray from `origin` leaves the cell `cell` of a
// level whose cells span `cellSize` texture units.
float cellExit(vec2 origin, vec2 direction, vec2 cell, vec2 cellSize)
{
    vec2 boundary = (cell + step(0.0, direction)) * cellSize;
    vec2 t        = (boundary - origin) / direction;
    t.x = direction.x == 0.0 ? 1e30 : t.x;
    t.y = direction.y == 0.0 ? 1e30 : t.y;
    return min(t.x, t.y);
}

TraceResult traceHierarchicalDepth(ScreenView view, uint hzbIndex, uint depthIndex, uint normalsIndex, int levels,
                                   vec3 origin, vec3 end, vec3 worldDirection, float thickness, int maxIterations)
{
    TraceResult result;
    result.hit      = false;
    result.position = origin;
    result.roughness = 1.0;
    result.metallic  = 0.0;

    vec3 direction = end - origin;
    vec2 size      = view.viewport.xy;

    // Cells of level l span 2^(l+1) texels of the image.
    vec2  texelUv = view.viewport.zw;
    // Cross by a small fraction of a pixel, even for near-plane projections
    // thousands of pixels beyond the viewport. Allow for rounding in normalized UV.
    vec2 travel = abs(direction.xy) * size;
    float advance = max(0.001, max(size.x, size.y) * 4.76837158e-7) / max(max(travel.x, travel.y), 1e-8);
    float t       = 0.0;
    {
        // Leave the starting texel, so the ray does not hit the surface it starts on. Then begin
        // at the coarsest level: empty regions are skipped in large steps, and the walk descends
        // only where the ray can meet geometry.
        vec2 startCell = floor(origin.xy * size);
        t = cellExit(origin.xy, direction.xy, startCell, texelUv) + advance;
    }

    int level = levels - 1;
    for (int i = 0; i < maxIterations && level >= 0; ++i)
    {
        if (t > 1.0)
            return result;

        vec3 position = origin + direction * t;
        if (any(lessThan(position.xy, vec2(0.0))) || any(greaterThanEqual(position.xy, vec2(1.0))))
            return result;

        vec2  cellSize = texelUv * float(2 << level);
        vec2  cell     = floor(position.xy / cellSize);
        float nearest  = fetchTexel(hzbIndex, ivec2(cell), level).x;
        float exitT    = cellExit(origin.xy, direction.xy, cell, cellSize);
        if (position.z < nearest)
        {
            // In front of everything in the cell: go to where the ray reaches the nearest depth,
            // or leave the cell, whichever comes first.
            float planeT = direction.z > 0.0 ? (nearest - origin.z) / direction.z : 1e30;
            if (planeT < exitT)
            {
                t     = max(planeT, t);
                level = level - 1;
            }
            else
            {
                t     = exitT + advance;
                level = min(level + 1, levels - 1);
            }
        }
        else
        {
            level = level - 1;
        }

        if (level < 0)
        {
            // Descending to the finest texel can advance to its depth plane past the end
            // of the finite ray. Recheck before treating that plane as a hit.
            if (t > 1.0)
                return result;

            // On the finest texel: a hit when the ray is behind the surface by less than its
            // thickness, else continue past the texel.
            position         = origin + direction * t;
            // The final cell may extend beyond the real viewport into HZB padding.
            vec2 pixel = position.xy * size;
            if (any(lessThan(pixel, vec2(0.0))) || any(greaterThanEqual(pixel, size)))
                return result;
            ivec2 texel      = ivec2(pixel);
            float stored     = fetchTexel(depthIndex, texel, 0).x;
            float sceneDepth = linearDepth(view, stored);
            float rayDepth   = linearDepth(view, position.z);
            float reach      = viewReach(view, sceneDepth);
            if (rayDepth >= sceneDepth - 1e-4 * reach && rayDepth <= sceneDepth + reach * thickness)
            {
                // The history shows the camera-facing side of this surface. A ray reaching
                // its back cannot reuse that light; keep marching within the same step budget.
                GBufferSample surface = GBufferSample(vec3(0.0), 1.0, 0.0);
                if (normalsIndex != 0u)
                    surface = readGBuffer(normalsIndex, texel);

                if (normalsIndex == 0u || dot(surface.normal, worldDirection) < 0.0)
                {
                    result.hit       = true;
                    result.texel     = texel;
                    result.storedDepth = stored;
                    result.position  = position;
                    result.roughness = surface.roughness;
                    result.metallic  = surface.metallic;
                    return result;
                }
            }

            t     = cellExit(origin.xy, direction.xy, floor(position.xy * size), texelUv) + advance;
            level = 0;
        }
    }

    return result;
}

// Returns the segment, in texture coordinates and stored depth, of a ray from world point
// `origin` along unit `direction` for `distance`, cut at the near plane.
void projectRay(ScreenView view, vec3 origin, vec3 direction, float distance, out vec3 start, out vec3 end)
{
    vec3 viewOrigin    = (view.view * vec4(origin, 1.0)).xyz;
    vec3 viewDirection = mat3(view.view) * direction;
    float nearDepth    = linearDepth(view, 0.0);
    if (viewDirection.z > 0.0)
    {
        // Toward the camera: stop short of the near plane.
        distance = min(distance, (-nearDepth * 1.001 - viewOrigin.z) / viewDirection.z);
    }

    start = projectWorld(view, origin);
    end   = projectWorld(view, origin + direction * max(distance, 0.0));
}

// Returns how much a screen-space result at texture coordinates `uv` is trusted near the border
// of the image, fading to zero over `margin` of it.
float borderFade(vec2 uv, float margin)
{
    vec2 distance = min(uv, 1.0 - uv);
    return clamp(min(distance.x, distance.y) / margin, 0.0, 1.0);
}
