#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The fragment stages of the forward passes that store a surface without its light.

// Returns the reader of the material of a draw at a fragment.
func materialReader!{Key: u64, Options: u64}(input: *const SurfaceVertex!{Key, Options}, push: *const ForwardPush, frame: *const FrameConstants)->MaterialReader
{
    var texCoords: [4] F32x2 = [input.texCoord, input.texCoord, input.texCoord, input.texCoord]
    #static if SurfaceKey{Key}.extraSets() != 0
    {
        for i in (SurfaceKey{Key}).extraSets()
        {
            texCoords[i + 1] = input.texCoords[i]
        }
    }

    var color = splat4(1)
    #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
    {
        color = input.color
    }

    let material = ref bufferAt!{MaterialConstants}(push.materialTable)[push.material]
    return {{Key}, {Options}, material, push.materialTable, frame.viewport.w, texCoords, color}
}

// Keeps the pixels of a draw in the crossfade between two levels of detail.
//
// Both levels are drawn, and an ordered dither of 8 by 8 pixels, fixed on the screen, gives each pixel to one of them, the incoming one
// where its threshold is below the fade. Every pass of the camera discards the same pixels.
func clipLevelFade(fade: f32)
{
    if fade == 0
    {
        return
    }

    let p         = cast(U32x2, Swag.Shader.fragmentPosition().xy) & 7
    let xy        = p.x ^ p.y
    let rank      = (xy & 1) << 5 | (p.y & 1) << 4 | (xy & 2) << 2 | (p.y & 2) << 1 | (xy & 4) >> 1 | (p.y & 4) >> 2
    let threshold = (cast(f32, rank) + 0.5) / 64
    if fade > 0 ? threshold >= fade : threshold < -fade
    {
        // The derivatives and the levels of the neighbors still need the fragment.
        Swag.Shader.demoteFragment()
    }
}

// Returns the normal of the triangle of a fragment, on the side of its front face: glTF requires a flat shading without normals.
func faceNormal(frame: *const FrameConstants, place: F32x3)->F32x3
{
    let face = normalize(Swag.vecCross(Swag.Shader.dFdx(place), Swag.Shader.dFdy(place)))
    return (Swag.vecDot(face, frame.towardCamera(place)) < 0) == Swag.Shader.isFrontFacing() ? -face : face
}

// Returns the draw and the face of a fragment, then its triangle, as a visibility buffer stores them. Zero marks a pixel that no draw
// covers: positions are stored plus one, above the bit of the face.
private func identity(draw: u32)->U32x2 => [(draw + 1) << 1 | (Swag.Shader.isFrontFacing() ? 1_u32 : 0), Swag.Shader.primitiveIndex()]

// Stores the depth of opaque surfaces, which need nothing else.
#[Swag.Shader.Fragment]
func keepDepth() {}

// Stores the depth of the surfaces that a mask cuts, and of the panes behind the nearest ones, whose depth another image has.
#[Swag.Shader.Fragment]
func cutDepth!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)
{
    let push  = ref given
    let key   = SurfaceKey{Key}
    let frame = frameAt(push.frame)
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    if (SurfaceOptions{Options}).pass() == .TransmissionDepth and frame.transmissionDepth.z != 0
    {
        let at = Swag.Shader.fragmentPosition()
        if at.z <= fetchTexel(frame.transmissionDepth.z, cast(S32x2, at.xy)).x
        {
            Swag.Shader.demoteFragment()
        }
    }

    if key.alphaMode() == .Mask
    {
        let reader = materialReader!{Key, Options}(ref input, push, frame)
        let color = reader.baseColor!{SurfaceOptions{Options}.has(SurfaceOptions.VirtualTextureFeedback)}(frame.virtualTextureFeedback, partition: 1)
        if color.w < reader.alphaCutoff()
        {
            Swag.Shader.discardFragment()
        }
    }
}

// Stores the depth of the surfaces that a mask cuts in several samples. The coverage switches at the cutoff over about one pixel, so
// that masked edges are smooth.
#[Swag.Shader.Fragment]
func coverDepth!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push = ref given
    if (SurfaceKey{Key}).has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    let reader = materialReader!{Key, Options}(ref input, push, frameAt(push.frame))
    let alpha  = reader.baseColor().w
    return [0, 0, 0, (alpha - reader.alphaCutoff()) / Swag.max(Swag.Shader.fwidth(alpha), 1e-4) + 0.5]
}

