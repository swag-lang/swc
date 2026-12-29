#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the screen-space lighting passes share: the view they work in, the decoding of the G-buffer, the reconstruction of
// positions, noise, the sampling of reflection and diffuse rays, and the hierarchical depth tracer.
//
// A texel `p` of a full-resolution image has the coordinates `uv = (p + 0.5) / size`, and `ndc.xy = uv * 2 - 1`: row zero
// is clip y -1, as the device rasterizes. A stored depth runs from 0 at the near plane to 1 at the far plane, and
// `ndc.z = d * 2 - 1`. View space looks down -Z; a linear depth is the positive distance along the view axis. Normals of
// the G-buffer are in world space.

// A signal grid between one and two raster pixels per cell. Its pitch comes from the two extents.
const FractionalSignalScale = 3_u32

// The frame as the screen-space passes see it, one record of the view buffer per frame in flight.
struct ScreenView
{
    viewProjection:         Columns4x4     // World to clip, jittered as this frame draws.
    inverseViewProjection:  Columns4x4     // Clip to world, of the jittered transform.
    view:                   Columns4x4     // World to view.
    inverseView:            Columns4x4     // View to world.
    previousViewProjection: Columns4x4     // World to clip of the previous frame, without jitter.
    projection:             F32x4          // Scales of view X and Y to clip, then the depth terms m22 and m32.
    viewport:               F32x4          // Width and height of the full-resolution images, then their inverses.
    jitter:                 F32x4          // Offset of this frame's projection in clip units, then the previous one's.
    camera:                 F32x4          // World position of the camera, then the frame index.
    exposure:               F32x4          // Exposure of this frame, of the previous one, their ratio and the previous clear depth.
    samplers:               U32x4          // Nearest and linear clamped samplers, then the previous fog bounds in float bits.
    lens:                   F32x4          // Near plane and depth range of an orthographic view, then those of the previous one; zero ranges in perspective.
    shift:                  F32x4          // Lens shifts of this frame and the previous one, in clip units.
}

// Returns the record of a view.
//
// It is a value: a device then reads it once, before the branches that use it.
func screenView(view: ConstElements!{ScreenView})->ScreenView => view[0]

impl ScreenView
{
    // Return the samplers that read the nearest texel of an image, and between its texels. Both stop at its edges.
    mtd const nearest()->SamplerSlot => {.samplers.x}
    mtd const linear()->SamplerSlot => {.samplers.y}
}

// Returns the most a color changes after a Reinhard curve, evaluated as a single fraction.
//
// The coverage catches dark transparent draws over an unlit background.
func transparencyChange(color, opaque: F32x4)->f32
{
    let delta = Swag.abs(color.xyz - opaque.xyz) / ((1 + color.xyz) * (1 + opaque.xyz))
    return Swag.max(Swag.max(delta.x, delta.y), Swag.max(delta.z, Swag.abs(color.w - opaque.w)))
}

// Signed composition in the same compressed color space as the scalar mask.
func transparentTint(color, opaque: F32x3)->F32x3 => (color - opaque) / ((1 + color) * (1 + opaque))

// A signed color change retains the palette that produced a stable scalar mask.
// Normalize both changes before comparing them so that the jitter of a steady
// tinted edge, which usually changes only the strength of the tint, can settle.
func transparencyTintRejection(current, previous: F32x3, coverage: f32)->f32
{
    let strength = Swag.vecReduceMax(Swag.abs(current))
    let old      = Swag.vecReduceMax(Swag.abs(previous))
    if coverage <= 0.12 or Swag.min(strength, old) <= 0.025
    {
        return 0
    }

    let delta = Swag.vecReduceMax(Swag.abs(current - previous))
    let hue   = Swag.vecReduceMax(Swag.abs(current / strength - previous / old))
    return smoothstep(0.028, 0.115, delta) * smoothstep(0.20, 0.70, hue) * smoothstep(0.12, 0.28, coverage)
}

// A weak mask can disappear almost completely even when its absolute change is
// small. Release that stale tint while keeping the history of steady coverage.
func transparencyHistoryRejection!{Channel: u32, Symmetric: bool}(current, previous, motion: f32,
                                                                  masks: Sampled, nearest: SamplerSlot, uv, offset: F32x2)->f32
{
    let most = Swag.max(current, previous)
    if most <= 0
    {
        return 0
    }

    let shift     = Swag.abs(current - previous)
    let relative  = shift / Swag.max(most, 1e-3)
    let moved     = Swag.max(motion, smoothstep(0.15, 0.4, shift) * smoothstep(0.25, 0.6, relative))
    let rejection = most * moved
    let departure = previous > current ? 0.55 * smoothstep(0.6, 0.95, relative) * smoothstep(0.035, 0.22, previous) : 0
    if departure <= rejection
    {
        return rejection
    }

    // At a steady silhouette, jitter can move the outer mask texels in and out
    // of the current footprint. Require previous coverage around the pixel.
    var coverage = Swag.Shader.gather(masks.texture(), nearest.sampler(), uv + offset, Channel)
    if Symmetric
    {
        let opposite = Swag.Shader.gather(masks.texture(), nearest.sampler(), uv - offset, Channel)
        coverage = Swag.min(coverage, opposite)
    }

    let support = Swag.vecReduceMin(coverage) / Swag.max(previous, 1e-3)
    return Swag.max(rejection, departure * smoothstep(0.35, 0.75, support))
}

