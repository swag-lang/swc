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

// Static cutout meshes have the same topology and coverage requirements when
// the importer keeps their geometry in the source file or decodes it up front.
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
        let path = writeWavesDocument(ref files, 32, 0.02, triangles, primitives: 3)
        for deferred in [false, true]
        {
            var scene = expect Scene.load(path, {deferMeshBuffers: deferred})
            scene.materials.add(Material{alphaMode: .Opaque})
            scene.materials.add(Material{alphaMode: .Mask})
            scene.materials.add(Material{alphaMode: .Blend})
            for ref primitive, index in scene.meshes[0].primitives
            {
                primitive.material = cast(u32, index)
                Swag.require(primitive.deferred.isEmpty() != deferred)
            }

            var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false,
                                                       cook: {directory: directory, onDemand: false}})
            expect renderer.upload(ref scene)
            for material in 3
            {
                var paged = false
                if let streaming = renderer.meshStreaming
                {
                    let stream = streaming.byPrimitive[material]
                    if stream != MeshStreaming.NotStreamed
                    {
                        paged = streaming.meshes[stream].cook.paged
                    }
                }

                Swag.require(paged == (triangles >= Min and material != 2), "decoded and file-range meshes must agree on cluster admission")
            }
        }
    }
}
