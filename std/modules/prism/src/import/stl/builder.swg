#global namespace Stl

using Core, Core.Math

// Cosine of the largest angle, 60 degrees, between a facet normal and its winding. Rounding and
// smoothing stay below it; a normal beyond it is reversed, stale or random.
private const MinNormalCosine = 0.5_f64

// Collects the unshared triangles of one solid after the other into a scene.
struct Builder
{
    options:   ImportOptions
    scene:     Scene         // The solids already ended.
    primitive: Primitive     // Triangles of the current solid.
    name:      String        // Name of the current solid.

    private vertexCount: u64     // Vertices of the solids already ended.
}

impl Builder
{
    // Fails when `count` more facets would exceed the limits of the import.
    mtd const checkFacets(count: u64) fail
    {
        // STL gives one index per vertex, so one total stands for both.
        let total       = .vertexCount + .primitive.positions.count + count * 3
        let maxVertices = Math.min(.options.maxVertices, Swag.U32.Max)
        if total > maxVertices
        {
            fail limitError("STL scene exceeds the limit of % output vertices", maxVertices)
        }

        if total > .options.maxIndices
        {
            fail limitError("STL scene exceeds the limit of % triangle indices", .options.maxIndices)
        }
    }

    // Adds one facet with finite corners, and returns whether it was kept: a facet without area is
    // dropped. The caller checks the limits first.
    mtd addFacet(stated, a, b, c: Vector3)->bool
        where ends .primitive.indices
        where ends .primitive.normals
        where ends .primitive.positions
    {
        let normal = facetNormal(stated, a, b, c)
        if normal.isZero()
        {
            return false
        }

        let first     = cast(u32, .primitive.positions.count)
        let positions = .primitive.positions.emplaceAddress(3)
        positions[0] = a
        positions[1] = b
        positions[2] = c

        let normals = .primitive.normals.emplaceAddress(3)
        normals[0] = normal
        normals[1] = normal
        normals[2] = normal

        let indices = .primitive.indices.emplaceAddress(3)
        indices[0] = first
        indices[1] = first + 1
        indices[2] = first + 2
        return true
    }

    // Moves the current solid to a mesh and a node of the scene. A solid without facets gives none.
    mtd endSolid() fail
        where ends .scene.meshes
        where ends .scene.nodes
        where ends .scene.roots
    {
        if not .primitive.positions.isEmpty()
        {
            if .scene.nodes.count >= .options.maxNodes
            {
                fail limitError("STL scene exceeds the limit of % nodes", .options.maxNodes)
            }

            .vertexCount += .primitive.positions.count

            var mesh: Mesh
            mesh.name = .name
            mesh.primitives.add(#move .primitive)
            .primitive = {}

            let index = cast(u32, .scene.nodes.count)
            .scene.meshes.add(#move mesh)
            .scene.nodes.add(Node{name: .name, mesh: index})
            .scene.roots.add(index)
        }

        .name.clear()
    }

    // Ends the last solid and returns the scene.
    mtd finish()->Scene fail
        where ends .scene.meshes
        where ends .scene.nodes
        where ends .scene.roots
    {
        try .endSolid()
        if .scene.meshes.isEmpty()
        {
            fail invalidError("STL document contains no facets with an area")
        }

        return #move .scene
    }
}

// Returns the unit normal of a facet, or zero for a facet without area.
//
// The winding decides which side is the front, as it does for culling. The stated normal is kept,
// made unit, when it agrees with the winding: it is more precise on a thin facet. One that is
// missing, not finite, or too far from the winding is replaced by the normal of the winding.
private func facetNormal(stated, a, b, c: Vector3)->Vector3
{
    // Double precision holds the products of any finite corners, however small or large the facet.
    let abX = cast(f64, b.x) - a.x
    let abY = cast(f64, b.y) - a.y
    let abZ = cast(f64, b.z) - a.z
    let acX = cast(f64, c.x) - a.x
    let acY = cast(f64, c.y) - a.y
    let acZ = cast(f64, c.z) - a.z

    let x      = abY * acZ - abZ * acY
    let y      = abZ * acX - abX * acZ
    let z      = abX * acY - abY * acX
    let length = Math.sqrt(x * x + y * y + z * z)
    if length == 0
    {
        return {}
    }

    if stated.isFinite()
    {
        let statedX      = cast(f64, stated.x)
        let statedY      = cast(f64, stated.y)
        let statedZ      = cast(f64, stated.z)
        let statedLength = Math.sqrt(statedX * statedX + statedY * statedY + statedZ * statedZ)
        let cosine       = statedX * x + statedY * y + statedZ * z
        if statedLength > 0 and cosine >= MinNormalCosine * length * statedLength
        {
            return {cast(f32, statedX / statedLength),
                    cast(f32, statedY / statedLength),
                    cast(f32, statedZ / statedLength)}
        }
    }

    return {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
}
