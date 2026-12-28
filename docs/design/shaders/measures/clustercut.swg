// Prism.GpuClusterCut, from `clustercut.comp` and `lod.glsl`, whose comments explain the method: the three shaders of
// the file are the three variants of the GLSL source.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias S32x2  = #simd [2] s32
alias Matrix = [4] F32x4

struct Push
{
    tables, residency, views, outputs:                  u32
    viewCount, listBase, listCapacity:                  u32
    bucketTable, resetWords, meshRecords:               u32
    occlusion, visibility, visibilityTable, stamp:      u32
    testBase, testCapacity, bucketCount:                u32
    pyramid, samplerIndex, levels:                      u32
    viewWidth, viewHeight, pyramidWidth, pyramidHeight: u32
    cutStamp, frameTable, drawTable:                    u32
    seedBase, seedTable, seedCapacity:                  u32
    step: u32
}

const CutRow           = 65535_u32
const None             = 0xFFFF_FFFF_u32     // No mesh, group, bucket, chunk, gate, draw, bounds or demand
const HeaderWords      = 12_u32
const ShadowPoolTaken  = 6_u32
const SeedsTaken       = 7_u32
const CameraPoolTaken  = 8_u32
const HiddenGroups     = 10_u32
const RevivedGroups    = 11_u32
const VisibilityHeader = 3_u32

const MeshWords    = 9_u32
const GroupWords   = 18_u32
const ClusterWords = 16_u32
const ViewWords    = 56_u32
const BoundWords   = 32_u32
const SeedHeader   = 32_u32
const SeedWords    = 3_u32

// Words of the block of the cut.
const SetupArgs    = 1_u32
const PoolTaken    = 4_u32
const QueueLength  = 5_u32
const WaveBegin    = 6_u32
const WaveEnd      = 7_u32
const WaveArgs     = 8_u32
const QueueArgs    = 11_u32
const PassArgs     = 14_u32
const Removed      = 17_u32
const ConvergeArgs = 20_u32
const ViewTotal    = 23_u32
const GatedSeeds   = 24_u32
const GatedPool    = 25_u32
const PhaseBegin   = 26_u32
const DescendBegin = 27_u32
const Descended    = 28_u32
const BoundDecided = 29_u32
const Undecided    = 30_u32

const PrimitiveWords  = 12_u32
const PrimitiveCamera = 8_u32
const PrimitiveLevels = 9_u32

// Words of the record of a frame.
const FrameRows        = 8_u32
const FrameLodEye      = 24_u32
const FramePixels      = 27_u32
const FrameError       = 28_u32
const FramePool        = 29_u32
const FramePoolWords   = 30_u32
const FrameSeedBits    = 31_u32
const FrameSeedSlot    = 32_u32
const FrameShadows     = 33_u32
const FrameResolved    = 34_u32
const FrameQueue       = 35_u32
const FrameQueueSize   = 36_u32
const FrameCasterPool  = 37_u32
const FrameCasterWords = 38_u32
const FrameCameraRuns  = 39_u32
const FrameGatedPool   = 43_u32

const ShadowWords   = 28_u32
const ShadowBucket  = 22_u32
const ShadowClassic = 23_u32
const ShadowRuns    = 24_u32

// Words of a view, once resolved.
const ResolvedWords   = 76_u32
const ResolvedVisited = 56_u32
const ResolvedBits    = 57_u32
const ResolvedValid   = 58_u32
const ResolvedGate    = 59_u32
const ResolvedLimit   = 60_u32
const ResolvedWanted  = 61_u32
const ResolvedDrawn   = 62_u32
const ResolvedShadow  = 63_u32
const ResolvedLevel   = 64_u32
const ResolvedTexels  = 65_u32
const ResolvedChoice  = 66_u32
const ResolvedMissing = 67_u32
const ResolvedHigh    = 68_u32
const ResolvedLow     = 69_u32
const ResolvedHidden  = 70_u32
const ResolvedDescend = 71_u32
const ResolvedCone    = 72_u32

const ChoiceClusters = 1_u32
const ChoiceClassic  = 2_u32
const ChoicePrefetch = 3_u32
const Unbounded      = 0x8000_0000_u32

const GateWords      = 12_u32
const GateResident   = 1_u32
const GateClassic    = 2_u32
const GateFeedback   = 3_u32
const GateRoom       = 4_u32
const GateOrdinal    = 5_u32
const GateBox        = 6_u32
const GateLevelWords = 4_u32

const FeedbackClassic  = 0_u32
const FeedbackOverflow = 1_u32
const FeedbackRun      = 2_u32
const FeedbackTexels   = 3_u32
const FeedbackLevel    = 4_u32

const EarlyBit = 0x8000_0000_u32

const ShadowFlag   = 1_u32
const ResidentFlag = 2_u32
const DrawFlag     = 4_u32
const MeasureFlag  = 8_u32
const ConeFlag     = 16_u32
const ClassicFlag  = 32_u32

const GroupOcclusion = 2_u32

const LateStep    = 0x80_u32
const DescendStep = 0x40_u32

const ExpandBit    = 0x8000_0000_u32
const HiddenBit    = 0x4000_0000_u32
const CandidateBit = 0x2000_0000_u32
const RevivedBit   = 0x1000_0000_u32
const GroupMask    = 0x0FFF_FFFF_u32

const DepthMargin:  f32 = 1e-6
const RootPriority: f32 = 1e30
const ReachMargin:  f32 = 1e-3

groupshared var RemovedGroups: u32

// ------------------------------------------------------------------------------------------------
// The tables
func cutGroup()->u32           => Shader.workgroupId().y * Shader.workgroupCount().x + Shader.workgroupId().x
func cutIndex()->u32           => cutGroup() * 64 + Shader.localInvocationId().x
func cutRows(groups: u32)->u32 => Swag.max(1_u32, (groups + CutRow - 1) / CutRow)
func bitsOf(value: f32)->u32   => cast #bit (u32, value)
func floatOf(value: u32)->f32  => cast #bit (f32, value)
func splat(value: f32)->F32x3  => [value, value, value]

func at(table, index: u32)->*u32      => ref Shader.buffer!{u32}(0, 2, table)[index]
func word(table, index: u32)->u32     => Shader.buffer!{u32}(0, 2, table)[index]
func float(table, index: u32)->f32    => floatOf(word(table, index))
func vector(table, index: u32)->F32x3 => [float(table, index), float(table, index + 1), float(table, index + 2)]
func row(table, index: u32)->F32x4    => [vector(table, index), float(table, index + 3)]

func matrix(table, index: u32)->Matrix
{
    var result: Matrix
    for i in 4_u32
    {
        result[i] = row(table, index + i * 4)
    }

    return result
}

func blockWord(push: *const Push, field: u32)->u32  => word(push.outputs, push.seedBase + field)
func blockAt(push: *const Push, field: u32)->*u32   => at(push.outputs, push.seedBase + field)
func frameWord(push: *const Push, field: u32)->u32  => word(push.views, push.frameTable + field)
func frameFloat(push: *const Push, field: u32)->f32 => float(push.views, push.frameTable + field)
func resolvedOf(push: *const Push, view: u32)->u32  => frameWord(push, FrameResolved) + view * ResolvedWords
func pageFirstIndex(corner: u32)->u32 => ((corner >> 10) + 16) * 2

func cornerOf(corner: u32, low, high: F32x3)->F32x3
{
    return [(corner & 1) != 0 ? high.x : low.x, (corner & 2) != 0 ? high.y : low.y, (corner & 4) != 0 ? high.z : low.z]
}

func appendDraw(push: *const Push, bucketIndex, indexCount, firstIndex, first, instance, named: u32, offset: f32)->u32
{
    let bucket   = push.bucketTable + bucketIndex * 4
    let capacity = word(push.views, bucket + 3)
    let draw     = Shader.atomicAdd(at(push.outputs, word(push.views, bucket)), 1)
    if draw >= capacity
    {
        return None
    }

    let arguments = word(push.views, bucket + 1) + draw * 5
    deref at(push.outputs, arguments)     = indexCount
    deref at(push.outputs, arguments + 1) = 1
    deref at(push.outputs, arguments + 2) = firstIndex
    deref at(push.outputs, arguments + 3) = first
    deref at(push.outputs, arguments + 4) = named == None ? draw : named
    deref at(push.outputs, word(push.views, bucket + 2) + draw) = instance
    deref at(push.outputs, word(push.views, bucket + 2) + capacity + draw) = bitsOf(offset)
    if draw % 32 == 0
    {
        let record = push.meshRecords + bucketIndex * 3
        Shader.atomicMax(at(push.outputs, record), draw / 32 + 1)
        deref at(push.outputs, record + 1) = 1
        deref at(push.outputs, record + 2) = 1
    }

    return draw
}