func toYCoCg(c: F32x4)->F32x4
{
    return [0.25 * c.x + 0.5 * c.y + 0.25 * c.z, 0.5 * c.x - 0.5 * c.z, -0.25 * c.x + 0.5 * c.y - 0.25 * c.z, c.w]
}

func fromYCoCg(c: F32x4)->F32x4 => [c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z, c.w]

// The nearest depth found so far, and its texel.
struct NearestDepth
{
    depth: f32
    at:    S32x2
}

impl NearestDepth
{
    // Takes a depth when it is nearer.
    //
    // Ties are tested in raster order, so that the silhouette follows the same surface when several depths match.
    mtd consider(depth: f32, at: S32x2)
    {
        if depth < .depth
        {
            .depth = depth
            .at    = at
        }
    }

    // Takes the nearest depth of the eight neighbors of a sky texel.
    //
    // Four overlapping gathers cover them. Their lanes are bottom left, bottom right, top right, top left. The sampler clamps
    // the depth reads, so the address of the motion is clamped too.
    mtd considerNeighbors(view: *const ScreenView, depths: Sampled, center: S32x2)
    {
        let sampler = view.nearest().sampler()
        let texels  = view.viewport.zw
        let low     = cast(F32x2, center) * texels
        let high    = cast(F32x2, center + 1) * texels
        let a       = Swag.Shader.gather(depths.texture(), sampler, low)
        let b       = Swag.Shader.gather(depths.texture(), sampler, [high.x, low.y])
        let c       = Swag.Shader.gather(depths.texture(), sampler, [low.x, high.y])
        let d       = Swag.Shader.gather(depths.texture(), sampler, high)
        .consider(a.w, center + cast(S32x2, [-1, -1]))
        .consider(a.z, center + cast(S32x2, [0, -1]))
        .consider(b.z, center + cast(S32x2, [1, -1]))
        .consider(a.x, center + cast(S32x2, [-1, 0]))
        .consider(b.y, center + cast(S32x2, [1, 0]))
        .consider(c.x, center + cast(S32x2, [-1, 1]))
        .consider(c.y, center + cast(S32x2, [0, 1]))
        .consider(d.y, center + cast(S32x2, [1, 1]))
        .at = Swag.min(Swag.max(.at, 0), cast(S32x2, view.viewport.xy) - 1)
    }
}

// Samples a history at `uv` with five bilinear taps (Jimenez 2016).
//
// The corners of the four by four footprint, whose weights are smallest, are left out. A slope of 0.5 gives Catmull-Rom.
func sampleCubicHistory(history: Sampled, sampler: SamplerSlot, uv, size: F32x2, slope: f32)->F32x4
{
    let position = uv * size
    let center   = Swag.floor(position - 0.5) + 0.5
    let f        = position - center
    let outer    = slope * f * (f - 1)
    let w0       = outer * (1 - f)
    let w2       = f * (slope + f * (3 - 2 * slope + (slope - 2) * f))
    let w3       = outer * f
    let w12      = 1 - outer
    let t0       = (center - 1) / size
    let t3       = (center + 2) / size
    let t12      = (center + w2 / w12) / size

    var result = history.sample(sampler, [t12.x, t0.y]) * (w12.x * w0.y)
    result += history.sample(sampler, [t0.x, t12.y]) * (w0.x * w12.y)
    let core = history.sample(sampler, t12)
    result += core * (w12.x * w12.y)
    result += history.sample(sampler, [t3.x, t12.y]) * (w3.x * w12.y)
    result += history.sample(sampler, [t12.x, t3.y]) * (w12.x * w3.y)

    // Only the four omitted corners are missing from the unit sum.
    result /= 1 - outer.x * outer.y

    // Negative lobes beside a bright gap in a canopy can drive the next leaf to black. Limit that undershoot using the
    // central tap.
    let kept = Swag.max(result.xyz, 0.65 * core.xyz)
    return [kept.x, kept.y, kept.z, result.w]
}

// Returns the texture coordinates of the center of texel `p` of an image of `size` texels.
func texelCenter(p: S32x2, size: F32x2)->F32x2 => (cast(F32x2, p) + 0.5) / size

impl ScreenView
{
    // Reports whether this frame's projection keeps sizes at every depth.
    mtd const isOrthographic()->bool => .lens.y != 0

