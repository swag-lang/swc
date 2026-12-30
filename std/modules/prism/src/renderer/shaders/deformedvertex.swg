#global internal
#global namespace Shading

// The push constants of a draw that its morph targets and its joints deform.
//
// What deforms the vertices is in buffers of four floats: the array of the frame, with the joint matrices of each instance, three
// columns each, then its morph weights, four in each element; the offsets of the morph targets of the mesh; and its joint influences
// past the first four.
struct DeformedPush
{
    forward: ForwardPush
    range:   S32x4     // First joint element, joint count, first weight element and morph targets of an instance. For an instanced draw, only whether the mesh has joints, and its morph targets.
    morphs:  S32x4     // Vertices, elements of each vertex and target, then the element of the offset of the normal and of the tangent, negative for none. The one of the position comes first.
    buffers: U32x4     // Buffer table entries of the array of the frame, of the offsets, of the array of the previous frame and of the influences.
    skin:    S32x4     // Sets of influences past the first, then the elements of the array of the previous frame.
}

#assert(#sizeof(DeformedPush) == 112)

// The first columns of the matrix that the joints of a vertex make. The last one is that of any affine transform.
struct JointBlend
{
    columns: [3] F32x4
}

impl JointBlend
{
    // Adds the matrices of four joints, whose elements start at `first`.
    //
    // Each step rounds once, so that every pass finds the same place.
    mtd add(buffer: u32, first: s32, joints, weights: F32x4)
    {
        let elements = bufferAt!{F32x4}(buffer)
        for i in 4_u32
        {
            let weight = weights[i]
            if weight == 0
            {
                continue
            }

            let joint = first + cast(s32, joints[i]) * 3
            for column in 3_s32
            {
                .columns[column] = Swag.fusedMulAdd(splat4(weight), elements[joint + column], .columns[column])
            }
        }
    }

    mtd const place(v: F32x3)->F32x3
    {
        var result: [3] f32
        #[Swag.StrictFloat]
        for i in 3
        {
            let column = .columns[i]
            result[i] = Swag.fusedMulAdd(column.x, v.x, Swag.fusedMulAdd(column.y, v.y, Swag.fusedMulAdd(column.z, v.z, column.w)))
        }

        return [result[0], result[1], result[2]]
    }

    // Moves the normal and the tangent of a vertex, and returns whether the joints mirror it, as the sign of its side.
    mtd const turn(normal, tangent: *F32x3)->f32
    {
        let x = .columns[0].xyz
        let y = .columns[1].xyz
        let z = .columns[2].xyz

        // The cofactors turn oriented areas even when an axis collapses.
        let a        = Swag.vecCross(y, z)
        let b        = Swag.vecCross(z, x)
        let c        = Swag.vecCross(x, y)
        let n        = deref normal
        let isMirror = Swag.vecDot(x, a) < 0
        let area     = cast(F32x3, [Swag.vecDot(a, n), Swag.vecDot(b, n), Swag.vecDot(c, n)]) * (isMirror ? -1.0_f32 : 1.0)
        let squared  = Swag.vecDot(area, area)
        if squared > 1e-30
        {
            deref normal = area * (1 / Swag.sqrt(squared))
        }
        else if Swag.vecDot(n, n) == 0
        {
            deref normal = [0, 0, 1]
        }

        let t = deref tangent
        deref tangent = [Swag.vecDot(x, t), Swag.vecDot(y, t), Swag.vecDot(z, t)]
        return isMirror ? -1.0_f32 : 1.0
    }
}

// A vertex as it moves.
struct DeformedVertex
{
    position: F32x3
    normal:   F32x3
    tangent:  F32x3
    side:     f32     // Minus one where the joints mirror the vertex.
}

impl DeformedPush
{
    // Returns the ranges of an instance.
    mtd const rangeOf(instance: u32)->S32x4
    {
        if .forward.drawSlots == 0
        {
            return .range
        }

        let range = cast #bit (S32x4, drawRecordAt(.forward.drawTable, instance).deformation)
        return [range.x, range.y * .range.y, range.z, Swag.min(range.w, .range.w)]
    }

