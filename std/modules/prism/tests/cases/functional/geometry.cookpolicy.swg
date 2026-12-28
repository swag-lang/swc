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