// Stores which triangle of which draw covers each pixel.
#[Swag.Shader.Fragment]
func identifySurface!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->U32x2
{
    let push = ref given
    let key  = SurfaceKey{Key}
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    if key.alphaMode() == .Mask
    {
        let reader = materialReader!{Key, Options}(ref input, push, frameAt(push.frame))
        if reader.baseColor().w < reader.alphaCutoff()
        {
            Swag.Shader.discardFragment()
        }
    }

    return identity(input.visibilityDraw)
}

// The W lane is otherwise one in a picking pass. This mode asks the same raster for the bake payload.
const ImpostorCaptureFlag = 2.0_f32

// Stores the depth and the instance of the nearest visible surface, for the picking. Two exact halves of 16 bits keep the slot of the
// instance through float attachments.
#[Swag.Shader.Fragment]
func pickSurface!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push = ref given
    let key  = SurfaceKey{Key}
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    let frame   = frameAt(push.frame)
    let capture = frame.cameraPosition.w == ImpostorCaptureFlag
    if key.alphaMode() != .Opaque or capture
    {
        var reader = materialReader!{Key, Options}(ref input, push, frame)
        let base   = reader.baseColor()
        if key.alphaMode() == .Mask ? base.w < reader.alphaCutoff() : key.alphaMode() != .Opaque and base.w <= 0
        {
            Swag.Shader.discardFragment()
        }

        if capture
        {
            let front  = Swag.Shader.isFrontFacing()
            let normal = key.has(SurfaceKey.FlatNormals) ? faceNormal(frame, input.place) : input.normal
            reader.isFront = front
            let shape   = surfaceFrame(normal, input.tangent, front)
            let core    = reader.core(ref shape, base.xyz, input.place, frame, push.drawTable, input.instance)
            let encoded = encodeOctahedral(core.normal)

            // Store the three sRGB bytes exactly in a float. Zero in W marks an empty texel.
            let srgb   = encodeSrgb(clamp(core.baseColor, splat3(0), splat3(1)))
            let color  = cast(U32x3, Swag.round(srgb * 255))
            let packed = color.x | color.y << 8 | color.z << 16
            return [Swag.Shader.fragmentPosition().z, encoded.x, encoded.y, cast(f32, packed + 1)]
        }
    }

    return [Swag.Shader.fragmentPosition().z, cast(f32, input.instance & 0xFFFF), cast(f32, input.instance >> 16), 1]
}

// What the screen-space passes read of a surface.
struct SurfaceRecord!{Key: u64, Options: u64}
{
    surface: F32x4     // Octahedral normal, perceptual roughness, metallic.
    motion:  F32x4     // Since the previous frame, in texture units; logarithm of the previous view depth; share of the history to drop.

    #static if SurfaceOptions{Options}.has(SurfaceOptions.Reflectance)
    {
        #[Swag.Shader.Smooth(2)]
        reflectance: F32x4     // Diffuse albedo, then what the diffuse light can expect of the surface.
    }

    #static if SurfaceOptions{Options}.hasIdentity({Key})
    {
        #[Swag.Shader.Flat(3)]
        visibility: U32x2
    }
}

// What the G-buffer keeps of a material.
struct SurfaceGuides
{
    surface: F32x4     // Octahedral normal, perceptual roughness, metallic.

    #[Swag.Shader.Smooth(2)]
    reflectance: F32x4     // Diffuse albedo, then what the diffuse light can expect of the surface.
}

// Returns what the screen-space passes read of an evaluated material.
func surfaceGuides(reader: *const MaterialReader, core: *const SurfaceCore)->SurfaceGuides
{
    let isUnlit = reader.key.has(SurfaceKey.Unlit)
    let packed  = encodeOctahedral(core.normal)
    var result: #returntype
    result.surface = [packed.x, packed.y, isUnlit ? 1 : core.roughness, isUnlit ? 0 : core.metallic]
    if not isUnlit
    {
        let through = reader.transmission()
        let spread  = (reader.material.surfaceFlags & 4) != 0 ? 0.0_f32 : reader.diffuseTransmission()
        let albedo  = core.baseColor * (1 - core.metallic) * (1 - core.f0 * core.specular) * ((1 - through) * (1 - spread))

        // Hits on an emitter need the light of the previous frame, which includes its own emission. The full alpha tells the compact
        // receiver of ReSTIR a standard dielectric: another Fresnel term needs the record of the material, but still accepts probes.
        // 255 and 254 are for an opaque reflection, 253 and 252 for a diffuse lobe behind.
        let isStandard = core.specular == 1 and Swag.vecAll(Swag.abs(core.f0 - 0.04) <= 1e-6)
        let eligible   = ((isStandard ? 255.0_f32 : 254.0) - (spread > 0 ? 2.0_f32 : 0.0)) / 255
        result.reflectance = withAlpha(albedo, Swag.vecAny(reader.emission(core) > 0) ? 0 : eligible)
    }

    return result
}