    // Returns how many times wider the view is at view depth `depth` than at depth one.
    mtd const spread(depth: f32)->f32 => .isOrthographic() ? 1.0_f32 : depth

    // Returns the length that tolerances at view depth `depth` are shares of: the depth, or in an orthographic view, whose
    // image does not depend on how far the camera stands, its height.
    mtd const reach(depth: f32)->f32 => .isOrthographic() ? 2 / Swag.abs(.projection.y) : depth

    // Returns a vector from a point of the world toward the camera, of any length.
    mtd const towardCamera(position: F32x3)->F32x3 => .isOrthographic() ? .inverseView[2].xyz : .camera.xyz - position

    // Returns the distance the view ray through a point of the world covers for each unit of the view depth of the point.
    mtd const stretch(position: F32x3, depth: f32)->f32
    {
        return .isOrthographic() ? 1.0_f32 : Swag.vecLength(.camera.xyz - position) / depth
    }

    // Returns the positive view depth of a stored depth.
    mtd const linearDepth(stored: f32)->f32
    {
        if .isOrthographic()
        {
            return .lens.x + stored * .lens.y
        }

        if stored >= 1 and .projection.z == -1
        {
            // In infinite perspective the clear depth is beyond the last surface depth
            // representable in a 32-bit depth buffer. Keep it finite for depth histories.
            return Swag.min(-.projection.w * 16777216, Swag.F32.Max)
        }

        return .projection.w / (stored * 2 - 1 + .projection.z)
    }

    // Returns the clip XY of `uv` relative to the optical axis, before removing raster jitter.
    mtd const opticalClip(uv: F32x2)->F32x2 => uv * 2 - 1 + .shift.xy

    // Returns the view-space position seen at texture coordinates `uv` with a stored depth.
    mtd const viewPosition(uv: F32x2, stored: f32)->F32x3
    {
        let depth = .linearDepth(stored)
        let at    = (.opticalClip(uv) - .jitter.xy) * .spread(depth) / .projection.xy
        return [at.x, at.y, -depth]
    }

    // Returns the world position seen at texture coordinates `uv` with a stored depth.
    mtd const worldPosition(uv: F32x2, stored: f32)->F32x3
    {
        if stored >= 1 and .projection.z == -1 and not .isOrthographic()
        {
            return .worldFromLinearDepth(uv, .linearDepth(stored))
        }

        let ndc   = uv * 2 - 1
        let world = transform(.inverseViewProjection, [ndc.x, ndc.y, stored * 2 - 1, 1])
        return world.xyz / world.w
    }

    // Returns the texture coordinates and the stored depth of a point of the world, as this frame projects it.
    mtd const projectWorld(world: F32x3)->F32x3
    {
        let clip = transform(.viewProjection, [world.x, world.y, world.z, 1])
        return clip.xyz / clip.w * 0.5 + 0.5
    }

    // Returns the clip position of a point of the world in the previous frame, without jitter.
    mtd const previousClip(world: F32x3)->F32x4 => transform(.previousViewProjection, [world.x, world.y, world.z, 1])

    // Returns the texture coordinates of a point of the world in the previous frame.
    mtd const previousCoordinates(world: F32x3)->F32x2
    {
        let clip = .previousClip(world)
        return clip.xy / clip.w * 0.5 + 0.5
    }

    // Returns the texture coordinates, without jitter, at which the previous frame saw the background seen at texture
    // coordinates `uv` of this frame's jittered raster.
    //
    // It is the direction of the view ray, built from the projection and turned by the camera, as at infinity. A point on the
    // far plane, rebuilt through the inverse of the jittered transform, would carry its rounding into a motion of a still
    // view. The parallel rays of an orthographic view all see the same background, which no motion displaces.
    mtd const previousBackgroundCoordinates(uv: F32x2)->F32x2
    {
        if .lens.y != 0 or .lens.w != 0
        {
            return uv - .jitter.xy * 0.5
        }

        let at        = (.opticalClip(uv) - .jitter.xy) / .projection.xy
        let direction = turn(.inverseView, [at.x, at.y, -1])
        let clip      = transform(.previousViewProjection, [direction.x, direction.y, direction.z, 0])
        return clip.xy / clip.w * 0.5 + 0.5
    }

    // Returns the positive view depth of a clip position of the previous frame.
    mtd const previousClipDepth(clip: F32x4)->f32
    {
        return .lens.w == 0 ? clip.w : .lens.z + (clip.z * 0.5 + 0.5) * .lens.w
    }

    // Returns the positive view depth that a static point of the world had in the previous frame.
    mtd const previousDepth(world: F32x3)->f32 => .previousClipDepth(.previousClip(world))

    // Returns the place of the points of a [[PreviousRay]] that had a view depth.
    mtd const previousParallax(depth: f32)->f32 => .isOrthographic() ? depth : 1 / depth

