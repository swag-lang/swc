#global internal
#global namespace Shading

// The push constants of the shader of the joint matrices.
struct JointPalettePush
{
    tables: U32x4     // Buffers of the frame array, of the inverse bind matrices and of the records, then the record count.
}

// Completes the joint poses of the frame's deformation array.
//
// Each pose, the transform of a joint to the space of its instance, becomes the joint matrix by taking the inverse bind
// matrix of the joint before it, in place. A workgroup completes the joints of one instance. It mirrors
// `jointMatrixColumns` of the renderer, which tests it.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func completeJoints(push: JointPalettePush)
{
    const RowLength = 65535_u32
    let group = Swag.Gpu.workgroupId()
    let index = group.y * RowLength + group.x
    if index >= push.tables.w
    {
        return
    }

    // First joint element, joint count, first inverse bind element.
    let record = bufferAt!{U32x4}(push.tables.z)[index]
    let poses  = writableAt!{F32x4}(push.tables.x)
    let binds  = bufferAt!{F32x4}(push.tables.y)
    var joint  = Swag.Gpu.localInvocationIndex()
    while joint < record.y
    {
        // Elements hold the first three columns of row-vector matrices; the last is (0, 0, 0, 1).
        let bind  = record.z + joint * 3
        let bind0 = binds[bind]
        let bind1 = binds[bind + 1]
        let bind2 = binds[bind + 2]
        let first = record.x + joint * 3
        for column in 3_u32
        {
            let pose = poses[first + column]
            var made = bind0 * pose.x + bind1 * pose.y + bind2 * pose.z
            made.w += pose.w
            poses[first + column] = made
        }

        joint += 64
    }
}