func seedOf(push: *const Push, seed: u32)->#simd [3] u32
{
    let place = push.seedBase + SeedHeader + seed * SeedWords
    return [word(push.outputs, place), word(push.outputs, place + 1), word(push.outputs, place + 2)]
}

func seedVisibility(push: *const Push, seed: #simd [3] u32, entry: u32)->u32
{
    return frameWord(push, FrameSeedBits) + seed.x * frameWord(push, FrameSeedSlot) + word(push.views, entry + 5)
}

func occluded(push: *const Push, low, high: F32x3, model: Matrix)->bool
{
    let toClip        = matrix(push.views, push.frameTable + FrameRows)
    var first2: F32x2 = [1, 1]
    var last2:  F32x2 = [-1, -1]
    var nearest       = 1.0_f32
    for corner in 8_u32
    {
        let p     = cornerOf(corner, low, high)
        let world = model[0] * p.x + model[1] * p.y + model[2] * p.z + model[3]
        let clip  = toClip[0] * world.x + toClip[1] * world.y + toClip[2] * world.z + toClip[3]
        if clip.w <= 0 or clip.z <= -clip.w
        {
            return false
        }

        let ndc = clip.xyz / clip.w
        first2  = Swag.min(first2, ndc.xy)
        last2   = Swag.max(last2, ndc.xy)
        nearest = Swag.min(nearest, ndc.z * 0.5 + 0.5)
    }

    let size: F32x2 = [cast(f32, push.viewWidth), cast(f32, push.viewHeight)]
    let zero: S32x2 = [0, 0]
    let one:  S32x2 = [1, 1]
    let last: S32x2 = [cast(s32, push.viewWidth) - 1, cast(s32, push.viewHeight) - 1]
    let first       = Swag.min(Swag.max(cast(S32x2, Swag.floor((first2 * 0.5 + 0.5) * size)) - 1, zero), last)
    let end         = Swag.min(Swag.max(cast(S32x2, Swag.floor((last2 * 0.5 + 0.5) * size)) + 1, zero), last)

    var level = 0_u32
    while level + 1 < push.levels and Swag.vecAny((end >> (level + 1)) - (first >> (level + 1)) > one)
    {
        level += 1
    }

    let pyramid: S32x2 = [cast(s32, push.pyramidWidth), cast(s32, push.pyramidHeight)]
    let texels         = Swag.max(pyramid >> level, one) - 1
    let from           = Swag.min(first >> (level + 1), texels)
    let past           = Swag.min(end >> (level + 1), texels)
    let texture        = Shader.texture2D(0, 0, push.pyramid)
    var farthest       = 0.0_f32
    var y              = from.y
    while y <= past.y
    {
        var x = from.x
        while x <= past.x
        {
            farthest = Swag.max(farthest, Shader.fetch(texture, [x, y], cast(s32, level)).y)
            x        += 1
        }

        y += 1
    }

    return nearest > farthest + DepthMargin
}

// ------------------------------------------------------------------------------------------------
// The two small variants
#[Swag.Shader.Compute(64)]
func clusterCutReset(push: Push)
{
    let index = cutIndex()
    if index >= push.seedBase and index < push.seedBase + SeedHeader
    {
        let groups = (push.viewCount + 63) / 64
        var value  = 0_u32
        switch index - push.seedBase
        {
        case SetupArgs:     value = Swag.min(groups, CutRow)
        case SetupArgs + 1: value = cutRows(groups)
        case SetupArgs + 2: value = 1
        default:            break
        }

        deref at(push.outputs, index) = value
    }
    else if index < push.resetWords
    {
        deref at(push.outputs, index) = 0
    }
}

#[Swag.Shader.Compute(64)]
func clusterCutOcclusion(push: Push)
{
    let entry = cutIndex()
    if entry >= Swag.min(word(push.outputs, 1), push.testCapacity)
    {
        return
    }

    let packed  = word(push.outputs, push.testBase + entry * 2)
    let cluster = word(push.outputs, push.testBase + entry * 2 + 1)
    let record  = resolvedOf(push, packed & ~EarlyBit)
    let model   = matrix(push.outputs, record + 24)
    let mesh    = word(push.outputs, record + 50) * MeshWords
    let bucket  = word(push.outputs, record + 53)
    let slot    = word(push.outputs, record + 54)
    let bits    = word(push.outputs, record + ResolvedBits)

    let clusterRecord = word(push.tables, mesh + 3) + cluster * ClusterWords
    let placements    = word(push.tables, mesh + 7)
    if occluded(push, vector(push.tables, clusterRecord), vector(push.tables, clusterRecord + 3), model)
    {
        return
    }

    Shader.atomicOr(at(push.visibility, bits + VisibilityHeader + cluster / 32), 1_u32 << (cluster % 32))
    if (packed & EarlyBit) != 0
    {
        return
    }

    let first = word(push.residency, placements + cluster * 2)
    let chunk = word(push.residency, placements + cluster * 2 + 1)
    let count = word(push.tables, clusterRecord + 8)
    let draw  = appendDraw(push, bucket + chunk, count, pageFirstIndex(first), first, slot, None, 0)
    if draw != None
    {
        discard appendDraw(push, bucket + chunk + push.bucketCount, count, pageFirstIndex(first), first, slot, draw, 0)
    }
}

// ------------------------------------------------------------------------------------------------
// `lod.glsl`
func lodStretch(x, y, z: F32x3)->f32
{
    let peak  = Swag.max(Swag.abs(x), Swag.max(Swag.abs(y), Swag.abs(z)))
    let scale = Swag.max(peak.x, Swag.max(peak.y, peak.z))
    if scale == 0
    {
        return 0
    }

    let a  = x / scale
    let b  = y / scale
    let c  = z / scale
    let ab = Swag.abs(Swag.vecDot(a, b))
    let bc = Swag.abs(Swag.vecDot(b, c))
    let ca = Swag.abs(Swag.vecDot(c, a))
    return scale * Swag.sqrt(Swag.max(Swag.vecDot(a, a) + ab + ca, Swag.max(Swag.vecDot(b, b) + ab + bc, Swag.vecDot(c, c) + bc + ca)))
}

func lodDistance(offset, extent: F32x3, depth: F32x4)->f32
{
    let forward = depth.xyz
    if Swag.vecDot(forward, forward) == 0
    {
        return 1
    }

    let closest = Swag.vecLength(Swag.max(Swag.abs(offset) - extent, splat(0)))
    let z       = Swag.max(Swag.vecDot(forward, offset) - Swag.vecDot(Swag.abs(forward), extent), closest * depth.w)
    let range   = Swag.vecLength(Swag.abs(offset) + extent)
    return z * Swag.max(depth.w, z / Swag.max(range, 0.0001))
}

#[Swag.StrictFloat]
func lodBox(center, extent: F32x3, m: Matrix)->struct {middle, reach: F32x3}
{
    let lo   = center - extent
    let hi   = center + extent
    let x    = m[0].xyz
    let y    = m[1].xyz
    let z    = m[2].xyz
    let low  = Swag.min(x * lo.x, x * hi.x) + Swag.min(y * lo.y, y * hi.y) + Swag.min(z * lo.z, z * hi.z) + m[3].xyz
    let high = Swag.max(x * lo.x, x * hi.x) + Swag.max(y * lo.y, y * hi.y) + Swag.max(z * lo.z, z * hi.z) + m[3].xyz
    let mid  = low * 0.5 + high * 0.5
    return {mid, Swag.max(mid - low, high - mid)}
}

// ------------------------------------------------------------------------------------------------
// Vectors
#[Swag.StrictFloat]
func scaledLength(v: F32x3)->f32
{
    if v.x != v.x or v.y != v.y or v.z != v.z
    {
        return floatOf(0x7FC0_0000)
    }

    let infinite = floatOf(0x7F80_0000)
    if Swag.abs(v.x) == infinite or Swag.abs(v.y) == infinite or Swag.abs(v.z) == infinite
    {
        return infinite
    }

    let scale = Swag.max(Swag.max(Swag.abs(v.x), Swag.abs(v.y)), Swag.abs(v.z))
    if scale == 0
    {
        return 0
    }

    let x = v.x / scale
    let y = v.y / scale
    let z = v.z / scale
    return scale * Swag.sqrt(x * x + y * y + z * z)
}

#[Swag.StrictFloat]
func frustumPlane(c: F32x4)->F32x4
{
    let length = scaledLength(c.xyz)
    return [c.x / length, c.y / length, c.z / length, -c.w / length]
}

func transform(m: Matrix, v: F32x4)->F32x4 => m[0] * v.x + m[1] * v.y + m[2] * v.z + m[3] * v.w

func inverse(m: Matrix)->Matrix
{
    let a  = m[0]
    let b  = m[1]
    let c  = m[2]
    let d  = m[3]
    let s0 = c.z * d.w - d.z * c.w
    let s1 = c.y * d.w - d.y * c.w
    let s2 = c.y * d.z - d.y * c.z
    let s3 = c.x * d.w - d.x * c.w
    let s4 = c.x * d.z - d.x * c.z
    let s5 = c.x * d.y - d.x * c.y
    let t0 = b.z * d.w - d.z * b.w
    let t1 = b.y * d.w - d.y * b.w
    let t2 = b.y * d.z - d.y * b.z
    let t3 = b.x * d.w - d.x * b.w
    let t4 = b.x * d.z - d.x * b.z
    let t5 = b.x * d.y - d.x * b.y
    let u0 = b.z * c.w - c.z * b.w
    let u1 = b.y * c.w - c.y * b.w
    let u2 = b.y * c.z - c.y * b.z
    let u3 = b.x * c.w - c.x * b.w
    let u4 = b.x * c.z - c.x * b.z
    let u5 = b.x * c.y - c.x * b.y
    var r: Matrix
    r[0] = [b.y * s0 - b.z * s1 + b.w * s2, -(a.y * s0 - a.z * s1 + a.w * s2), a.y * t0 - a.z * t1 + a.w * t2, -(a.y * u0 - a.z * u1 + a.w * u2)]
    r[1] = [-(b.x * s0 - b.z * s3 + b.w * s4), a.x * s0 - a.z * s3 + a.w * s4, -(a.x * t0 - a.z * t3 + a.w * t4), a.x * u0 - a.z * u3 + a.w * u4]
    r[2] = [b.x * s1 - b.y * s3 + b.w * s5, -(a.x * s1 - a.y * s3 + a.w * s5), a.x * t1 - a.y * t3 + a.w * t5, -(a.x * u1 - a.y * u3 + a.w * u5)]
    r[3] = [-(b.x * s2 - b.y * s4 + b.z * s5), a.x * s2 - a.y * s4 + a.z * s5, -(a.x * t2 - a.y * t4 + a.z * t5), a.x * u2 - a.y * u4 + a.z * u5]
    let scale = 1 / (a.x * r[0].x + a.y * r[1].x + a.z * r[2].x + a.w * r[3].x)
    for i in 4
    {
        r[i] *= scale
    }

    return r
}

// ------------------------------------------------------------------------------------------------
// The cut

// What an invocation knows of the view that it works on, and of its mesh.
struct Cut
{
    push:      *const Push
    isLate:    bool
    isDescent: bool

    planes:    [6] F32x4
    rows:      Matrix
    depth:     F32x4
    eye:       F32x3
    pixels:    f32
    scale:     f32
    error:     f32
    mesh:      u32
    flags:     u32
    refine:    u32
    bucket:    u32
    slot:      u32
    demand:    u32
    bits:      u32
    isValid:   bool
    gate:      u32
    limit:     u32
    shadow:    u32
    level:     u32
    texels:    f32
    hidesSome: bool
    groupBits: u32
    descends:  bool
    choice:    u32

    groups:       u32
    groupCount:   u32
    parents:      u32
    clusters:     u32
    clusterCount: u32
    placements:   u32
    clusterBits:  u32
    bounds:       u32
    values:       u32
    resident:     u32
    stamps:       u32
    list:         u32
}

impl Cut
{
    mtd const output(index: u32)->u32        => word(.push.outputs, index)
    mtd const outputAt(index: u32)->*u32     => at(.push.outputs, index)
    mtd const view(index: u32)->u32          => word(.push.views, index)
    mtd const viewFloat(index: u32)->f32     => float(.push.views, index)
    mtd const table(index: u32)->u32         => word(.push.tables, index)
    mtd const box(record, place: u32)->F32x3 => vector(.push.tables, record + place)
    mtd const hasFlag(flag: u32)->bool       => (.flags & flag) != 0

    mtd noGate()
    {
        .gate   = None
        .limit  = 0
        .shadow = 0
        .level  = 0
        .texels = 0
    }

    mtd loadRecord(table, record: u32)
    {
        for i in 6_u32
        {
            .planes[i] = row(table, record + i * 4)
        }

        .rows   = matrix(table, record + 24)
        .depth  = row(table, record + 40)
        .eye    = vector(table, record + 44)
        .pixels = float(table, record + 47)
        .scale  = float(table, record + 48)
        .error  = float(table, record + 49)
        .mesh   = word(table, record + 50)
        .flags  = word(table, record + 51)
        .refine = word(table, record + 52)
        .bucket = word(table, record + 53)
        .slot   = word(table, record + 54)
        .demand = word(table, record + 55)
    }

    mtd loadWrittenView(view: u32)
    {
        .loadRecord(.push.views, view * ViewWords)
        .bits = .push.occlusion != 0 ? .view(.push.visibilityTable + view) : 0
        .noGate()
        .isValid = true
    }

    // Finds the level of the classic mesh that a gate allows, with `texels` for each unit of error.
    mtd classicOf(gate, levels: u32, texels: f32)->u32
    {
        var classic = levels - 1
        while classic != 0 and (.error == 0 or .viewFloat(gate + GateWords + classic * GateLevelWords) * texels > .error)
        {
            classic -= 1
        }

        let indices = .view(gate + GateWords + classic * GateLevelWords + 1)
        .limit = indices / 3 * 2 + (indices % 3) * 2 / 3
        return classic
    }

    mtd measureGate(gate, shadow: u32, model: Matrix)
    {
        if gate == None
        {
            return
        }

        let extent = vector(.push.views, gate + GateBox + 3)
        var texels = 0.0_f32
        if extent.x >= 0
        {
            let box     = lodBox(vector(.push.views, gate + GateBox), extent, model)
            let stretch = lodStretch(model[0].xyz, model[1].xyz, model[2].xyz)
            #[Swag.StrictFloat]
            {
                let w = Swag.max(Swag.vecDot(.depth.xyz, box.middle) + .depth.w - Swag.vecLength(box.reach) * Swag.vecLength(.depth.xyz), 0.0001)
                texels = .pixels / w * stretch
            }
        }

        let levels  = .view(gate)
        var classic = .classicOf(gate, levels, texels)
        let error   = .viewFloat(shadow + 25)
        if error > .error
        {
            while classic + 1 < levels and .viewFloat(gate + GateWords + (classic + 1) * GateLevelWords) * texels <= error
            {
                classic += 1
            }
        }

        .gate   = gate
        .shadow = shadow
        .level  = Swag.max(classic, .view(gate + GateResident))
        .texels = texels
    }

    mtd measureCameraGate(gate: u32, model: Matrix)
    {
        if gate == None
        {
            return
        }

        let extent = vector(.push.views, gate + GateBox + 3)
        var scale  = 0.0_f32
        if extent.x >= 0
        {
            let box     = lodBox(vector(.push.views, gate + GateBox), extent, model)
            let stretch = lodStretch(model[0].xyz, model[1].xyz, model[2].xyz)
            let nearest = Swag.max(lodDistance(box.middle - .eye, box.reach, [.depth.xyz, 0]), 0.0001)
            #[Swag.StrictFloat]
            {
                scale = .pixels * stretch / nearest
            }
        }

        let classic = .classicOf(gate, .view(gate), scale)
        .gate   = gate
        .shadow = 0
        .level  = Swag.max(classic, .view(gate + GateResident))
        .texels = scale
    }

    mtd loadSeededView(seed: u32)
    {
        let push = .push
        .isValid = false
        .noGate()
        if seed >= Swag.min(blockWord(push, 0), push.seedCapacity)
        {
            return
        }

        let pair  = seedOf(push, seed)
        let entry = push.seedTable + (pair.y >> 1) * PrimitiveWords
        .mesh = .view(entry)
        if .mesh == None
        {
            return
        }

        var shadow = 0_u32
        var bucket = .view(entry + 1 + (pair.y & 1))
        var base   = push.frameTable + FrameRows
        if pair.z != 0
        {
            shadow = frameWord(push, FrameShadows) + (pair.z - 1) * ShadowWords
            base   = shadow
            bucket = .view(entry + 6)
            if bucket == None or .view(entry + 7) == None
            {
                return
            }

            bucket += .view(shadow + ShadowBucket)
        }

        // The room of the groups, asked before what costs more.
        let groups  = .table(.mesh * MeshWords + 1) * 4
        var pool    = FramePool
        var taken   = 0_u32
        var hasRoom = true
        if pair.z != 0
        {
            pool    = FrameCasterPool
            taken   = Shader.atomicAdd(.outputAt(ShadowPoolTaken), groups)
            hasRoom = taken + groups <= frameWord(push, FrameCasterWords)
        }
        else if .view(entry + PrimitiveCamera) != None
        {
            let asked = Shader.atomicAdd(blockAt(push, GatedPool), groups)
            hasRoom = asked + groups <= frameWord(push, FrameGatedPool)
            if hasRoom
            {
                taken = Shader.atomicAdd(blockAt(push, PoolTaken), groups)
            }
        }
        else
        {
            taken   = Shader.atomicAdd(blockAt(push, PoolTaken), groups)
            hasRoom = taken + groups <= frameWord(push, FramePoolWords)
            if not hasRoom
            {
                return
            }
        }

        let model  = matrix(push.drawTable, pair.x * 32)
        let camera = matrix(push.views, base)
        var clip: Matrix
        #[Swag.StrictFloat]
        {
            for i in 4
            {
                clip[i] = camera[0] * model[i].x + camera[1] * model[i].y + camera[2] * model[i].z + camera[3] * model[i].w
            }

            for axis in 3
            {
                let along: F32x4 = [clip[0][axis], clip[1][axis], clip[2][axis], clip[3][axis]]
                let w:     F32x4 = [clip[0].w, clip[1].w, clip[2].w, clip[3].w]
                .planes[axis * 2]     = frustumPlane(along + w)
                .planes[axis * 2 + 1] = frustumPlane(w - along)
            }
        }

        .rows   = model
        .scale  = lodStretch(model[0].xyz, model[1].xyz, model[2].xyz)
        .refine = hasRoom ? frameWord(push, pool) + taken : 0
        .slot   = pair.x
        .demand = .view(entry + 4)
        if pair.z != 0
        {
            .depth  = row(push.views, shadow + 16)
            .eye    = splat(0)
            .pixels = .viewFloat(shadow + 20)
            .error  = .viewFloat(shadow + 21)
            .flags  = hasRoom ? ShadowFlag | ResidentFlag | DrawFlag : ShadowFlag | ClassicFlag
            .bucket = bucket
            .bits   = 0
            .measureGate(.view(entry + 7), shadow, model)
        }
        else
        {
            .depth  = [camera[0].w, camera[1].w, camera[2].w, frameFloat(push, 44)]
            .eye    = vector(push.views, push.frameTable + FrameLodEye)
            .pixels = frameFloat(push, FramePixels)
            .error  = frameFloat(push, FrameError)
            .flags  = hasRoom ? ResidentFlag | (bucket != None ? DrawFlag : MeasureFlag) | .view(entry + 3) : ClassicFlag
            .bucket = bucket != None ? bucket : 0
            .bits   = push.occlusion != 0 ? seedVisibility(push, pair, entry) : 0
            .measureCameraGate(.view(entry + PrimitiveCamera), model)
        }

        .isValid = true
    }

    mtd localConeView()->F32x4
    {
        let local = inverse(.rows)
        let frame = .push.frameTable
        if .view(frame + 3) != 0
        {
            let eye = transform(local, [vector(.push.views, frame), 1])
            return [eye.xyz / eye.w, 1]
        }

        return [transform(local, [vector(.push.views, frame + 4), 0]).xyz, 0]
    }

    mtd storeRow(index: u32, value: F32x4)
    {
        deref .outputAt(index)     = bitsOf(value.x)
        deref .outputAt(index + 1) = bitsOf(value.y)
        deref .outputAt(index + 2) = bitsOf(value.z)
        deref .outputAt(index + 3) = bitsOf(value.w)
    }

    mtd storeView(record: u32)
    {
        deref .outputAt(record + ResolvedValid) = .isValid ? 1 : 0
        if not .isValid
        {
            return
        }

        for i in 6_u32
        {
            .storeRow(record + i * 4, .planes[i])
        }

        for i in 4_u32
        {
            .storeRow(record + 24 + i * 4, .rows[i])
        }

        .storeRow(record + 40, .depth)
        .storeRow(record + 44, [.eye, .pixels])
        deref .outputAt(record + 48) = bitsOf(.scale)
        deref .outputAt(record + 49) = bitsOf(.error)
        deref .outputAt(record + 50) = .mesh
        if .hasFlag(ConeFlag) and Swag.vecDot(.rows[0].xyz, Swag.vecCross(.rows[1].xyz, .rows[2].xyz)) == 0
        {
            .flags &= ~ConeFlag
        }

        deref .outputAt(record + 51) = .flags
        deref .outputAt(record + 52) = .refine
        deref .outputAt(record + 53) = .bucket
        deref .outputAt(record + 54) = .slot
        deref .outputAt(record + 55) = .demand
        if .hasFlag(ConeFlag)
        {
            .storeRow(record + ResolvedCone, .localConeView())
        }

        deref .outputAt(record + ResolvedBits)    = .bits
        deref .outputAt(record + ResolvedGate)    = .gate
        deref .outputAt(record + ResolvedLimit)   = .limit
        deref .outputAt(record + ResolvedWanted)  = 0
        deref .outputAt(record + ResolvedDrawn)   = 0
        deref .outputAt(record + ResolvedShadow)  = .shadow
        deref .outputAt(record + ResolvedLevel)   = .level
        deref .outputAt(record + ResolvedTexels)  = bitsOf(.texels)
        deref .outputAt(record + ResolvedChoice)  = 0
        deref .outputAt(record + ResolvedMissing) = 0
        deref .outputAt(record + ResolvedHigh)    = 0
        deref .outputAt(record + ResolvedLow)     = 0
        deref .outputAt(record + ResolvedHidden)  = 0
        deref .outputAt(record + ResolvedDescend) = 0
    }

    mtd loadMesh()
    {
        let mesh = .mesh * MeshWords
        .groups       = .table(mesh)
        .groupCount   = .table(mesh + 1)
        .parents      = .table(mesh + 2)
        .clusters     = .table(mesh + 3)
        .clusterCount = .table(mesh + 4)
        .placements   = .table(mesh + 7)
        .clusterBits  = .placements + .clusterCount * 2
        .bounds       = .table(mesh + 8)
        .values       = .refine
        .resident     = .refine + .groupCount
        .stamps       = .refine + .groupCount * 2
        .list         = .refine + .groupCount * 3
    }

    mtd loadHiding(view: u32)
    {
        .hidesSome = (.push.occlusion & GroupOcclusion) != 0 and
                     view >= .push.viewCount and
                     (.flags & (DrawFlag | ShadowFlag)) == DrawFlag and
                     (.gate == None or .bounds != None)
        .groupBits = .bits + VisibilityHeader + (.clusterCount + 31) / 32
    }

    mtd loadView(view: u32)
    {
        let record = resolvedOf(.push, view)
        .isValid = .output(record + ResolvedValid) != 0
        if not .isValid
        {
            return
        }

        .loadRecord(.push.outputs, record)
        .bits     = .output(record + ResolvedBits)
        .gate     = .output(record + ResolvedGate)
        .shadow   = .output(record + ResolvedShadow)
        .choice   = .output(record + ResolvedChoice)
        .descends = .output(record + ResolvedDescend) != 0
        .loadMesh()
        .loadHiding(view)
    }

    #[Swag.StrictFloat]
    mtd meetsFrustum(low, high: F32x3)->bool
    {
        if not (low.x <= high.x and low.y <= high.y and low.z <= high.z)
        {
            return false
        }

        let center  = low * 0.5 + high * 0.5
        let extents = Swag.max(center - low, high - center)
        for i in 6
        {
            let plane  = .planes[i]
            let radius = Swag.abs(plane.x) * extents.x + Swag.abs(plane.y) * extents.y + Swag.abs(plane.z) * extents.z
            let away   = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w
            if not (away + radius >= 0)
            {
                return false
            }
        }

        return true
    }

    #[Swag.StrictFloat]
    mtd placed(p: F32x3)->F32x3
    {
        let result = .rows[0] * p.x + .rows[1] * p.y + .rows[2] * p.z + .rows[3]
        return result.xyz / result.w
    }

    mtd placedBox(low, high: F32x3)->struct {low, high: F32x3}
    {
        var boxLow  = .placed(low)
        var boxHigh = boxLow
        for corner in 1_u32 until 8
        {
            let point = .placed(cornerOf(corner, low, high))
            boxLow  = Swag.min(boxLow, point)
            boxHigh = Swag.max(boxHigh, point)
        }

        return {boxLow, boxHigh}
    }

    mtd nearestDistance(low, high: F32x3)->f32
    {
        let box = .placedBox(low, high)
        if .hasFlag(ShadowFlag)
        {
            #[Swag.StrictFloat]
            {
                let least = Swag.min(.depth.xyz * box.low, .depth.xyz * box.high)
                return least.x + least.y + least.z + .depth.w
            }
        }

        return lodDistance((box.low + box.high) * 0.5 - .eye, (box.high - box.low) * 0.5, .depth)
    }

    mtd projectedError(group: u32)->f32
    {
        let record = .groups + group * GroupWords
        let low    = .box(record, 0)
        let high   = .box(record, 3)
        if not .meetsFrustum(low, high)
        {
            return 0
        }

        if .error == 0
        {
            return 1
        }

        let nearest = .nearestDistance(low, high)
        #[Swag.StrictFloat]
        {
            return float(.push.tables, record + 6) * .pixels * .scale / Swag.max(nearest, 0.0001)
        }
    }

    mtd widenedReach(group: u32)->struct {low, high: F32x3}
    {
        let record = .groups + group * GroupWords
        let low    = .box(record, 12)
        let high   = .box(record, 15)
        let margin = (high - low) * ReachMargin + Swag.max(Swag.abs(low), Swag.abs(high)) * ReachMargin + 1e-6
        return {low - margin, high + margin}
    }

    mtd reachesView(group: u32)->bool
    {
        let reach = .widenedReach(group)
        if not .meetsFrustum(reach.low, reach.high)
        {
            return false
        }

        if .error == 0
        {
            return true
        }

        let nearest = .nearestDistance(reach.low, reach.high) * (1 - ReachMargin)
        let bound   = float(.push.tables, .groups + group * GroupWords + 6) * .pixels * .scale / Swag.max(nearest, 0.0001) * (1 + ReachMargin)
        return bound > .error
    }

    mtd boundHidden(view, group: u32)
    {
        let record = resolvedOf(.push, view)
        let pixels = .pixels * .scale
        if .error == 0 or not (pixels > 0)
        {
            Shader.atomicOr(.outputAt(record + ResolvedHidden), Unbounded)
            return
        }

        let reach    = .widenedReach(group)
        let box      = .placedBox(reach.low, reach.high)
        let middle   = (box.low + box.high) * 0.5 - .eye
        let half     = (box.high - box.low) * 0.5
        let nearest  = lodDistance(middle, half, .depth)
        let forward  = .depth.xyz
        let farthest = Swag.vecDot(forward, forward) == 0 ? 1.0_f32 : Swag.vecDot(middle, forward) + Swag.vecDot(half, Swag.abs(forward))
        let upper    = .error * Swag.max(nearest * (1 - ReachMargin), 0.0001) / pixels * (1 - ReachMargin)
        let lower    = .error * Swag.max(farthest * (1 + ReachMargin), 0.0001) / pixels * (1 + ReachMargin)

        var isInside = true
        #[Swag.StrictFloat]
        {
            let center  = reach.low * 0.5 + reach.high * 0.5
            let extents = Swag.max(center - reach.low, reach.high - center)
            for i in 6
            {
                let plane  = .planes[i]
                let radius = Swag.abs(plane.x) * extents.x + Swag.abs(plane.y) * extents.y + Swag.abs(plane.z) * extents.z
                let away   = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w
                isInside = isInside and away - radius > radius * ReachMargin
            }
        }

        let bounds = .bounds + group * BoundWords
        let points = .table(bounds)
        var most   = .table(bounds + 1)
        var least  = points == 0 ? most : .table(bounds + 1 + points * 2)
        for point in points
        {
            if float(.push.tables, bounds + 2 + point * 2) <= upper
            {
                most = .table(bounds + 3 + point * 2)
            }
        }

        var point = points
        while point > 0
        {
            if float(.push.tables, bounds + point * 2) >= lower
            {
                least = .table(bounds + 1 + point * 2)
            }

            point -= 1
        }

        let sum = Shader.atomicAdd(.outputAt(record + ResolvedHigh), most)
        if sum > None - most or not (upper >= 0)
        {
            Shader.atomicOr(.outputAt(record + ResolvedHidden), Unbounded)
        }

        Shader.atomicAdd(.outputAt(record + ResolvedHidden), 1)
        if isInside
        {
            Shader.atomicMax(.outputAt(record + ResolvedLow), least)
        }
    }

    mtd recalls()->bool
    {
        let seen = .push.visibility
        return word(seen, .bits) == .slot and
               word(seen, .bits + 1) == .mesh and
               word(seen, .bits + 2) + 1 == .push.stamp
    }

    mtd reachHidden(group: u32)->bool
    {
        let record = .groups + group * GroupWords
        return occluded(.push, .box(record, 12), .box(record, 15), .rows)
    }

    mtd keepHidden(group: u32, isHidden: bool)
    {
        let place = at(.push.visibility, .groupBits + group / 32)
        let bit   = 1_u32 << (group % 32)
        if isHidden
        {
            Shader.atomicOr(place, bit)
        }
        else
        {
            Shader.atomicAnd(place, ~bit)
        }
    }

    mtd hides(group: u32)->bool
    {
        if not .isLate
        {
            return .recalls() and (word(.push.visibility, .groupBits + group / 32) & (1_u32 << (group % 32))) != 0
        }

        let isHidden = .reachHidden(group)
        .keepHidden(group, isHidden)
        if isHidden
        {
            Shader.atomicAdd(.outputAt(HiddenGroups), 1)
        }

        return isHidden
    }

    mtd refineOf(group: u32)->f32         => floatOf(.output(.values + group))
    mtd residentRefines(group: u32)->bool => .output(.resident + group) != 0
    mtd visitedNow(group: u32)->bool      => .output(.stamps + group) == .push.cutStamp

    mtd enqueue(view, group: u32)
    {
        let place = Shader.atomicAdd(blockAt(.push, QueueLength), 1)
        if place < frameWord(.push, FrameQueueSize)
        {
            let queue = frameWord(.push, FrameQueue)
            deref .outputAt(queue + place * 2)     = view
            deref .outputAt(queue + place * 2 + 1) = group
        }
    }

    mtd visit(view, group: u32)
    {
        if Shader.atomicExchange(.outputAt(.stamps + group), .push.cutStamp) == .push.cutStamp
        {
            return
        }

        var value   = 0.0_f32
        let expands = .reachesView(group)
        if expands
        {
            let projected = .projectedError(group)
            if projected > .error
            {
                value = projected
            }
        }

        var marks = expands ? ExpandBit : 0
        if expands and value > 0 and .hidesSome
        {
            let isHidden = not .descends and .hides(group)
            marks = CandidateBit | (isHidden ? HiddenBit : ExpandBit)
            if isHidden and .gate != None and not .isLate
            {
                .boundHidden(view, group)
            }
        }

        deref .outputAt(.values + group) = bitsOf(value)
        let place = Shader.atomicAdd(.outputAt(resolvedOf(.push, view) + ResolvedVisited), 1)
        deref .outputAt(.list + place) = group
        .enqueue(view, group | marks)
    }

    mtd keepsRefined(group: u32)->bool
    {
        let entry = .groups + group * GroupWords
        let first = .table(entry + 7)
        let count = .table(entry + 8)
        for parent in first until first + count
        {
            let above = .table(.parents + parent)
            if .visitedNow(above) and not .residentRefines(above)
            {
                return false
            }
        }

        let firstChild = .table(entry + 10)
        let childCount = .table(entry + 11)
        for cluster in firstChild until firstChild + childCount
        {
            if word(.push.residency, .clusterBits + cluster) != 0
            {
                continue
            }

            let record = .clusters + cluster * ClusterWords
            let source = .table(record + 6)
            if source != None and .visitedNow(source) and .residentRefines(source)
            {
                continue
            }

            if .meetsFrustum(.box(record, 0), .box(record, 3))
            {
                return false
            }
        }

        return true
    }

    mtd facesAway(record: u32, coneView: F32x4)->bool
    {
        let cone = row(.push.tables, record + 12)
        if Swag.vecDot(cone.xyz, cone.xyz) < 0.5
        {
            return false
        }

        var toCluster = coneView.xyz
        var radius    = 0.0_f32
        if coneView.w != 0
        {
            let low  = .box(record, 0)
            let high = .box(record, 3)
            toCluster = (low + high) * 0.5 - coneView.xyz
            radius    = Swag.vecLength((high - low) * 0.5)
        }

        let distance = Swag.vecLength(toCluster)
        return Swag.vecDot(toCluster, cone.xyz) >= cone.w * distance + radius + 1e-4 * distance
    }

    mtd writeArguments(field, count: u32)
    {
        let groups = (count + 63) / 64
        deref blockAt(.push, field)     = Swag.min(groups, CutRow)
        deref blockAt(.push, field + 1) = cutRows(groups)
        deref blockAt(.push, field + 2) = 1
        Shader.atomicMax(.outputAt(4), groups)
    }

    mtd queueLength()->u32 => Swag.min(blockWord(.push, QueueLength), frameWord(.push, FrameQueueSize))

    mtd queueBegin()->u32
    {
        if .isLate
        {
            return blockWord(.push, PhaseBegin)
        }

        return .isDescent ? blockWord(.push, DescendBegin) : 0
    }

    mtd loadEntry(place, end: u32)->u32
    {
        if place >= end
        {
            return None
        }

        let queue = frameWord(.push, FrameQueue)
        .loadView(.output(queue + place * 2))
        return .output(queue + place * 2 + 1)
    }

    mtd loadQueued()->u32 => .loadEntry(.queueBegin() + cutIndex(), .queueLength())
    mtd viewTotal()->u32  => .push.viewCount + Swag.min(blockWord(.push, 0), .push.seedCapacity)

    // --------------------------------------------------------------------------------------------
    // The steps
    mtd setupView()
    {
        let view = cutIndex()
        if view >= .viewTotal()
        {
            return
        }

        if view < .push.viewCount
        {
            .loadWrittenView(view)
        }
        else
        {
            .loadSeededView(view - .push.viewCount)
        }

        let record = resolvedOf(.push, view)
        .storeView(record)
        deref .outputAt(record + ResolvedVisited) = 0
        .descends = false
        .choice   = 0
        if not .isValid or .hasFlag(ClassicFlag)
        {
            return
        }

        .loadMesh()
        .loadHiding(view)
        let root     = .groupCount - 1
        let isHidden = .hidesSome and .hides(root)
        let marks    = .hidesSome ? CandidateBit | (isHidden ? HiddenBit : ExpandBit) : ExpandBit
        if isHidden and .gate != None
        {
            .boundHidden(view, root)
        }

        deref .outputAt(.stamps + root) = .push.cutStamp
        deref .outputAt(.values + root) = bitsOf(RootPriority)
        deref .outputAt(.list) = root
        deref .outputAt(record + ResolvedVisited) = 1
        .enqueue(view, root | marks)
    }

    mtd testGroups()
    {
        let place = cutIndex()
        let entry = .loadEntry(place, blockWord(.push, PhaseBegin))
        if entry == None or not .isValid or not .hidesSome or (entry & CandidateBit) == 0
        {
            return
        }

        let group    = entry & GroupMask
        let isHidden = .reachHidden(group)
        .keepHidden(group, isHidden)
        if (entry & HiddenBit) == 0 or .descends
        {
            return
        }

        if isHidden
        {
            Shader.atomicAdd(.outputAt(HiddenGroups), 1)
            return
        }

        if .gate != None and .choice != ChoiceClusters
        {
            return
        }

        let queue = frameWord(.push, FrameQueue)
        Shader.atomicAdd(.outputAt(RevivedGroups), 1)
        .enqueue(.output(queue + place * 2), group | ExpandBit | RevivedBit)
    }

    mtd requeueHidden()
    {
        let place = cutIndex()
        let entry = .loadEntry(place, blockWord(.push, DescendBegin))
        if entry == None or not .isValid or not .descends or (entry & HiddenBit) == 0
        {
            return
        }

        let queue = frameWord(.push, FrameQueue)
        Shader.atomicAdd(blockAt(.push, Descended), 1)
        .enqueue(.output(queue + place * 2), (entry & GroupMask) | ExpandBit | RevivedBit)
    }

    mtd expandWave()
    {
        let place = blockWord(.push, WaveBegin) + cutIndex()
        let entry = .loadEntry(place, blockWord(.push, WaveEnd))
        if entry == None or (entry & ExpandBit) == 0 or not .isValid
        {
            return
        }

        let queue      = frameWord(.push, FrameQueue)
        let view       = .output(queue + place * 2)
        let record     = .groups + (entry & GroupMask) * GroupWords
        let firstChild = .table(record + 10)
        let childCount = .table(record + 11)
        for cluster in firstChild until firstChild + childCount
        {
            let source = .table(.clusters + cluster * ClusterWords + 6)
            if source != None
            {
                .visit(view, source)
            }
        }
    }

    mtd raiseLevel(level: u32)
    {
        let entry = .loadQueued()
        if entry == None or not .isValid
        {
            return
        }

        let group  = entry & GroupMask
        let record = .groups + group * GroupWords
        let value  = .output(.values + group)
        if .table(record + 9) != level or value == 0
        {
            return
        }

        let first = .table(record + 7)
        let count = .table(record + 8)
        for parent in first until first + count
        {
            Shader.atomicMax(.outputAt(.values + .table(.parents + parent)), value)
        }
    }

    mtd startResident()
    {
        let entry = .loadQueued()
        if entry == None or not .isValid or (entry & RevivedBit) != 0
        {
            return
        }

        let group = entry & GroupMask
        if group == .groupCount - 1
        {
            deref .outputAt(.values + group) = bitsOf(RootPriority)
        }

        let isResident = .hasFlag(ResidentFlag)
        deref .outputAt(.resident + group) = isResident and .refineOf(group) > 0 ? 1 : 0
    }

    mtd removeFailing()
    {
        let entry = .loadQueued()
        if entry == None or not .isValid or not .hasFlag(ResidentFlag) or (entry & RevivedBit) != 0
        {
            return
        }

        let group = entry & GroupMask
        if .residentRefines(group) and not .keepsRefined(group)
        {
            deref .outputAt(.resident + group) = 0
            deref blockAt(.push, Removed)      = 1
        }
    }

    mtd convergeView()
    {
        if cutGroup() >= blockWord(.push, ViewTotal)
        {
            return
        }

        .loadView(cutGroup())
        if not .isValid or not .hasFlag(ResidentFlag)
        {
            return
        }

        let thread  = Shader.localInvocationId().x
        let visited = .output(resolvedOf(.push, cutGroup()) + ResolvedVisited)
        for
        {
            if thread == 0
            {
                RemovedGroups = 0
            }

            Shader.workgroupBarrier()
            var place = thread
            while place < visited
            {
                let group = .output(.list + place)
                if .residentRefines(group) and not .keepsRefined(group)
                {
                    deref .outputAt(.resident + group) = 0
                    Shader.atomicOr(ref RemovedGroups, 1)
                }

                place += 64
            }

            Shader.memoryBarrier(.Buffer)
            Shader.memoryBarrier(.Workgroup)
            Shader.workgroupBarrier()
            let isDone = RemovedGroups == 0
            Shader.workgroupBarrier()
            if isDone
            {
                break
            }
        }
    }

    mtd reserveRun(run, count, room, asked: u32)->bool
    {
        var taken = Shader.atomicAdd(.outputAt(run), 0)
        for
        {
            Shader.atomicMax(.outputAt(asked), taken + count)
            if taken + count > room
            {
                return false
            }

            let seen = Shader.atomicCompareExchange(.outputAt(run), taken, taken + count)
            if seen == taken
            {
                return true
            }

            taken = seen
        }
    }

    mtd gateRun(view, record, gate: u32)->struct {run, classic: u32}
    {
        if (.output(record + 51) & ShadowFlag) != 0
        {
            let shadow = .output(record + ResolvedShadow)
            return {.view(shadow + ShadowRuns) + .view(gate + GateOrdinal), .view(shadow + ShadowClassic) + .view(gate + GateClassic)}
        }

        let pair     = seedOf(.push, view - .push.viewCount)
        let mirrored = pair.y & 1
        return {frameWord(.push, FrameCameraRuns) + .view(gate + GateOrdinal) * 2 + mirrored,
                .view(.push.seedTable + (pair.y >> 1) * PrimitiveWords + PrimitiveLevels + mirrored)}
    }

    mtd reserveRoom(view: u32)->bool
    {
        let run = .gateRun(view, resolvedOf(.push, view), .gate).run
        return .reserveRun(run, 1, .view(.gate + GateRoom), .view(.gate + GateFeedback) + FeedbackRun)
    }

    mtd emitClusters(isGated: bool)
    {
        let push   = .push
        let place  = .queueBegin() + cutIndex()
        let queued = .loadEntry(place, .queueLength())
        if queued == None or not .isValid
        {
            return
        }

        let group = queued & GroupMask
        let value = .refineOf(group)
        if value == 0
        {
            return
        }

        let gatedView = .gate != None
        if (isGated or .isLate) and
           gatedView and
           .choice != ChoiceClusters and
           .choice != ChoicePrefetch
        {
            return
        }

        if isGated and not gatedView
        {
            return
        }

        if isGated and .hasFlag(ShadowFlag) and not .residentRefines(group)
        {
            Shader.atomicOr(.outputAt(.view(.gate + GateFeedback) + 5), .view(.shadow + 26))
        }

        let counts = not isGated
        let lists  = not gatedView or isGated or .isLate
        let record = .groups + group * GroupWords
        if (queued & HiddenBit) != 0
        {
            if lists and .hasFlag(ResidentFlag) and .demand != None
            {
                let first = .table(record + 10)
                let end   = first + .table(record + 11)
                for cluster in first until end
                {
                    Shader.atomicMax(.outputAt(.demand + cluster), bitsOf(Swag.min(value, RootPriority)))
                }
            }

            return
        }

        let queue    = frameWord(push, FrameQueue)
        let view     = .output(queue + place * 2)
        let root     = .groupCount - 1
        let isTested = push.occlusion != 0 and .hasFlag(DrawFlag) and not .hasFlag(ShadowFlag)
        let hasPast  = isTested and .recalls()
        let bits     = .bits + VisibilityHeader
        let resident = .hasFlag(ResidentFlag)
        let demands  = lists and resident and .demand != None
        var wanted   = 0_u32
        var coneView: F32x4
        if .hasFlag(ConeFlag)
        {
            coneView = row(push.outputs, resolvedOf(push, view) + ResolvedCone)
        }

        var drawnCount = 0_u32
        var away       = 0_u32
        let firstChild = .table(record + 10)
        let childCount = .table(record + 11)
        for cluster in firstChild until firstChild + childCount
        {
            let entry  = .clusters + cluster * ClusterWords
            let source = .table(entry + 6)
            if demands
            {
                var isNeeded = group == root
                if not isNeeded
                {
                    let next          = not .residentRefines(group)
                    let drawsWanted   = source == None or .refineOf(source) == 0
                    let drawsResident = .residentRefines(group) and (source == None or not .residentRefines(source))
                    isNeeded = next or drawsWanted or drawsResident
                }

                if isNeeded
                {
                    Shader.atomicMax(.outputAt(.demand + cluster), bitsOf(Swag.min(value, RootPriority)))
                }
            }

            if .choice == ChoicePrefetch
            {
                continue
            }

            let wantedDraw = source == None or not (.refineOf(source) > 0)
            let isDrawn    = resident
                             ? .residentRefines(group) and (source == None or not .residentRefines(source))
                             : wantedDraw
            if not wantedDraw and not isDrawn
            {
                continue
            }

            if not .meetsFrustum(.box(entry, 0), .box(entry, 3))
            {
                continue
            }

            if wantedDraw and counts
            {
                wanted += .table(entry + 8)
            }

            if isDrawn and .hasFlag(DrawFlag)
            {
                let first = word(push.residency, .placements + cluster * 2)
                let chunk = word(push.residency, .placements + cluster * 2 + 1)
                if chunk == None
                {
                    continue
                }

                if not lists
                {
                    if not wantedDraw and not .hasFlag(ShadowFlag)
                    {
                        Shader.atomicOr(.outputAt(resolvedOf(push, view) + ResolvedMissing), 1)
                    }

                    drawnCount += 1
                    continue
                }

                if .hasFlag(ConeFlag) and .facesAway(entry, coneView)
                {
                    away += 1
                    continue
                }

                if .isLate
                {
                    if not occluded(push, .box(entry, 0), .box(entry, 3), .rows) and (not gatedView or .reserveRoom(view))
                    {
                        let count = .table(entry + 8)
                        Shader.atomicOr(at(push.visibility, bits + cluster / 32), 1_u32 << (cluster % 32))
                        let draw = appendDraw(push, .bucket + chunk, count, pageFirstIndex(first), first, .slot, None, 0)
                        if draw != None
                        {
                            discard appendDraw(push, .bucket + chunk + push.bucketCount, count, pageFirstIndex(first), first, .slot, draw, 0)
                        }
                    }

                    continue
                }

                var isEarly = true
                if isTested
                {
                    isEarly = not hasPast or (word(push.visibility, bits + cluster / 32) & (1_u32 << (cluster % 32))) != 0
                    let test = Shader.atomicAdd(.outputAt(1), 1)
                    if test < push.testCapacity
                    {
                        deref .outputAt(push.testBase + test * 2)     = view | (isEarly ? EarlyBit : 0)
                        deref .outputAt(push.testBase + test * 2 + 1) = cluster
                    }
                }

                var offset = 0.0_f32
                if .hasFlag(ShadowFlag) and source != None
                {
                    offset = float(push.tables, .groups + source * GroupWords + 6) * .scale
                }

                if isEarly
                {
                    discard appendDraw(push, .bucket + chunk, .table(entry + 8), pageFirstIndex(first), first, .slot, None, offset)
                }
            }
            else if isDrawn and not .hasFlag(MeasureFlag)
            {
                let slot = Shader.atomicAdd(.outputAt(0), 1)
                if slot < push.listCapacity
                {
                    deref .outputAt(push.listBase + slot * 2)     = view
                    deref .outputAt(push.listBase + slot * 2 + 1) = cluster
                }
            }
        }

        if wanted != 0 and view < push.viewCount
        {
            Shader.atomicAdd(.outputAt(HeaderWords + view), wanted)
        }

        if wanted != 0 and .gate != None
        {
            Shader.atomicAdd(.outputAt(resolvedOf(push, view) + ResolvedWanted), wanted)
        }

        if drawnCount != 0
        {
            Shader.atomicAdd(.outputAt(resolvedOf(push, view) + ResolvedDrawn), drawnCount)
        }

        if away != 0
        {
            Shader.atomicAdd(.outputAt(3), away)
        }
    }

    mtd clearBits()
    {
        let entry = .loadQueued()
        if entry == None or not .isValid
        {
            return
        }

        let group = entry & GroupMask
        if .push.occlusion == 0 or not .hasFlag(DrawFlag) or .hasFlag(ShadowFlag)
        {
            return
        }

        let seen = .push.visibility
        if .refineOf(group) != 0
        {
            let record     = .groups + group * GroupWords
            let firstChild = .table(record + 10)
            let childCount = .table(record + 11)
            let last       = (firstChild + childCount - 1) / 32
            var place      = firstChild / 32
            while place <= last
            {
                deref at(seen, .bits + VisibilityHeader + place) = 0
                place += 1
            }
        }

        if group == .groupCount - 1
        {
            deref at(seen, .bits)     = .slot
            deref at(seen, .bits + 1) = .mesh
            deref at(seen, .bits + 2) = .push.stamp
        }
    }

    mtd gateView(isFinal: bool)
    {
        let push = .push
        let view = cutIndex()
        if view < push.viewCount or view >= .viewTotal()
        {
            return
        }

        let record = resolvedOf(push, view)
        let gate   = .output(record + ResolvedGate)
        if .output(record + ResolvedValid) == 0 or
           gate == None or
           .output(record + ResolvedChoice) != 0
        {
            return
        }

        let flags    = .output(record + 51)
        let isCaster = (flags & ShadowFlag) != 0
        let feedback = .view(gate + GateFeedback)
        let runs     = .gateRun(view, record, gate)
        let isPooled = (flags & ClassicFlag) == 0
        let wanted   = .output(record + ResolvedWanted)
        let limit    = .output(record + ResolvedLimit)
        let hidden   = .output(record + ResolvedHidden)
        var cheaper  = isPooled and wanted <= limit
        if isPooled and hidden != 0 and not isFinal
        {
            let least   = Swag.max(wanted, .output(record + ResolvedLow))
            let most    = .output(record + ResolvedHigh)
            let isKnown = (hidden & Unbounded) == 0 and most <= None - wanted
            if least > limit
            {
                cheaper = false
            }
            else if isKnown and wanted + most <= limit
            {
                cheaper = true
            }
            else
            {
                deref .outputAt(record + ResolvedDescend) = 1
                Shader.atomicAdd(blockAt(push, Undecided), 1)
                return
            }

            Shader.atomicAdd(blockAt(push, BoundDecided), 1)
        }

        let prefetch = cheaper and
                       not isCaster and
                       .output(record + ResolvedLevel) == 0 and
                       .output(record + ResolvedMissing) != 0
        if cheaper and
           not prefetch and
           .reserveRun(runs.run, .output(record + ResolvedDrawn), .view(gate + GateRoom), feedback + FeedbackRun)
        {
            deref .outputAt(record + ResolvedChoice) = ChoiceClusters
            return
        }

        deref .outputAt(record + ResolvedChoice) = prefetch ? ChoicePrefetch : ChoiceClassic
        let level  = .output(record + ResolvedLevel)
        let levels = .view(gate)
        let words  = gate + GateWords + level * GateLevelWords
        let offset = isCaster ? .viewFloat(words) * float(push.outputs, record + 48) : 0.0_f32
        discard appendDraw(push, runs.classic + level, .view(words + 2), .view(words + 3), 0, .output(record + 54), None, offset)
        Shader.atomicAdd(.outputAt(feedback + FeedbackClassic), 1)
        if cheaper and not prefetch or not isPooled
        {
            Shader.atomicAdd(.outputAt(feedback + FeedbackOverflow), 1)
        }

        Shader.atomicMax(.outputAt(feedback + FeedbackTexels), .output(record + ResolvedTexels))
        Shader.atomicMax(.outputAt(feedback + FeedbackLevel), levels - level)
        if isCaster and level != 0 and level == .view(gate + GateResident)
        {
            Shader.atomicOr(.outputAt(feedback + 6), .view(.output(record + ResolvedShadow) + 26))
        }
    }
}

// Names the steps of the cut.
const StepSetup       = 0_u32
const StepWaveArgs    = 1_u32
const StepExpand      = 2_u32
const StepQueueArgs   = 3_u32
const StepRaise       = 4_u32
const StepResident    = 5_u32
const StepPassArgs    = 6_u32
const StepRemove      = 7_u32
const StepConverge    = 8_u32
const StepViewArgs    = 9_u32
const StepEmit        = 10_u32
const StepClear       = 11_u32
const StepGate        = 12_u32
const StepGatedEmit   = 13_u32
const StepPhase       = 14_u32
const StepTest        = 15_u32
const StepPhaseArgs   = 16_u32
const StepDescend     = 17_u32
const StepRequeue     = 18_u32
const StepDescendArgs = 19_u32

#[Swag.Shader.Compute(64)]
func clusterCut(push: Push)
{
    let argument = push.step >> 8
    let isFirst  = cutIndex() == 0
    var cut      = Cut{push: ref push, isLate: (push.step & LateStep) != 0, isDescent: (push.step & DescendStep) != 0}
    switch push.step & 0x3F
    {
    case StepSetup:
        cut.setupView()

    case StepExpand:
        cut.expandWave()

    case StepRaise:
        cut.raiseLevel(argument)

    case StepResident:
        cut.startResident()

    case StepRemove:
        cut.removeFailing()

    case StepConverge:
        cut.convergeView()

    case StepEmit:
        cut.emitClusters(false)

    case StepClear:
        cut.clearBits()

    case StepGate:
        cut.gateView(argument != 0)

    case StepGatedEmit:
        cut.emitClusters(true)

    case StepTest:
        cut.testGroups()

    case StepRequeue:
        cut.requeueHidden()

    case StepWaveArgs where isFirst:
        let begin = blockWord(push, WaveEnd)
        let end   = cut.queueLength()
        deref blockAt(push, WaveBegin) = begin
        deref blockAt(push, WaveEnd)   = end
        cut.writeArguments(WaveArgs, end - begin)

    case StepQueueArgs where isFirst:
        let length = cut.queueLength()
        cut.writeArguments(QueueArgs, length)
        deref at(push.outputs, 2)               = length - blockWord(push, Descended)
        deref at(push.outputs, SeedsTaken)      = blockWord(push, GatedSeeds)
        deref at(push.outputs, CameraPoolTaken) = blockWord(push, GatedPool)
        deref blockAt(push, ViewTotal)          = cut.viewTotal()

    case StepPassArgs where isFirst:
        let runs = argument != 0 or blockWord(push, Removed) != 0
        for i in 3_u32
        {
            deref blockAt(push, PassArgs + i) = runs ? blockWord(push, QueueArgs + i) : 0
        }

        deref blockAt(push, Removed) = 0

    case StepViewArgs where isFirst:
        let runs   = blockWord(push, Removed) != 0
        let groups = runs ? blockWord(push, ViewTotal) : 0
        deref blockAt(push, ConvergeArgs)     = Swag.min(groups, CutRow)
        deref blockAt(push, ConvergeArgs + 1) = cutRows(groups)
        deref blockAt(push, ConvergeArgs + 2) = 1
        if runs
        {
            deref at(push.outputs, 5) += 1
        }

    case StepPhase where isFirst:
        let length = cut.queueLength()
        deref blockAt(push, PhaseBegin) = length
        deref blockAt(push, WaveEnd)    = length

    case StepPhaseArgs where isFirst:
        let length = cut.queueLength()
        cut.writeArguments(QueueArgs, length - blockWord(push, PhaseBegin))
        deref at(push.outputs, 2) = length - word(push.outputs, RevivedGroups) - blockWord(push, Descended)

    case StepDescend where isFirst:
        let length = cut.queueLength()
        deref blockAt(push, DescendBegin) = length
        deref blockAt(push, WaveEnd)      = length

    case StepDescendArgs where isFirst:
        cut.writeArguments(QueueArgs, cut.queueLength() - blockWord(push, DescendBegin))

    default:
        break
    }
}