    // Finds where the previous frame saw the static points along the view ray of texture coordinates `uv` of this frame's
    // jittered raster, without jitter.
    mtd const previousRay(uv: F32x2)->PreviousRay
    {
        if not .isOrthographic()
        {
            let base = .previousBackgroundCoordinates(uv)
            let eye  = .previousClip(.camera.xyz)
            return {base: base, baseline: 0.5 * eye.xy - (base - 0.5) * eye.w}
        }

        let at       = (.opticalClip(uv) - .jitter.xy) / .projection.xy
        let start    = transform(.previousViewProjection, transform(.inverseView, [at.x, at.y, 0, 1]))
        let axis     = .inverseView[2]
        let along    = transform(.previousViewProjection, [-axis.x, -axis.y, -axis.z, 0])
        let rate     = along.z * 0.5 * .lens.w
        let baseline = rate > 0 ? 0.5 * along.xy / rate : splat2(0)
        return {base: start.xy / start.w * 0.5 + 0.5 - baseline * .previousClipDepth(start), baseline: baseline}
    }

    // Reports whether the camera is where the previous frame had it, whatever it turned.
    mtd const isEyeStill()->bool
    {
        let eye = .previousClip(.camera.xyz)
        if not .isOrthographic()
        {
            return Swag.max(Swag.max(Swag.abs(eye.x), Swag.abs(eye.y)), Swag.abs(eye.w)) < 1e-5
        }

        let axis  = .inverseView[2]
        let along = transform(.previousViewProjection, [axis.x, axis.y, axis.z, 0])
        let centered = eye.xy + .shift.zw * eye.w
        return Swag.max(Swag.max(Swag.abs(centered.x), Swag.abs(centered.y)), Swag.max(Swag.abs(along.x), Swag.abs(along.y)) * .lens.y) < 1e-5
    }

    // Returns the coordinates in the previous raster of what is at `uv`, after a motion measured without jitter.
    //
    // History textures are stored on the rasterized grid. The jitter alone moves the pixels along the border of a still view
    // up to a pixel out of the previous raster, which held their surface on its border: they stay on it. Without this, these
    // pixels lose their history on the frames whose jitter points outward, and the border flickers.
    mtd const previousRasterCoordinates(uv, motion: F32x2, depths: Sampled)->F32x2
    {
        let jitter   = .jitter
        let previous = uv - motion + (jitter.zw - jitter.xy) * 0.5
        let edge     = depths.exists() ? 0.5 / cast(F32x2, depths.extent()) : 0.5 * .viewport.zw
        let inside   = clamp(previous, edge, 1 - edge)
        return Swag.vecAll(Swag.abs(previous - inside) <= 2 * edge) ? inside : previous
    }

    // Reports whether a stationary receiver was behind a nearer surface that now moves away.
    // Stationary outlines keep their history when jitter shifts samples from one side to the other.
    mtd const isUncovered(depths, previousDepths, motions: Sampled, center: S32x2, uv: F32x2, depth, expected, tolerance: f32)->bool
    {
        let stored = Swag.Shader.gather(previousDepths.texture(), .nearest().sampler(), uv)
        if Swag.vecAll(stored >= expected * (1 - tolerance))
        {
            return false
        }

        var nearest = NearestDepth{depth, center}
        nearest.considerNeighbors(me, depths, center)
        if .linearDepth(nearest.depth) >= .linearDepth(depth) * (1 - tolerance)
        {
            return false
        }

        let motion = motions.fetch(nearest.at).xy * .viewport.xy
        return Swag.vecAny(Swag.abs(motion) > 0.25)
    }

    // Returns how much of the bilinear footprint of the previous depth could see a receiver at depth `expected`.
    //
    // A single previous depth tap alternates between foreground and background along a moving silhouette. The previous render
    // grid serves even after a resize.
    mtd const visibleSupport(depths: Sampled, uv, motion: F32x2, expected, tolerance: f32)->f32
    {
        let near    = Swag.Shader.gather(depths.texture(), .nearest().sampler(), uv).wzxy
        var visible = Swag.vecSelect(near >= expected * (1 - tolerance), splat4(1), splat4(0))
        if Swag.vecAll(visible == 1)
        {
            return 1
        }

        // A jitter step can expose a gap between leaves or railings even in a pure rotation. Depth alone would restart those
        // pixels with every change of coverage. Compare the projected motion of the layers.
        let previous   = uv - 0.5 * .jitter.zw
        let ray        = .previousRay(previous + motion + 0.5 * .jitter.xy)
        let residual   = (ray.base + ray.baseline * .previousParallax(expected) - previous) * .viewport.xy
        let stationary = 1 - smoothstep(0.0625, 0.5625, Swag.vecDot(residual, residual))
        let apart      = .isOrthographic() ? near - expected : 1 / Swag.max(near, 1e-5) - 1 / expected
        let separation = Swag.vecLength(ray.baseline * .viewport.xy) * Swag.abs(apart)
        visible = Swag.max(visible, stationary * (1 - smoothstep(0.15, 0.8, separation)))
        let f    = fraction(uv * cast(F32x2, depths.extent()) - 0.5)
        let rows = mix(visible.xz, visible.yw, f.x)
        return mix(rows.x, rows.y, f.y)
    }

