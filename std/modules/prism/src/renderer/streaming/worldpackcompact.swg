#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math, Core.Errors

struct CompactCell
{
    const Version         = 1_u32
    const MaximumCellSize = 64_f32     // Half of one horizontal quantization step stays below 0.5 mm.
    version: u32          = Version
    side:    f32
}

struct CompactPlacement
{
    height: f32
    scale:  f32
    x, z:   u16
    mesh:   u16
    flags:  u16
    right:  [2] u16
    up:     [2] u16
}

#assert(#sizeof(CompactCell) == 8 and #sizeof(CompactPlacement) == 24)

impl CompactPlacement
{
    private const Unit    = 65_535_f32
    private const Inverse = 1 / Unit
    private const Epsilon = 0.00002_f32

    private func quantize(value: f32)->u16 => cast(u16, Math.round(Math.clamp(value, 0, 1) * Unit))

    private func encodeAxis(axis: Vector3)->[2] u16
    {
        let packed = Shading.encodeOctahedral(vectorOf(axis))
        return [quantize(packed.x), quantize(packed.y)]
    }

    private func decodeAxis(axis: [2] u16)->Vector3
        => vector3Of(Shading.decodeOctahedral([axis[0] * Inverse, axis[1] * Inverse]))

    func encode(placement: *const StreamCellPlacement, side: f32, result: *CompactPlacement)->bool
    {
        let matrix = ref placement.transform
        let anchor = matrix.transformPoint(Vector3.Zero)
        if placement.mesh > Swag.U16.Max or
           anchor.x < 0 or
           anchor.x > side or
           anchor.z < 0 or
           anchor.z > side
        {
            return false
        }

        let right = matrix.transformDirection(Vector3.UnitX)
        let up    = matrix.transformDirection(Vector3.UnitY)
        let back  = matrix.transformDirection(Vector3.UnitZ)
        let scale = right.length()
        if not Math.isFinite(scale) or scale <= 0
        {
            return false
        }

        let r = right / scale
        let u = up / scale
        let b = back / scale
        if not r.isFinite() or
           not u.isFinite() or
           not b.isFinite() or
           Math.abs(r.dot(u)) > Epsilon or
           Math.abs(u.dot(u) - 1) > Epsilon or
           (r.cross(u) - b).length() > Epsilon
        {
            return false
        }

        deref result = {height: anchor.y, scale: scale, x: quantize(anchor.x / side), z: quantize(anchor.z / side),
                        mesh: cast(u16, placement.mesh), right: encodeAxis(r), up: encodeAxis(u)}
        return true
    }

    mtd const decode(side: f32, meshes: u64, firstMesh: u32)->StreamCellPlacement fail
    {
        if .mesh >= meshes or
           .flags or
           not Math.isFinite(.scale) or
           .scale <= 0 or
           not Math.isFinite(.height)
        {
            fail InvalidFormatError{"a compact world placement has invalid fields"}
        }

        let right = decodeAxis(.right)
        let up    = decodeAxis(.up)
        if Math.abs(right.dot(up)) > 0.001
        {
            fail InvalidFormatError{"a compact world placement has invalid rotation axes"}
        }

        let back = right.cross(up).normalized()
        let r    = right * .scale
        let u    = back.cross(right) * .scale
        let b    = back * .scale
        let x    = .x * Inverse * side
        let z    = .z * Inverse * side
        return {firstMesh + .mesh, Matrix4x4{[[r.x, r.y, r.z, 0], [u.x, u.y, u.z, 0],
                                              [b.x, b.y, b.z, 0], [x, .height, z, 1]]}}
    }
}
