using Swag

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias U32x4 = #simd [4] u32

struct CullPush
{
    viewProjection: [4] F32x4
    viewport:       F32x4
    buffers:        U32x4
    draw:           U32x4
}

// Kinds of the blocks of shapes, records of a block, and vertices drawn for each record.
const KindWire       = 4_u32
const KindSolid      = 5_u32
const BlockRecords   = 256_u32
const RecordVertices = 6_u32

func transform(m: [4] F32x4, v: F32x4)->F32x4 => m[3] * v.w + m[2] * v.z + m[1] * v.y + m[0] * v.x

func record(table, index: u32)->U32x4 => Gpu.readBuffer!{U32x4}(0, 2, table)[index]

func outside(push: *const CullPush, low, high: F32x3, margin: F32x2)->bool
{
    var place: [4] F32x4 = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
    if push.draw.w != 0
    {
        let x = cast #bit (F32x4, record(push.draw.z, push.draw.w))
        let y = cast #bit (F32x4, record(push.draw.z, push.draw.w + 1))
        let z = cast #bit (F32x4, record(push.draw.z, push.draw.w + 2))
        place = [[x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0], [x.w, y.w, z.w, 1]]
    }

    var toClip: [4] F32x4
    for i in 4
    {
        toClip[i] = transform(push.viewProjection, place[i])
    }

    var all = 31_u32
    for i in 8_u32
    {
        let corner: F32x4 = [i & 1 != 0 ? high.x : low.x, i & 2 != 0 ? high.y : low.y, i & 4 != 0 ? high.z : low.z, 1]
        let clip          = transform(toClip, corner)
        let sideX         = clip.w * (1 + margin.x)
        let sideY         = clip.w * (1 + margin.y)
        var sides         = 0_u32
        sides |= clip.x < -sideX ? 1_u32 : 0
        sides |= clip.x > sideX ? 2_u32 : 0
        sides |= clip.y < -sideY ? 4_u32 : 0
        sides |= clip.y > sideY ? 8_u32 : 0
        sides |= clip.w < push.viewport.z ? 16_u32 : 0
        all   &= sides
    }

    return all != 0
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func cull(push: CullPush)
{
    let index = Gpu.globalInvocationId().x
    if index >= push.buffers.w
    {
        return
    }

    let info = record(push.buffers.x, index * 3)
    let low  = cast #bit (F32x4, record(push.buffers.x, index * 3 + 1))
    let high = cast #bit (F32x4, record(push.buffers.x, index * 3 + 2))
    let kind = info.x & 255
    let used = info.z

    var args:  U32x4
    var reach: f32 = 0
    if kind == KindWire or kind == KindSolid
    {
        if info.y < push.draw.y
        {
            let range = record(push.buffers.y, info.y * 2)
            reach = low.w * cast #bit (f32, record(push.buffers.y, info.y * 2 + 1).x)
            let first = index * BlockRecords / 2
            args = kind == KindWire ? [range.y * RecordVertices, used / 2, range.x * RecordVertices, first] : [range.w, used / 2, range.z, first]
        }
    }
    else
    {
        args = [used * RecordVertices, 1, index * BlockRecords * RecordVertices, 0]
    }

    let isScreen = (info.x >> 16) & 1 != 0
    if not isScreen and
       used > 0 and
       outside(ref push, low.xyz - reach, high.xyz + reach, high.w * 2.8284271 / push.viewport.xy)
    {
        args.y = 0
    }

    Gpu.buffer!{U32x4}(0, 2, push.buffers.z)[push.draw.x + index] = args
}
