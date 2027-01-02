#global internal
#global namespace Shading

// What the forward passes draw: the placement of the vertices, and what they give to the fragments.
//
// `Key` holds the bits of [[Prism.ShaderKey]] that change the code, and `Options` the ones of [[SurfaceOptions]].

// The passes that draw a surface, with the values of [[Prism.ShadingPass]].
enum SurfacePass: u32
{
    Depth
    Opaque
    Transparent
    Shadow
    GBuffer
    ShadowFilter
    Picking
    TransmissionDepth
    AlphaCapture
    Visibility
    VisibilityResolve
}

// What a variant depends on beside its key.
struct SurfaceOptions
{
    bits: u64     // The [[SurfacePass]], then the bits below.
}

impl SurfaceOptions
{
    const Fallback     = 0x10_u64     // The neutral variant, which finds the maps in the record of the material.
    const Reflectance  = 0x20_u64     // The G-buffer has a third image.
    const Lights       = 0x40_u64     // The light data of the frame lights the surface.
    const PunctualOnly = 0x80_u64     // Its lights have no size, and the environment no intensity.
    const NoShadowMaps = 0x100_u64
    const PointsOnly   = 0x200_u64     // All its lights are points.
    const Probes       = 0x400_u64     // A volume of probes covers a part of the scene.

    // Thin casters filter the light in the shadow maps.
    const FilteredShadows = 0x800_u64

    // The pass asks for the pages of the virtual shadow maps that its surfaces read.
    const MarksPages = 0x1000_u64

    const Deformed    = 0x2000_u64     // The vertices have joints, which move them.
    const DoubleSided = 0x4000_u64     // The back faces of the clusters are drawn too.
    const Paged       = 0x8000_u64     // The clusters are packed pages.
    const SunOnly     = 0x10000_u64    // A single directional light with classic shadow maps.
    const VirtualTextureFeedback = 0x20000_u64 // The shading pass can record missing virtual pages.
    const StoresLight = 0x40000_u64    // The captured surface is kept for the shared lighting too.
    const Relief      = 0x80000_u64    // The material blends terrain layers, or has a parallax height.
    const Wind        = 0x100000_u64   // The resolve bends the vertices of a mesh that answers to the wind.

    mtd const pass()->SurfacePass => cast #bit (SurfacePass, cast(u32, .bits & 15))
    mtd const has(bit: u64)->bool => (.bits & bit) != 0

    // Reports whether the pass only draws the depth of opaque surfaces.
    mtd const isBare(key: SurfaceKey)->bool => not HasMaterialDisplacement and .pass() == .Shadow and key.alphaMode() == .Opaque

    // Reports whether the wind can bend the vertices. The resolve places three of them in each pixel, where the longer code costs its
    // registers even to the surfaces that stay still: it has a variant of its own. The other passes find out from the draw.
    mtd const mayBend()->bool => .pass() != .VisibilityResolve or .has(Wind)

    // Reports whether the pass draws the surfaces that let light through, over the opaque ones.
    mtd const isBlended()->bool => .pass() == .Transparent or .pass() == .AlphaCapture

    mtd const isShadow()->bool  => .pass() == .Shadow or .pass() == .ShadowFilter
    mtd const hasMotion()->bool => .pass() == .GBuffer
    mtd const hasIdentity(key: SurfaceKey)->bool => .pass() == .Visibility or (.pass() == .GBuffer and key.has(SurfaceKey.CapturesVisibility))
}

enum SurfaceAlpha: u32
{
    Opaque
    Mask
    Blend
}

// The bits of a [[Prism.ShaderKey]].
struct SurfaceKey
{
    bits: u64
}

impl SurfaceKey
{
    const FeatureShift  = 20_u64
    const AlphaShift    = 32_u64
    const ExtraSetShift = 35_u64

    // The features of the material.
    const Unlit               = 1_u64 << 20
    const Ior                 = 1_u64 << 21
    const Specular            = 1_u64 << 22
    const Clearcoat           = 1_u64 << 23
    const Sheen               = 1_u64 << 24
    const Transmission        = 1_u64 << 25
    const Volume              = 1_u64 << 26
    const Iridescence         = 1_u64 << 27
    const Anisotropy          = 1_u64 << 28
    const Dispersion          = 1_u64 << 29
    const DiffuseTransmission = 1_u64 << 30
    const TextureTransform    = 1_u64 << 31

