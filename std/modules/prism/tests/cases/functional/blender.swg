#global private

using Core, Core.Math

// Saved in Blender 4.3 and 5.3 from one concave face with a UV map. Two objects share the
// mesh, and the second is a translated child of the rotated first.
#test
{
    for name in ["concave-4.3.blend", "concave-5.3.blend"]
    {
        let path  = testFixturePath(name)
        let model = expect Scene.load(path)
        requireCounts(model, 2, 1, 0, 0, 6)
        Swag.require(model.roots.count == 1 and model.roots[0] == 0)
        Swag.require(model.nodes[0].name == "Outline" and model.nodes[1].name == "Outline instance")
        Swag.require(model.nodes[0].children.count == 1 and model.nodes[0].children[0] == 1)
        Swag.require(model.nodes[0].mesh == 0 and model.nodes[1].mesh == 0)
        Swag.require(model.meshes[0].name == "Concave outline")

        let part = ref model.meshes[0].primitives[0]
        Swag.require(part.positions.count == 5 and part.texCoords().count == 5)
        var area = 0_f32
        for triangle in part.triangleCount()
        {
            let a      = part.positions[part.indices[triangle * 3]]
            let b      = part.positions[part.indices[triangle * 3 + 1]]
            let c      = part.positions[part.indices[triangle * 3 + 2]]
            let normal = (b - a).cross(c - a)
            Swag.require(normal.z > 0)
            area += normal.z / 2
        }

        Swag.require(Math.abs(area - 4.5) < 1e-5)
        let uv = part.texCoords()
        for point, index in part.positions
        {
            Swag.require(Math.abs(uv[index].x - point.x / 3) < 1e-5)
            Swag.require(Math.abs(uv[index].y - (1 - point.y / 2)) < 1e-5)
        }

        let transforms = model.worldTransforms()
        Swag.require(transforms[0].transformPoint({}).isEqualEpsilon({1, 3, -2}, 1e-5))
        let child = transforms[0].transformPoint({5, 0, 0})
        Swag.require(transforms[1].transformPoint({}).isEqualEpsilon(child, 1e-5))

        let bytes      = expect File.readAllBytes(path)
        let raw        = expect Compress.Zstd.decompress(bytes.toSlice(), 1024 * 1024)
        let recognized = expect Scene.decode(raw.toSlice(), "")
        Swag.require(recognized.triangleCount() == 6)

        var gzip: Compress.Gzip
        let packed     = expect gzip.compress(raw.toSlice())
        let compressed = expect Scene.decode(packed.toSlice(), name)
        Swag.require(compressed.triangleCount() == 6)
        requireError(try Scene.decode(packed.toSlice(), ""), Errors.UnsupportedFormatError)

        requireError(try Scene.decode(raw.toSlice()[until raw.count - 1], ".blend"),
                     Errors.InvalidFormatError)
        requireError(try Scene.load(path, {maxVertices: 4}), Errors.OverflowError)
        requireError(try Scene.load(path, {maxIndices: 8}), Errors.OverflowError)
        requireError(try Scene.load(path, {maxNodes: 1}), Errors.OverflowError)
        requireError(try Scene.decode(raw.toSlice(), "asset.blend", options: {maxInputBytes: raw.count - 1}),
                     Errors.OverflowError)
    }
}
