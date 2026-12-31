#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A late weld and a late flattened triangle both refine the grid. Existing
// duplicate positions and degenerate faces do not require a finer lattice.
#[Swag.TestTag("stress")]
#test
{
    const Side = 1024_u32
    const Count = Side * Side
    var vertices: Array!{Vertex}
    vertices.resize(Count + 5)
    for index in Count
    {
        vertices[index].position = {cast(f32, index % Side), cast(f32, index / Side), 0}
    }

    let negativeZero = cast #bit (f32, 0x80000000_u32)
    vertices[Count].position     = {negativeZero, 0, 0}
    vertices[Count + 1].position = {0, 0, 1.0 / 256.0}
    vertices[Count + 2].position = {0, 0, 2}
    vertices[Count + 3].position = {1, 0, 2}
    vertices[Count + 4].position = {2, 1.0 / 512.0, 2}

    const Faces = 65537_u64
    var indices: Array!{u32}
    indices.resize(Faces * 3)
    indices[indices.count - 3] = Count + 2
    indices[indices.count - 2] = Count + 3
    indices[indices.count - 1] = Count + 4
    let view = GeometryView{vertices: vertices.toSlice(), indices: indices.toSlice(), extras: []}
    let grid = ClusterGrid.of(view, 0)
    Swag.require(not grid.exactPositions and grid.positionExponent == -8)
    Swag.require(grid.position(vertices[Count].position) == grid.position(vertices[0].position))
    Swag.require(grid.position(vertices[Count + 1].position) != grid.position(vertices[0].position))
    Swag.require(grid.position(vertices[Count + 4].position).y != 0)
}