    const VertexColor             = 1_u64 << 34
    const AlphaToCoverage         = 1_u64 << 39
    const FlatNormals             = 1_u64 << 44
    const LevelFade               = 1_u64 << 46
    const SharedTransmissionColor = 1_u64 << 48
    const Dielectric              = 1_u64 << 49
    const SharedOcclusion         = 1_u64 << 50     // The occlusion is in the red channel of the metallic and roughness map.
    const ViewTextures            = 1_u64 << 52
    const SurfaceLayers           = 1_u64 << 59
    const Fiber                   = 1_u64 << 60
    const CapturesVisibility      = 1_u64 << 63

    // The resolve of the visibility buffer reads the normal and the roughness that the G-buffer recorded with its draws.
    const RecordedNormal = 1_u64 << 58

    mtd const has(bit: u64)->bool           => (.bits & bit) != 0
    mtd const hasMap(map: SurfaceMap)->bool => (.bits & (1_u64 << cast(u64, cast(u32, map)))) != 0
    mtd const alphaMode()->SurfaceAlpha     => cast #bit (SurfaceAlpha, cast(u32, (.bits >> AlphaShift) & 3))
    mtd const extraSets()->u64              => (.bits >> ExtraSetShift) & 3
}

// The vertex of a mesh.
struct SurfaceInput!{Key: u64, Options: u64}
{
    #[Swag.Shader.Smooth(0)]
    position: F32x3
    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        normal:   F32x3
        texCoord: F32x2
        tangent:  F32x4

        #static if SurfaceKey{Key}.extraSets() != 0
        {
            texCoords: [SurfaceKey{Key}.extraSets()] F32x2
        }

        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            #[Swag.Shader.Smooth(7)]
            color: F32x4
        }
    }

    #static if SurfaceOptions{Options}.has(SurfaceOptions.Deformed)
    {
        #[Swag.Shader.Smooth(8)]
        joints:  F32x4
        weights: F32x4
    }
}

// What a vertex gives to the fragments.
struct SurfaceVertex!{Key: u64, Options: u64}
{
    // The passes that test for the depth of another one find the same bits.
    #[Swag.Shader.StrictPosition]
    position: F32x4

    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        #[Swag.Shader.Smooth(0)]
        place:    F32x3     // In the world.
        normal:   F32x3
        tangent:  F32x4     // Then the side of the bitangent.
        texCoord: F32x2

        #static if SurfaceKey{Key}.extraSets() != 0
        {
            texCoords: [SurfaceKey{Key}.extraSets()] F32x2
        }

        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            #[Swag.Shader.Smooth(7)]
            color: F32x4
        }

        #static if SurfaceOptions{Options}.hasMotion()
        {
            #[Swag.Shader.Smooth(8)]
            currentClip:  F32x4     // Without jitter, in this frame then in the previous one.
            previousClip: F32x4
            #[Swag.Shader.Flat(13)]
            clusterTag: u32     // Stable page signature, zero for conventional geometry.
        }

        #static if SurfaceOptions{Options}.hasIdentity({Key})
        {
            #[Swag.Shader.Flat(14)]
            visibilityDraw: u32     // Position of the draw in the pass, past the first instance of an instanced draw.
        }

        #[Swag.Shader.Flat(15)]
        instance: u32
    }
}

// The transforms and the deformation of a draw.
struct DrawConstants
{
    model:       Columns4x4
    normals:     [3] F32x4     // Columns. In W: one plus local displacement (zero for a singular transform), the side of the tangent frame, and the bits of the baked irradiance index plus one.
    deformation: U32x4         // First joint element, joint count, first weight element, weight count.
    wind:        F32x4         // Base height, inverse height, bend of the branches, flutter of the leaves.
    object:      F32x4         // Bounds center in world space, then authored instance random.
}

#assert(#sizeof(DrawConstants) == DrawRecordVectors * #sizeof(F32x4))

func drawRecordAt(binding, slot: u32)->*const DrawConstants
{
    #static if HasDrawRecordPages
    {
        let location = drawRecordLocation(binding, slot)
        return ref bufferAt!{DrawConstants}(location.x)[location.y]
    }
    else
    {
        return ref bufferAt!{DrawConstants}(binding)[slot]
    }
}

private func isZero(v: F32x3)->bool => Swag.vecAll(v == 0)

impl DrawConstants
{
    // Returns the atlas binding plus one, or zero without one.
    mtd const irradiance()->u32 => cast #bit(u32, .normals[2].w)

    // Returns the normal of a vertex in the world.
    mtd const normal(local: F32x3)->F32x3
    {
        let a     = .normals[0]
        let b     = .normals[1].xyz
        let c     = .normals[2].xyz
        let moved = a.xyz * local.x + b * local.y + c * local.z
        if a.w == 0 and isZero(moved)
        {
            // For a flattened surface an authored normal can vanish. Use the surviving plane.
            var axis = Swag.vecDot(a.xyz, a.xyz) >= Swag.vecDot(b, b) ? a.xyz : b
            axis = Swag.vecDot(axis, axis) >= Swag.vecDot(c, c) ? axis : c
            return isZero(axis) ? cast(F32x3, [0, 1, 0]) : axis
        }

        return moved
    }
}

