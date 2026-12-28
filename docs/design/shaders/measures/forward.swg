// The vertex stage of the G-buffer pass of Prism, from `forward.vert` and `prelude.glsl`, whose comments explain it.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias U32x4  = #simd [4] u32
alias Matrix = [4] F32x4     // Columns, for column vectors

struct FrameRecord
{
    viewProjection, inverseViewProjection: Matrix
    cameraPosition, lightDirection, lightColor, exposure, viewport:               F32x4
    screenTextures, contactShadows, emissiveLighting, indirectOcclusion, glassTextures, glassExit: U32x4
    transmissionDepth, transparentLayers, fogVolume: U32x4
    fogView: F32x4
    unjitteredViewProjection, previousViewProjection, environmentRotation:        Matrix
    environmentParams: F32x4
    environmentMaps, environmentSamplers, transmissionSource, previousTransforms: U32x4
}

struct DrawRecord
{
    model:        Matrix
    normalMatrix: [3] F32x4
    deformation:  U32x4
}

struct ForwardPush
{
    lightData, drawTable, materialTable, drawIndex, materialIndex, probeVolume, probeData: u32
    levelFade, casterOffset: f32
    drawSlots, frameRecord, visibilityDraw: u32
}

struct ForwardInput
{
    position: F32x3
    normal:   F32x3
    texCoord: F32x2
    tangent:  F32x4
}

struct ForwardVertex
{
    #[Swag.Shader.StrictPosition]
    position:      F32x4
    worldPosition: F32x3
    worldNormal:   F32x3
    worldTangent:  F32x4
    texCoord:      F32x2
    #[Swag.Shader.Smooth(8)]
    currentClip:  F32x4
    previousClip: F32x4
    #[Swag.Shader.Flat(14)]
    visibilityDraw: u32
    drawInstance:   u32
}

func splat(x: f32)->F32x4 => [x, x, x, x]

// Each step rounds once, so that every stage that calls it finds the same place.
func place(m: Matrix, v: F32x3)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat(v.z), m[3])
    let second = Swag.fusedMulAdd(m[1], splat(v.y), first)
    return Swag.fusedMulAdd(m[0], splat(v.x), second)
}

func transform(m: Matrix, v: F32x4)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat(v.z), m[3] * v.w)
    let second = Swag.fusedMulAdd(m[1], splat(v.y), first)
    return Swag.fusedMulAdd(m[0], splat(v.x), second)
}

func rotate(m: Matrix, v: F32x3)->F32x3 => m[0].xyz * v.x + m[1].xyz * v.y + m[2].xyz * v.z
func isZero(v: F32x3)->bool => v.x == 0 and v.y == 0 and v.z == 0

func drawNormal(draw: DrawRecord, normal: F32x3)->F32x3
{
    let a = draw.normalMatrix[0].xyz
    let b = draw.normalMatrix[1].xyz
    let c = draw.normalMatrix[2].xyz
    let transformed = a * normal.x + b * normal.y + c * normal.z
    if draw.normalMatrix[0].w == 0 and isZero(transformed)
    {
        // For a flattened surface an authored normal can vanish. Use the surviving plane.
        var axis = dot(a, a) >= dot(b, b) ? a : b
        axis = dot(axis, axis) >= dot(c, c) ? axis : c
        return isZero(axis) ? [0, 1, 0] : axis
    }

    return transformed
}

#[Swag.Shader.Vertex]
func forwardVertex(#[Swag.Shader.StageInput] input: ForwardInput, push: ForwardPush)->ForwardVertex
{
    var instance = push.drawIndex
    if push.drawSlots != 0
    {
        instance = Shader.buffer!{u32}(0, 2, push.drawSlots)[push.drawIndex + Shader.instanceIndex()]
    }

    let frame = Shader.buffer!{FrameRecord}(0, 2, push.frameRecord)
    let draw  = Shader.buffer!{DrawRecord}(0, 2, push.drawTable)[instance]

    // The depth passes compute the position with the same code.
    var world, clip: F32x4
    #[Swag.StrictFloat]
    {
        world = place(draw.model, input.position)
        clip  = transform(frame.viewProjection, world)
    }

    var result: #returntype
    result.worldPosition = world.xyz
    result.worldNormal   = drawNormal(draw, input.normal)
    let tangent    = rotate(draw.model, input.tangent.xyz)
    let handedness = draw.normalMatrix[1].w < 0 ? -input.tangent.w : input.tangent.w
    result.worldTangent   = [tangent.x, tangent.y, tangent.z, handedness]
    result.texCoord       = input.texCoord
    result.position       = clip
    result.visibilityDraw = push.visibilityDraw + Shader.instanceIndex()
    result.drawInstance   = instance
    result.currentClip    = transform(frame.unjitteredViewProjection, world)

    let previous = Shader.buffer!{Matrix}(0, 2, frame.previousTransforms.x)
    result.previousClip = transform(frame.previousViewProjection, place(previous[instance], input.position))
    return result
}

func dot(a, b: F32x3)->f32 => a.x * b.x + a.y * b.y + a.z * b.z
