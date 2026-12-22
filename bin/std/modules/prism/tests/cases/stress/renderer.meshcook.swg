#global private

using Core, Core.Math

// Times the classic cook and then repeats the surface check over its emitted levels.
func measureClassicCook(shape: *const Primitive, name: string)
{
    var watch: Time.Stopwatch
    watch.start()
    let cooked = MeshCook.cook(shape)
    let cookUs = watch.elapsedMicroseconds()
    Swag.require(cooked.levels.count > 1)

    var hash = Hash.xxHash64(MeshCook.descriptorOf(cooked).toSlice())
    for level in cooked.levels
    {
        hash = Hash.xxHash64(level.toSlice(), hash)
    }

    var deviationUs   = 0_u64
    var deviationHash = 0_u64
    for level in cooked.levels.toSlice()[1 to]
    {
        let geometry = expect geometryOf(level.toSlice())
        var positions: Array!{Vector3}
        positions.reserve(geometry.view.vertices.count)
        for vertex in geometry.view.vertices
        {
            positions.add(vertex.position)
        }

        watch.reset()
        watch.start()
        let distance = sampledDeviation(shape.positions.toSlice(), positions.toSlice(), geometry.view.indices, MeshCook.MeasuredSamples)
        deviationUs   += watch.elapsedMicroseconds()
        deviationHash = Hash.xxHash64(bytesOf(Swag.makeSlice(ref distance, 1)), deviationHash)
    }

    Console.printf("%: % levels in % us, hash %, deviation % us, hash %\n", name, cooked.levels.count, cookUs, hash, deviationUs, deviationHash)
}

#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 400, 0.025)
    let scene = expect Scene.load(path.toString())
    measureClassicCook(ref scene.meshes[0].primitives[0], "waves")
}

#[Swag.TestTag("stress.meshcook.small")]
#test
{
    let lathe = lathePrimitive(8)
    measureClassicCook(ref lathe, "lathe")
}