// Each step rounds once, so that every stage that calls these two finds the same place.
func strictPlace(m: Columns4x4, v: F32x3)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat4(v.z), m[3])
    let second = Swag.fusedMulAdd(m[1], splat4(v.y), first)
    return Swag.fusedMulAdd(m[0], splat4(v.x), second)
}

func strictTransform(m: Columns4x4, v: F32x4)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat4(v.z), m[3] * v.w)
    let second = Swag.fusedMulAdd(m[1], splat4(v.y), first)
    return Swag.fusedMulAdd(m[0], splat4(v.x), second)
}

// What a vertex stage finds out about the instance that it draws.
struct SurfaceDraw
{
    instance:     u32     // Its draw record.
    visibility:   u32     // The draw, as the visibility buffer names it.
    casterOffset: f32     // Distance in the world that it moves a shadow caster away from the light.
}

impl SurfaceDraw
{
    // Returns the instance that the vertex stage draws.
    func of!{Key: u64, Options: u64}(push: *const ForwardPush)->SurfaceDraw
    {
        let options = SurfaceOptions{Options}
        var result: #returntype
        result.instance = push.drawSlots == 0 ? push.draw : bufferAt!{u32}(push.drawSlots)[push.draw + Swag.Shader.instanceIndex()]
        if options.hasIdentity({Key})
        {
            result.visibility = push.visibilityDraw + Swag.Shader.instanceIndex()
        }

        if options.isShadow()
        {
            // A negative offset marks the indirect draws of a bucket of the GPU cluster cut: the distance of each draw lies that many words
            // after its instance slot.
            result.casterOffset = push.casterOffset
            if push.casterOffset < 0
            {
                result.casterOffset = cast #bit (f32, bufferAt!{u32}(push.drawSlots)[push.draw + cast(u32, -push.casterOffset) + Swag.Shader.instanceIndex()])
            }
        }

        return result
    }
}

// Returns the depth of a shadow caster moved away from the light by `offset`.
//
// A caster drawn at a coarser level of detail than the one of the camera can lie in front of the surface that it stands for by the
// error of its level: it moves that far, the way depth grows in the view, so that it does not shadow the finer receiver that it
// approximates. Changing W too would pull coarse silhouettes away from the joins of cube faces, and change the interpolation of the
// coordinates of cutouts.
private func casterDepth(frame: *const FrameConstants, clip: F32x4, offset: f32)->f32
{
    if offset == 0
    {
        return clip.z
    }

    let x            = frame.viewProjection[0]
    let y            = frame.viewProjection[1]
    let z            = frame.viewProjection[2]
    let depth: F32x3 = [x.z, y.z, z.z]
    let axis:  F32x3 = [x.w, y.w, z.w]
    let scale        = Swag.sqrt(Swag.vecDot(axis, axis))
    if scale == 0
    {
        return clip.z + offset * Swag.sqrt(Swag.vecDot(depth, depth))
    }

    if clip.w <= 0
    {
        return clip.z
    }

    return (clip.z + offset * Swag.vecDot(depth, axis) / scale) * (clip.w / (clip.w + offset * scale))
}

// Places a vertex from its place in the mesh. The G-buffer pass also places it where the previous frame drew it, from its place then, for
// the motion of the surface.
func surfaceVertex!{Key: u64, Options: u64}(input: *const SurfaceInput!{Key, Options}, before: F32x3, push: *const ForwardPush, given: SurfaceDraw)->SurfaceVertex!{Key, Options}
{
    let draw = deref drawRecordAt(push.drawTable, given.instance)
    return placedVertex!{Key, Options}(input, before, push, given, ref draw)
}

