#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the shader of the joint matrices.
struct JointPalettePush
{
    tables: U32x4     // Buffers of the frame array, of the inverse bind matrices and of the records, then the record count.
}

// An instance whose joints the pass completes.
struct JointPalette
{
    joints:      u32     // First element of its joints in the frame array.
    count:       u32
    inverseBind: u32     // First element of the inverse bind matrices of its skin.
    unused:      u32
}

// Returns a column of the product of two matrices for row vectors, of which only the first three columns are kept, as the last
// one is (0, 0, 0, 1): the weighted sum of the columns of the first matrix, then the translation of the second one.
func productColumn(first: [3] F32x4, second: F32x4)->F32x4
{
    var result = first[0] * second.x + first[1] * second.y + first[2] * second.z
    result.w += second.w
    return result
}

// Completes the joint poses of the frame's deformation array.
//
// Each pose, the transform of a joint to the space of its instance, becomes the joint matrix by taking the inverse bind
// matrix of the joint before it, in place. A workgroup completes the joints of one instance. The renderer does the same with
// [[productColumn]] on a device without compute.
#[Swag.Shader.Compute(64)]
func completeJoints(push: JointPalettePush)
{
    const RowLength = 65535_u32
    let group = Swag.Shader.workgroupId()
    let index = group.y * RowLength + group.x
    if index >= push.tables.w
    {
        return
    }

    // First joint element, joint count, first inverse bind element.
    let record = bufferAt!{JointPalette}(push.tables.z)[index]
    let poses  = writableAt!{F32x4}(push.tables.x)
    let binds  = bufferAt!{F32x4}(push.tables.y)
    var joint  = Swag.Shader.localInvocationIndex()
    while joint < record.count
    {
        // Elements hold the first three columns of row-vector matrices; the last is (0, 0, 0, 1).
        let place = record.inverseBind + joint * 3
        let bind  = cast([3] F32x4, [binds[place], binds[place + 1], binds[place + 2]])
        let first = record.joints + joint * 3
        for column in 3_u32
        {
            poses[first + column] = productColumn(bind, poses[first + column])
        }

        joint += 64
    }
}
