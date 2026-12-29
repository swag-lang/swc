#global private

using Core

// The project and its dependencies stay outside the test workspace.
#[Swag.TestTag("integration.unreal")]
#test
{
    let path = Env.variable("SWAGSCOPE_TEST_UNREAL_MAP")
    if path.isEmpty()
    {
        return
    }

    var opened = expect Viewers.Model.Unreal.load(path)
    let scene = ref opened.scene
    let report = ref opened.report
    Console.println("Unreal levels ", report.levels, " external actors ", report.externalActors,
                    " nodes ", scene.nodes.count, " meshes ", scene.meshes.count, " instances ", report.instances,
                    " triangles ", scene.triangleCount(), " missing ", opened.missing,
                    " substitutions ", opened.substituteMeshes, " images ", scene.images.count,
                    " streamed images ", report.streamedImages, " streamed bytes ", report.streamedImageBytes,
                    " streamed vertices ", report.streamedVertices, " issues ", report.issues.count)
    for issue in report.issues where issue.outcome != .Approximate
    {
        Console.println(issue.asset, " ", issue.detail)
    }

    Swag.require(scene.triangleCount() > 0 and not scene.bounds().isEmpty())
    for node in scene.nodes
    {
        Swag.require(node.mesh == Prism.NoMesh or node.mesh < scene.meshes.count)
    }

    for texture in scene.textures
    {
        Swag.require(texture.image == Prism.NoImage or texture.image < scene.images.count)
    }

    for file, index in scene.imageFiles where not file.path.isEmpty()
    {
        Swag.require(index < scene.images.count and scene.images[index].pixels.isEmpty())
        Swag.require((expect File.info(file.path)).size == file.size)
    }

    for mesh in scene.meshes
    {
        for part in mesh.primitives where not part.deferred.isEmpty()
        {
            let range = ref part.deferred.ranges[0]
            let data = expect File.readAllBytes(range.path)
            let decoded = expect part.deferred.decode([data.toSlice()])
            Swag.require(decoded.positions.count == part.deferred.vertexCount)
            Swag.require(decoded.indices.count == part.deferred.indexCount)
        }
    }

    if Env.variable("SWAGSCOPE_TEST_UNREAL_RENDER") == "1"
    {
        let view = expect Prism.View.open(shaderFallbacks: false)
        defer Prism.View.close(view)
        var camera: Prism.OrbitCamera
        camera.fit(scene.bounds())
        var settings: Prism.RenderSettings
        settings.setQuality(.Low)
        view.setRenderSettings(settings)
        view.setScene(#move opened.scene)
        for index in 120
        {
            let frame = expect view.render(camera, 320, 180, {0, 0, 0, 1})
            Swag.require(frame.width == 320 and frame.height == 180)
            let memory = view.memoryReport()
            if index >= 2 and not memory.meshMissing and not memory.imageMissing
            {
                Console.println("Frame ", index + 1, " streamed meshes ", memory.meshVisible,
                                " images ", memory.imageVisible, " mesh bytes ", memory.meshResident,
                                " image bytes ", memory.imageResident)
                Swag.require(view.frameFailure().isEmpty())
                return
            }
        }

        Swag.require(false, "Visible Unreal resources did not become drawable")
    }
}
