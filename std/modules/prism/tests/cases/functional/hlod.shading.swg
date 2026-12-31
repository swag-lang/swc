#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Compare the interpolated frame of an affine instance with a freshly baked
// proxy, a cached proxy and the vertex data decoded from a cluster page.
#test
{
    var scene  = texturedSquares(1, {})
    let source = ref scene.meshes[0].primitives[0]
    source.normals[0] = {1, 0, 0}
    source.normals[1] = {0, 1, 0}
    source.tangents.add([{0, 0, 1, 1}, {0, 0, 1, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}])

    var model = Matrix4x4.createScale({4, 2, 1})
    model.m[1, 0] = 0.75
    let placements: [1] StreamCellPlacement = [{0, model}]
    let normalMatrix = model.inverted().transposed()
    let normal       = normalMatrix.transformDirection(source.normals[0] * 0.3 + source.normals[1] * 0.2 + source.normals[2] * 0.5).normalized()
    let tangent      = model.transformDirection(source.tangents[0].xyz() * 0.3 + source.tangents[1].xyz() * 0.2 + source.tangents[2].xyz() * 0.5).normalized()

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let options = CookOptions{directory: directory, racyWindow: 0}
    var stats: Cook.CacheStats
    for attempt in 2_u32
    {
        let proxy = expect scene.buildHlod(placements, ratio: 1, cook: options, cookStats: ref stats)
        Swag.require(stats.localHits == attempt)
        let part    = ref proxy.primitives[0]
        let streams = GeometryStreams.build(part)
        let view    = streams.view(part.indices.toSlice())

        func compareFrame(view: GeometryView, normal, tangent: Vector3, tolerance: f32)
        {
            let a            = ref view.vertices[view.indices[0]]
            let b            = ref view.vertices[view.indices[1]]
            let c            = ref view.vertices[view.indices[2]]
            let bakedNormal  = (a.normal * 0.3 + b.normal * 0.2 + c.normal * 0.5).normalized()
            let bakedTangent = (a.tangent.xyz() * 0.3 + b.tangent.xyz() * 0.2 + c.tangent.xyz() * 0.5).normalized()
            Swag.check((bakedNormal - normal).length() < tolerance, "the proxy changed the interpolated normal")
            Swag.check((bakedTangent - tangent).length() < tolerance, "the proxy changed the interpolated tangent")
        }

        compareFrame(view, normal, tangent, 1e-5)
        let vertices: [4] u32 = [0, 1, 2, 3]
        var page:     Array!{u8}
        ClusterPage.encode(ref page, geometryHead(part, streams), view, vertices, ClusterGrid.of(view, 0))
        let decoded = expect ClusterPage.decode(page.toSlice())
        compareFrame(decoded.view(), normal, tangent, 0.002)
    }
}