    // Returns the array of the previous frame. It ends before the ranges added since, whose instances have no older pose. The range
    // of a slot whose instance is new holds the pose of the one before: the last element of its previous transform is then zero.
    mtd const previousArray(range: S32x4, instance: u32)->u32
    {
        let frame  = bufferAt!{FrameConstants}(.forward.frame)
        var isKept = false
        if frame.previousTransforms.x != 0
        {
            isKept = bufferAt!{Columns4x4}(frame.previousTransforms.x)[instance][3].w != 0
        }

        return isKept and range.x < .skin.y ? .buffers.z : .buffers.x
    }

    // Moves a vertex by the morph targets, then by the joints.
    mtd const deform(vertex: *DeformedVertex, joints, weights: F32x4, buffer: u32, range: S32x4)
    {
        let index   = cast(s32, Swag.Shader.vertexIndex())
        let shares  = bufferAt!{F32x4}(buffer)
        let offsets = bufferAt!{F32x4}(.buffers.y)
        let stride  = .morphs.y
        let moves   = stride > (.morphs.z >= 0 ? 1_s32 : 0) + (.morphs.w >= 0 ? 1_s32 : 0)
        var four: F32x4
        for target in range.w
        {
            // An element holds the weights of four targets.
            if target & 3 == 0
            {
                four = shares[range.z + target / 4]
            }

            let weight = four[target & 3]
            if weight == 0
            {
                continue
            }

            let first = (target * .morphs.x + index) * stride
            if moves
            {
                vertex.position = Swag.fusedMulAdd(splat3(weight), offsets[first].xyz, vertex.position)
            }

            if .morphs.z >= 0
            {
                vertex.normal += offsets[first + .morphs.z].xyz * weight
            }

            if .morphs.w >= 0
            {
                vertex.tangent += offsets[first + .morphs.w].xyz * weight
            }
        }

        vertex.side = 1
        if range.y > 0
        {
            let matrix = .blend(buffer, range, joints, weights)
            vertex.position = matrix.place(vertex.position)
            vertex.side     = matrix.turn(ref vertex.normal, ref vertex.tangent)
        }
    }

    // Returns the matrix of the joints of a vertex, whose first influences are `joints` and `weights`.
    private mtd const blend(buffer: u32, range: S32x4, joints, weights: F32x4)->JointBlend
    {
        var result: JointBlend
        result.add(buffer, range.x, joints, weights)
        let influences = bufferAt!{F32x4}(.buffers.w)
        let first      = cast(s32, Swag.Shader.vertexIndex()) * .skin.x
        for set in .skin.x
        {
            let element = (first + set) * 2
            result.add(buffer, range.x, influences[element], influences[element + 1])
        }

        return result
    }
}

// Places the vertices of a mesh that its morph targets and its joints deform. The options have [[SurfaceOptions.Deformed]].
#[Swag.Shader.Vertex]
func placeDeformedSurface!{Key: u64, Options: u64}(#[Swag.Shader.StageInput] input: SurfaceInput!{Key, Options}, given: DeformedPush)->SurfaceVertex!{Key, Options}
{
    const HasBefore = SurfaceOptions{Options}.hasMotion()
    let push  = ref given
    let draw  = SurfaceDraw.of!{Key, Options}(ref push.forward)
    var moved = input
    var vertex: DeformedVertex
    vertex.position = input.position
    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        vertex.normal  = input.normal
        vertex.tangent = input.tangent.xyz
    }

    let range = push.rangeOf(draw.instance)
    var older = vertex
    if HasBefore
    {
        push.deform(ref older, input.joints, input.weights, push.previousArray(range, draw.instance), range)
    }

    push.deform(ref vertex, input.joints, input.weights, push.buffers.x, range)

    moved.position = vertex.position
    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        moved.normal  = vertex.normal
        moved.tangent = withAlpha(vertex.tangent, input.tangent.w * vertex.side)
    }

    return surfaceVertex!{Key, Options}(ref moved, older.position, ref push.forward, draw)
}