// Returns how far a point moved on the screen since the previous frame, from its clip position `now` and the one `before`, both
// without jitter.
private func surfaceMotion(now, before: F32x4, material: *const MaterialConstants, frame: *const FrameConstants)->F32x4
{
    // Share of the history that the temporal resolves drop where a surface shows a view: most of it, so that the content of the view
    // leaves no trail, but not all, so that the jitter of its edges still resolves a little.
    const ViewReactive = 0.9_f32

    // W is the view depth of the place where the skinned or morphed point was, or Z gives it in an orthographic view. The current point
    // cannot give it, so it is kept with the motion.
    let depth      = frame.lens.w == 0 ? before.w : frame.lens.z + (before.z * 0.5 + 0.5) * frame.lens.w
    let wasVisible = depth > 0
    let velocity   = wasVisible ? (now.xy / now.w - before.xy / before.w) * 0.5 : splat2(0)

    // The lit copy keeps this mark with the new color for screen rays in the next frame.
    let publication  = material.imagePublication
    let previous     = frame.imagePublications.xy
    let hasImageEdit = publication.y > previous.y or (publication.y == previous.y and publication.x > previous.x)
    let reactive     = hasImageEdit ? 1.0_f32 : (cast #bit (u32, material.emissive.w) != 0 ? ViewReactive : 0)
    return [velocity.x, velocity.y, wasVisible ? Swag.log2(depth) : -65504, reactive]
}

// What the G-buffer pass writes of a surface whose material the resolve of the visibility buffer evaluates.
struct MotionRecord
{
    #[Swag.Shader.Smooth(1)]
    motion: F32x4

    #[Swag.Shader.Flat(3)]
    visibility: U32x2
}

// Stores which triangle of which draw covers each pixel, and how far it moved.
#[Swag.Shader.Fragment]
func recordMotion!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->MotionRecord
{
    let push   = ref given
    let frame  = frameAt(push.frame)
    let reader = materialReader!{Key, Options}(ref input, push, frame)
    if (SurfaceKey{Key}).alphaMode() == .Mask and reader.baseColor().w < reader.alphaCutoff()
    {
        Swag.Shader.discardFragment()
    }

    return {surfaceMotion(input.currentClip, input.previousClip, reader.material, frame), identity(input.visibilityDraw)}
}

// Fills the G-buffer: the shading normal, the roughness and the metallic of the surface, and how far it moved on the screen since the
// previous frame.
#[Swag.Shader.Fragment]
func recordSurface!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->SurfaceRecord!{Key, Options}
{
    let push    = ref given
    let key     = SurfaceKey{Key}
    let options = SurfaceOptions{Options}
    let frame   = frameAt(push.frame)
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    let isFront = Swag.Shader.isFrontFacing()
    let normal  = key.has(SurfaceKey.FlatNormals) ? faceNormal(frame, input.place) : input.normal
    var reader  = materialReader!{Key, Options}(ref input, push, frame)
    reader.isFront = isFront
    reader.applyParallax(normal, input.tangent, frame.towardCamera(input.place))
    let baseColor = reader.baseColor()
    if key.alphaMode() == .Mask and baseColor.w < reader.alphaCutoff()
    {
        // The levels of the maps in the rest of the quad still need this fragment.
        Swag.Shader.demoteFragment()
    }

    let shape  = surfaceFrame(normal, input.tangent, isFront)
    let core   = reader.core(ref shape, baseColor.xyz, input.place, frame, push.drawTable, input.instance)
    let guides = surfaceGuides(ref reader, ref core)
    var result: #returntype
    result.surface = guides.surface
    #static if SurfaceOptions{Options}.has(SurfaceOptions.Reflectance)
    {
        result.reflectance = guides.reflectance
    }

    #static if SurfaceOptions{Options}.hasIdentity({Key})
    {
        result.visibility = identity(input.visibilityDraw)
    }

    if frame.exposure.w > 0
    {
        let code = input.clusterTag == 0 ? 0_u32 : 1_u32 + ((input.clusterTag >> 1) % 1023_u32)
        result.surface = [guides.surface.x, guides.surface.y, cast(f32, code) / 1023, 1]
    }

    result.motion = surfaceMotion(input.currentClip, input.previousClip, reader.material, frame)
    return result
}
