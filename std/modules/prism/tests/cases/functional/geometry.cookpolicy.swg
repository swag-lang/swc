#global #[Swag.StrictSafety]
#global private

using Core

// The same source can be cooked by builds with different floating-point
// policies. Print the actual keys so runs of those builds can be compared.
#test
{
    var files = documentFiles()
    let path     = writeWavesDocument(ref files, 64, 0)
    let deferred = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let eager    = expect Scene.load(path.toString())
    let file     = ref deferred.meshes[0].primitives[0].deferred
    Swag.require(not file.isEmpty())

    var cache: Cook.Cache
    var keys:  [2] Cook.Key
    let policy = geometryCookCodegen()
    for paged, index in [false, true]
    {
        var recipe = MeshCook.recipe(file, paged)
        let first = recipe.parameters.count - policy.count
        Swag.require(recipe.parameters[first until recipe.parameters.count] == policy)
        let key = expect cache.keyOf(recipe)
        recipe.parameters[first] ^= 1
        Swag.require((expect cache.keyOf(recipe)) != key)
        keys[index] = key
    }

    let mesh    = ref eager.meshes[0].primitives[0]
    let streams = GeometryStreams.build(mesh)
    let head    = geometryHead(mesh, streams)
    let driverFma = #run Swag.compiler().getBuildCfg()!.backend.math.fma
    Console.printf("geometry keys: fma=% classic=% paged=% eager=%\n",
                   driverFma, keys[0].toString(), keys[1].toString(),
                   EagerMeshCook.key(streams.view(mesh.indices.toSlice()), head).toString())
}

// The same static geometry should take the same cluster path whether it was
// decoded or left in a file. Decide against every selectable material.
// A decoded mesh with no cook is paged only when cooking is on demand. A file-range one needs
// no cook for that, and keeps it off so that its classic geometry arrives whole.
#test
{
    const Min = cast(u32, MeshPageCook.MinTriangles)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    for triangles in [Min - 1, Min, Min + 1]
    {
        var files = documentFiles()
        let path = writeWavesDocument(ref files, 32, 0.02, triangles, primitives: 5)
        for deferred in [false, true]
        {
            var scene = expect Scene.load(path, {deferMeshBuffers: deferred})
            scene.materials.add(Material{alphaMode: .Opaque})
            scene.materials.add(Material{alphaMode: .Mask})
            scene.materials.add(Material{alphaMode: .Blend})
            scene.variants.add("Alternate")
            for ref primitive, index in scene.meshes[0].primitives
            {
                primitive.material = index < 3 ? cast(u32, index) : 0
                Swag.require(primitive.deferred.isEmpty() != deferred)
            }

            scene.meshes[0].primitives[3].variants.add({variant: 0, material: 1})
            scene.meshes[0].primitives[4].variants.add({variant: 0, material: 2})

            var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false,
                                                       cook: {directory: directory, onDemand: not deferred}})
            expect renderer.upload(ref scene)
            for part in 5
            {
                var paged = false
                if let streaming = renderer.meshStreaming
                {
                    let stream = streaming.byPrimitive[part]
                    if stream != MeshStreaming.NotStreamed
                    {
                        paged = streaming.meshes[stream].cook.paged
                    }
                }

                let eligible = triangles >= Min and part != 2 and part != 4
                if paged != eligible
                {
                    Console.printf("cluster admission: % triangles, deferred=%, part %, paged=%\n", triangles, deferred, part, paged)
                }

                Swag.require(paged == eligible, "decoded and file-range meshes must agree on cluster admission")
            }

            if triangles == Min
            {
                if deferred
                {
                    renderer.setMeshStreamingActive(0, true)
                    Threading.waitUntil("the blend variant's classic geometry is ready", func|renderer = ref renderer|()->bool
                    {
                        discard expect renderer.serviceStreaming()
                        return renderer.primitives[4].indexCount == Min * 3
                    })
                }

                Swag.require(renderer.primitives[4].indexCount == Min * 3)
                expect renderer.setVariant(ref scene, 0)
                Swag.require(renderer.primitives[3].material == 1 and renderer.primitives[4].material == 2)
                Swag.require(renderer.primitives[4].indexCount == Min * 3)
                expect renderer.setVariant(ref scene, NoVariant)
                Swag.require(renderer.primitives[4].material == 0 and renderer.primitives[4].indexCount == Min * 3)
            }
        }
    }
}