    // Returns the offset, within its block of `scale` by `scale` pixels, of the pixel a texel of a reduced-resolution signal
    // stands for this frame: a half-resolution signal takes each frame another pixel of its two by two block.
    mtd const signalOffset(scale: u32)->S32x2
    {
        let frame = cast(u32, .camera.w)
        return scale > 1 ? cast(S32x2, [cast(s32, frame & 1), cast(s32, (frame >> 1) & 1)]) : cast(S32x2, [0, 0])
    }

    // Returns where the rays of a surface of the depth buffer start.
    //
    // Move toward the camera by the world-space uncertainty of the stored depth, so that a ray does not start behind its own
    // surface.
    mtd const rayStart(uv: F32x2, stored: f32)->F32x3
    {
        let position = .worldPosition(uv, stored)
        let depth    = .linearDepth(stored)
        let next     = .linearDepth(cast #bit (f32, cast #bit (u32, stored) + 1))
        return position + normalize(.towardCamera(position)) * (4 * Swag.max(next - depth, 0) * .stretch(position, depth))
    }

    // Returns the pixel that texel `cell` of a signal of `scale` stands for, with an offset from [[signalOffset]].
    mtd const signalPixel(cell: S32x2, scale: u32, offset: S32x2)->S32x2
    {
        return Swag.min(cell * cast(s32, scale) + offset, cast(S32x2, .viewport.xy) - 1)
    }

    // Alternate between the first and last pixel of each cell on each axis, using the same four phases as at half rate.
    mtd const fractionalSignalGrid(extent: U32x2)->struct {step, offset: F32x2}
    {
        let step = .viewport.xy / cast(F32x2, extent)
        return {step, cast(F32x2, .signalOffset(2)) * (step - 1)}
    }

    mtd const signalPixel(cell: S32x2, scale: u32, extent: U32x2)->S32x2
    {
        if scale != FractionalSignalScale
        {
            return .signalPixel(cell, scale, .signalOffset(scale))
        }

        let grid  = .fractionalSignalGrid(extent)
        let pixel = cast(S32x2, cast(F32x2, cell) * grid.step + grid.offset + 0.5)
        return Swag.min(pixel, cast(S32x2, .viewport.xy) - 1)
    }

    // Returns the world position seen at texture coordinates `uv` at a positive view depth.
    mtd const worldFromLinearDepth(uv: F32x2, depth: f32)->F32x3
    {
        let at = (.opticalClip(uv) - .jitter.xy) * .spread(depth) / .projection.xy
        return transform(.inverseView, [at.x, at.y, -depth, 1]).xyz
    }

    // Returns the segment, in texture coordinates and stored depth, of a ray of the world, cut at the near plane.
    mtd const projectRay(origin, direction: F32x3, distance: f32)->ScreenRay
    {
        let viewOrigin    = transform(.view, [origin.x, origin.y, origin.z, 1]).xyz
        let viewDirection = turn(.view, direction)
        let nearDepth     = .linearDepth(0)
        var length        = distance
        if viewDirection.z > 0
        {
            // Toward the camera: stop short of the near plane.
            length = Swag.min(length, (-nearDepth * 1.001 - viewOrigin.z) / viewDirection.z)
        }

        return {start: .projectWorld(origin), end: .projectWorld(origin + direction * Swag.max(length, 0))}
    }
}

// Where the previous frame saw the points along a view ray: the one of view depth `d` lay at
// `base + baseline * view.previousParallax(d)`.
struct PreviousRay
{
    base, baseline: F32x2
}

// A segment in the space of texture coordinates and stored depth.
struct ScreenRay
{
    start, end: F32x3
}

// Returns the distance from the entering edge in frames of local screen motion.
//
// The first edge reached when tracing back also handles diagonal entry.
func framesInsideView(uv, motion: F32x2)->f32
{
    let inward = Swag.vecSelect(motion > 0, uv, 1 - uv)
    let age    = inward / Swag.max(Swag.abs(motion), 1e-6)
    return Swag.min(age.x, age.y)
}

// One texel of the G-buffer.
struct GBufferSample
{
    normal:    F32x3     // Shading normal in the world.
    roughness: f32       // Perceptual.
    metallic:  f32
}

func readGBuffer(normals: Sampled, p: S32x2)->GBufferSample
{
    let texel = normals.fetch(p)
    return {decodeOctahedral(texel.xy), texel.z, texel.w}
}

// Returns how far the light of a metallic hit in the history holds for a ray.
//
// It estimates the overlap of the two reflected lobes, by the GGX distribution at half the angle between the camera and the
// ray's outgoing direction.
func specularHistoryConfidence(toCamera, rayDirection: F32x3, roughness, metallic: f32)->f32
{
    if metallic == 0
    {
        return 1
    }

    let sinHalf2 = 0.5 * (1 + clamp(Swag.vecDot(normalize(toCamera), rayDirection), -1.0_f32, 1.0_f32))
    let alpha    = Swag.max(roughness * roughness, 0.005)
    let alpha2   = alpha * alpha
    let overlap  = alpha2 / (alpha2 + (1 - alpha2) * sinHalf2)
    return mix(1.0_f32, overlap * overlap, metallic)
}

// One texel of a signal guide, written at the resolution of a signal.
//
// It holds what the passes compare of the pixel that the signal texel stands for, so that they read one texel each instead of
// the depth and the normals of the G-buffer. A depth of zero marks the sky.
struct SignalGuide
{
    depth:     f32     // Linear.
    normal:    F32x3
    roughness: f32
}

func readGuide(guide: Sampled, cell: S32x2)->SignalGuide
{
    let texel = guide.fetch(cell)
    return {texel.x, decodeOctahedral(texel.yz), texel.w}
}

// Returns how alike two surfaces are, from 0 to 1, by their linear depths and normals.
//
// The depth term halves, about, at a relative difference `depthSigma`; the normal term is the cosine to the eighth power.
func geometricSimilarity(depth: f32, normal: F32x3, otherDepth: f32, otherNormal: F32x3, depthSigma: f32)->f32
{
    let depthTerm = Swag.exp(-Swag.abs(otherDepth - depth) / (depthSigma * depth))
    let cosine    = Swag.max(Swag.vecDot(normal, otherNormal), 0)
    let squared   = cosine * cosine
    let fourth    = squared * squared
    return depthTerm * (fourth * fourth)
}

// Returns a hash of a texel and a frame, from 0 to 1, after Jimenez's interleaved gradient noise.
//
// It spreads its error to high frequencies that a small blur and accumulation remove.
func interleavedGradientNoise(p: F32x2, frame: u32)->f32
{
    let at = p + cast(f32, frame % 64) * 5.588238
    return fraction(52.9829189 * fraction(Swag.vecDot(at, cast(F32x2, [0.06711056, 0.00583715]))))
}

// Returns two numbers from 0 to 1 for texel `p` and sample `index` of a frame.
//
// A hashed start is stepped along the R2 sequence, so successive samples of one texel stay well spread.
func sampleNoise(p: S32x2, frame, index: u32)->F32x2
{
    const Step: F32x2 = [0.7548776662, 0.5698402910]
    let x    = cast #bit (u32, p.x) * #wrap 1597334677
    let y    = cast #bit (u32, p.y) * #wrap 3812015801
    let hash = (x ^ y) * #wrap 1597334677
    let base = cast(F32x2, [cast(f32, hash >> 16), cast(f32, hash & 0xFFFF)]) / 65536
    return fraction(base + cast(f32, (index + frame) & 4095) * Step)
}

// Returns the noise of a reflection, whose directions are stratified over each four by four neighborhood.
//
// Each two by two quad also covers all four quadrants. The strata turn together along the R2 sequence, so a moving footprint
// gets a range of directions even without history.
func reflectionNoise(cell: S32x2, frame, index: u32)->F32x2
{
    let local   = cell & 3
    let stratum = (local & 1) * 2 + (local.yx >> 1)
    let shift   = sampleNoise(cell >> 2, frame, index)
    return fraction(shift + cast(F32x2, stratum) * 0.25)
}

// Three unit vectors, of which the last one is a normal.
struct TangentFrame
{
    tangent, bitangent, normal: F32x3
}

impl TangentFrame
{
    func of(n: F32x3)->TangentFrame
    {
        const Up:   F32x3 = [0, 0, 1]
        const Side: F32x3 = [1, 0, 0]
        let tangent = normalize(Swag.vecCross(Swag.abs(n.z) < 0.999 ? Up : Side, n))
        return {tangent, Swag.vecCross(n, tangent), n}
    }

