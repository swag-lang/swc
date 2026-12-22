#global private

using Core, Core.Math

// Importers: each fixture format, rendered on the CPU device through the one renderer, is a golden
// image. The images prove the decoders end to end: geometry, node transforms and materials.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    const names: [?] string = ["cube.gltf", "nodes.gltf", "materialmaps.gltf", "transparency-mask.glb", "duo-split.glb"]
    var seen: Array!{Pixel.Image}
    for name in names
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        var image = expect rig.shoot(ref scene, 64)
        goldenCheck(ref image, Format.toString("cpu/importers/%", Path.fileNameWithoutExtension(name)))
        for other in seen
        {
            requireDifferent(image, other, 20, "two fixtures render the same image")
        }

        seen.add(#move image)
    }
}

// The tinted glass and the lights of a scene show the same image once written to USD and read back.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    var scene = expect Prism.Scene.load(testFixturePath("duo-split.glb"))
    var read  = roundTripUsd(scene, .Package)
    let given = expect rig.shoot(ref scene, 64)
    let image = expect rig.shoot(ref read, 64)
    Swag.require(countDifferent(given, image) == 0)
}

// The meshopt-compressed cube, with its buffers inlined, decodes into the same scene.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    var json = expect File.readAllText(testFixturePath("meshopt-cube.gltf"))
    json.replace("../bin/meshopt-cube-compressed.bin", Format.toString("data:application/octet-stream;base64,%", Base64.encode((expect File.readAllBytes(testFixturePath("meshopt-cube-compressed.bin"))).toSlice())))
    json.replace("../bin/meshopt-cube-fallback.bin", Format.toString("data:application/octet-stream;base64,%", Base64.encode((expect File.readAllBytes(testFixturePath("meshopt-cube-fallback.bin"))).toSlice())))
    var scene = expect Prism.Scene.decode(json, "")
    var image = expect rig.shoot(ref scene, 64)
    goldenCheck(ref image, "cpu/importers/meshopt-cube")

    // Without the extension every view comes from the fallback buffer: the same image.
    json.replace("KHR_meshopt_compression", "EXT_unknown_compression")
    var plain      = expect Prism.Scene.decode(json, "")
    let plainImage = expect rig.shoot(ref plain, 64)
    Swag.require(countDifferent(image, plainImage) == 0)
}

// OBJ, PLY and STL: concave polygons, smoothing groups, MTL materials and stored colors all show.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    for name in ["star.obj", "torus.ply", "steps.stl"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        var image = expect rig.shoot(ref scene, 96)
        goldenCheck(ref image, Format.toString("cpu/importers/%", Path.fileNameWithoutExtension(name)))
    }
}

// A scene written as a USDZ package and read back renders the same image: geometry, node
// transforms, texture maps and a skin keep what the renderer reads.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    for name in ["cube.gltf", "nodes.gltf", "materialmaps.gltf", "skin-eight-influences-animated.gltf"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        let bytes = expect Prism.Usd.encode(scene, .Package)
        var back  = expect Prism.Scene.decode(bytes.toSlice(), "")
        let image = expect rig.shoot(ref scene, 64)
        let again = expect rig.shoot(ref back, 64)
        Swag.require(countDifferent(image, again) == 0, name)
    }
}