// Does the work of [[surfaceVertex]] for a caller that holds the record of the draw: the vertices of one triangle share it.
func placedVertex!{Key: u64, Options: u64}(input: *const SurfaceInput!{Key, Options}, before: F32x3, push: *const ForwardPush, given: SurfaceDraw, draw: *const DrawConstants)->SurfaceVertex!{Key, Options}
{
    let options = SurfaceOptions{Options}
    let frame   = frameAt(push.frame)
    let sways   = options.mayBend() and windReachOf(draw.wind) > 0
    var bend: WindBend
    if sways
    {
        bend = windBend(frame.wind, draw.wind, draw.model, input.position)
    }

    var world, clip: F32x4
    #static if HasMaterialDisplacement
    {
        let material = ref bufferAt!{MaterialConstants}(push.materialTable)[push.material]
        let normal = normalize(draw.normal(input.normal))
        var vertex = MaterialShaderInput{time: frame.materialTime, geometricNormal: normal,
                                         shadingNormal: normal, objectNormal: input.normal, cameraPosition: frame.cameraPosition.xyz,
                                         objectOrigin: draw.model[3].xyz, objectCenter: draw.object.xyz, instanceRandom: draw.object.w,
                                         objectAxisX: draw.model[0].xyz, objectAxisY: draw.model[1].xyz, objectAxisZ: draw.model[2].xyz,
                                         parameters: material.shaderParameters, extraParameters: material.extraShaderParameters,
                                         shaderMapTable: frame.shaderMaps, shaderMapFirst: material.shaderMaps.x,
                                         shaderMapCount: material.shaderMaps.y, vertexColor: splat4(1)}
        vertex.tangent = normalize(turn(draw.model, input.tangent.xyz))
        vertex.bitangent = Swag.vecCross(normal, vertex.tangent) * (draw.normals[1].w < 0 ? -input.tangent.w : input.tangent.w)
        vertex.texCoords[0] = input.texCoord
        #static if SurfaceKey{Key}.extraSets() != 0
        {
            for set in cast(u32, SurfaceKey{Key}.extraSets())
            {
                vertex.texCoords[set + 1] = input.texCoords[set]
            }
        }
        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            vertex.vertexColor = input.color
        }
        for index in ShaderTextureCount
        {
            vertex.textures[index] = material.maps[FirstShaderTexture + index]
        }
    }
    #[Swag.StrictFloat]
    {
        world = strictPlace(draw.model, input.position + bend.offset)
        #static if HasMaterialDisplacement
        {
            vertex.worldPosition = world.xyz
            world = withAlpha(world.xyz + displaceMaterial(ref vertex), 1)
        }
        clip  = strictTransform(frame.viewProjection, world)
    }

    if options.isShadow()
    {
        clip.z = casterDepth(frame, clip, given.casterOffset)
    }

    var result: #returntype
    result.position = clip
    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        #static if not SurfaceOptions{Options}.isShadow()
        {
            if sways and draw.wind.w > 0 and draw.normals[0].w != 0
            {
                let wave = draw.normal(LeafWindWave)
                bend.leafSlope *= flutterSlopeWeight(wave, frame.inverseViewProjection[1].xyz, clip.w, frame.viewport.y)
            }
        }

        // A reflection flips the side of the transformed tangent frame.
        let side = draw.normals[1].w < 0 ? -input.tangent.w : input.tangent.w
        result.place  = world.xyz
        result.normal = draw.normal(sways ? bend.normal(input.normal) : input.normal)
        let tangent = sways ? bend.tangent(input.tangent.xyz) : input.tangent.xyz
        result.tangent  = withAlpha(turn(draw.model, tangent), side)
        result.texCoord = input.texCoord
        result.instance = given.instance

        #static if SurfaceKey{Key}.extraSets() != 0
        {
            result.texCoords = input.texCoords
        }

        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            result.color = input.color
        }

        #static if SurfaceOptions{Options}.hasIdentity({Key})
        {
            result.visibilityDraw = given.visibility
        }

        #static if SurfaceOptions{Options}.hasMotion()
        {
            // Without a table, no instance moved.
            var previous = draw.model
            if frame.previousTransforms.x != 0
            {
                previous = bufferAt!{Columns4x4}(frame.previousTransforms.x)[given.instance]
            }

            let bent     = before + windBend(frame.previousWind, draw.wind, previous, before).offset
            result.clusterTag = 0
            result.currentClip  = transform(frame.unjitteredViewProjection, world)
            var prior = transform(previous, withAlpha(bent, 1)).xyz
            #static if HasMaterialDisplacement
            {
                vertex.worldPosition = prior
                vertex.time = frame.previousMaterialTime
                vertex.objectOrigin = previous[3].xyz
                vertex.objectAxisX = previous[0].xyz
                vertex.objectAxisY = previous[1].xyz
                vertex.objectAxisZ = previous[2].xyz
                prior += displaceMaterial(ref vertex)
            }
            result.previousClip = transform(frame.previousViewProjection, withAlpha(prior, 1))
        }
    }

    return result
}

// Places the vertices of a mesh.
#[Swag.Shader.Vertex]
func placeSurface!{Key: u64, Options: u64}(#[Swag.Shader.StageInput] input: SurfaceInput!{Key, Options}, given: ForwardPush)->SurfaceVertex!{Key, Options}
{
    let push = ref given
    return surfaceVertex!{Key, Options}(ref input, input.position, push, SurfaceDraw.of!{Key, Options}(push))
}