    // Returns a direction of this frame in the world.
    mtd const toWorld(v: F32x3)->F32x3 => .tangent * v.x + .bitangent * v.y + .normal * v.z

    // Returns a direction of the world in this frame.
    mtd const toLocal(v: F32x3)->F32x3 => [Swag.vecDot(.tangent, v), Swag.vecDot(.bitangent, v), Swag.vecDot(.normal, v)]
}

// Returns the GGX distribution of the half vector at cosine `nh`, for the square of the perceptual roughness.
func ggxDistribution(nh, alpha: f32)->f32
{
    // The normalized dot can round above one.
    let cosine = Swag.min(nh, 1)
    let a      = cosine * alpha
    let f      = (1 - cosine) * (1 + cosine) + a * a
    let d      = alpha / f
    return d * d / Pi
}

// Returns the Smith masking of one direction at cosine `nx` for GGX.
func smithMasking(nx, alpha: f32)->f32
{
    let a2 = alpha * alpha
    return 2 * nx / (nx + Swag.sqrt(a2 + (1 - a2) * nx * nx))
}

// Returns the height-correlated Smith visibility, the denominator of the specular term included.
func smithVisibility(nl, nv, alpha: f32)->f32
{
    let a2 = alpha * alpha
    let gv = nl * Swag.sqrt(nv * nv * (1 - a2) + a2)
    let gl = nv * Swag.sqrt(nl * nl * (1 - a2) + a2)
    return 0.5 / Swag.max(gv + gl, 1e-6)
}

// Samples a half vector of the GGX distribution of normals visible from `v`, in the tangent frame where the normal is +Z
// (Heitz 2018), for two numbers from 0 to 1.
func sampleVisibleNormal(v: F32x3, alpha: f32, u: F32x2)->F32x3
{
    let vh   = normalize([alpha * v.x, alpha * v.y, v.z])
    let len2 = vh.x * vh.x + vh.y * vh.y
    let t1   = len2 > 0 ? cast(F32x3, [-vh.y, vh.x, 0]) * (1 / Swag.sqrt(len2)) : cast(F32x3, [1, 0, 0])
    let t2   = Swag.vecCross(vh, t1)
    let r    = Swag.sqrt(u.x)
    let phi  = 2 * Pi * u.y
    let p1   = r * Swag.cos(phi)
    let s    = 0.5 * (1 + vh.z)
    let p2   = (1 - s) * Swag.sqrt(1 - p1 * p1) + s * (r * Swag.sin(phi))
    let nh   = p1 * t1 + p2 * t2 + Swag.sqrt(Swag.max(0, 1 - p1 * p1 - p2 * p2)) * vh
    return normalize([alpha * nh.x, alpha * nh.y, Swag.max(0, nh.z)])
}

// Returns the direction of a ray that hits a surface of normal `n` along `v`, reflected.
func reflect(v, n: F32x3)->F32x3 => v - 2 * Swag.vecDot(n, v) * n

// Samples a direction reflected by a surface toward `v`.
//
// The finite density used to weight glossy samples must not spread a perfect mirror over a different cone each frame. The
// G-buffer already includes the roughness of unresolved geometry and normal maps.
func sampleReflectionDirection(surface: *const GBufferSample, v: F32x3, minAlpha: f32, cell: S32x2, frame, stream: u32)->F32x3
{
    let n = surface.normal
    if surface.roughness == 0
    {
        return reflect(-v, n)
    }

    let basis = TangentFrame.of(n)
    let alpha = Swag.max(surface.roughness * surface.roughness, minAlpha)
    let local = sampleVisibleNormal(basis.toLocal(v), alpha, reflectionNoise(cell, frame, stream))
    return reflect(-v, basis.toWorld(local))
}

// Returns the density of a reflected direction drawn by [[sampleVisibleNormal]], per solid angle.
func visibleNormalDensity(nv, nh, alpha: f32)->f32
{
    return ggxDistribution(nh, alpha) * smithMasking(nv, alpha) / (4 * Swag.max(nv, 1e-4))
}

// Samples a direction of the cosine-weighted hemisphere around +Z.
func sampleCosine(u: F32x2)->F32x3
{
    let r   = Swag.sqrt(u.x)
    let phi = 2 * Pi * u.y
    return [r * Swag.cos(phi), r * Swag.sin(phi), Swag.sqrt(Swag.max(0, 1 - u.x))]
}

// Where a ray through the hierarchical depth stopped.
struct TraceResult
{
    hit:         bool
    position:    F32x3     // Texture coordinates and stored depth.
    texel:       S32x2
    storedDepth: f32
    roughness:   f32
    metallic:    f32
}

// Returns the parameter along `direction` where the ray from `origin` leaves the cell `cell` of a level whose cells span
// `cellSize` texture units.
func cellExit(origin, direction, cell, cellSize: F32x2)->f32
{
    let boundary = (cell + Swag.vecSelect(direction >= 0, splat2(1), splat2(0))) * cellSize
    let t        = Swag.vecSelect(direction == 0, splat2(1e30), (boundary - origin) / direction)
    return Swag.min(t.x, t.y)
}

// The images that a hierarchical depth ray reads.
struct DepthImages
{
    pyramid: Sampled     // Nearest and farthest stored depth of the texels that each one covers.
    depth:   Sampled
    normals: Sampled     // None to accept a hit on the back of a surface.
    levels:  s32
}

// Walks a ray through the hierarchical depth.
//
// The first level of the pyramid is half the size of the next power of two above the full-resolution image, so texel `c` of
// level `l` covers texels `c * 2^(l+1)` to `(c + 1) * 2^(l+1) - 1` of the image exactly; texels past the image repeat its
// edge.
//
// A ray is a segment in the space of texture coordinates and stored depth, where a straight line of the world stays straight.
// The tracer climbs to coarser levels while the ray passes in front of the nearest depth of its cell, and descends where it
// may meet a surface; on the finest level a crossing within `thickness` of the surface's view depth is a hit.
func traceHierarchicalDepth(view: *const ScreenView, images: DepthImages, ray: ScreenRay, worldDirection: F32x3, thickness: f32, maxIterations: s32)->TraceResult
{
    let origin    = ray.start
    let direction = ray.end - origin
    let size      = view.viewport.xy
    var result    = TraceResult{position: origin, roughness: 1}

    // Cells of level l span 2^(l+1) texels of the image. Cross by a small fraction of a pixel, even for near-plane projections
    // thousands of pixels beyond the viewport, and allow for rounding in normalized coordinates.
    let texelUv = view.viewport.zw
    let travel  = Swag.abs(direction.xy) * size
    let advance = Swag.max(0.001, Swag.max(size.x, size.y) * 4.76837158e-7) / Swag.max(Swag.max(travel.x, travel.y), 1e-8)

    // Leave the starting texel, so the ray does not hit the surface it starts on. Then begin at the coarsest level: empty
    // regions are skipped in large steps, and the walk descends only where the ray can meet geometry.
    var t     = cellExit(origin.xy, direction.xy, Swag.floor(origin.xy * size), texelUv) + advance
    var level = images.levels - 1
    var i     = 0_s32
    while i < maxIterations and level >= 0
    {
        i += 1
        if t > 1
        {
            return result
        }

        var position = origin + direction * t
        if Swag.vecAny(position.xy < 0) or Swag.vecAny(position.xy >= 1)
        {
            return result
        }

        let cellSize = texelUv * cast(f32, 2_s32 << cast(u32, level))
        let cell     = Swag.floor(position.xy / cellSize)
        let nearest  = images.pyramid.fetch(cast(S32x2, cell), level).x
        let exitT    = cellExit(origin.xy, direction.xy, cell, cellSize)
        if position.z < nearest
        {
            // In front of everything in the cell: go to where the ray reaches the nearest depth, or leave the cell, whichever
            // comes first.
            let planeT = direction.z > 0 ? (nearest - origin.z) / direction.z : 1e30_f32
            if planeT < exitT
            {
                t     = Swag.max(planeT, t)
                level -= 1
            }
            else
            {
                t     = exitT + advance
                level = Swag.min(level + 1, images.levels - 1)
            }
        }
        else
        {
            level -= 1
        }

        if level < 0
        {
            // Descending to the finest texel can advance to its depth plane past the end of the finite ray. Recheck before
            // treating that plane as a hit.
            if t > 1
            {
                return result
            }

            // On the finest texel: a hit when the ray is behind the surface by less than its thickness, else continue past the
            // texel. The final cell may extend beyond the real viewport into the padding of the pyramid.
            position = origin + direction * t
            let pixel = position.xy * size
            if Swag.vecAny(pixel < 0) or Swag.vecAny(pixel >= size)
            {
                return result
            }

            let texel      = cast(S32x2, pixel)
            let stored     = images.depth.fetch(texel).x
            let sceneDepth = view.linearDepth(stored)
            let rayDepth   = view.linearDepth(position.z)
            let reach      = view.reach(sceneDepth)
            if rayDepth >= sceneDepth - 1e-4 * reach and rayDepth <= sceneDepth + reach * thickness
            {
                // The history shows the camera-facing side of this surface. A ray reaching its back cannot reuse that light; keep
                // marching within the same step budget.
                var surface = GBufferSample{roughness: 1}
                if images.normals.exists()
                {
                    surface = readGBuffer(images.normals, texel)
                }

                if not images.normals.exists() or Swag.vecDot(surface.normal, worldDirection) < 0
                {
                    return {true, position, texel, stored, surface.roughness, surface.metallic}
                }
            }

            t     = cellExit(origin.xy, direction.xy, Swag.floor(position.xy * size), texelUv) + advance
            level = 0
        }
    }

    return result
}

// Returns how much a screen-space result at texture coordinates `uv` is trusted near the border of the image, fading to zero
// over `margin` of it.
func borderFade(uv: F32x2, margin: f32)->f32
{
    let distance = Swag.min(uv, 1 - uv)
    return clamp(Swag.min(distance.x, distance.y) / margin, 0.0_f32, 1.0_f32)
}

// Returns a view depth as the half-float guides of the receivers hold it.
//
// They stay linear nearby. Compressing only the far range extends the guide to 16 million units with a relative error below
// 0.1 percent.
func encodeGuideDepth(depth: f32)->f32 => depth <= 256 ? depth : Swag.min(16 * Swag.sqrt(depth), 65504)

// Returns the view depth that a guide holds.
func decodeGuideDepth(guide: f32)->f32 => guide <= 256 ? guide : guide * guide / 256
