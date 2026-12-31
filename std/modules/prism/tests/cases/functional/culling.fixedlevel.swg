#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    var files = documentFiles()
    let path = writeSpheresDocument(ref files, 1, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    Swag.require(not renderer.primitives[0].vertices.isValid())

    let streaming = unwrap renderer.meshStreaming
    streaming.active.add(0)
    streaming.loadWhole(0, false)
    let request = streaming.meshes[0].request
    streaming.loader.waitFor(request)
    var spent: u64
    expect renderer.writeDelivery(streaming, {0, MeshStreaming.Whole, request}, ref spent, baseOnly: true)
    Swag.require(renderer.primitives[0].vertices.isValid() and not renderer.primitives[0].levelCount)
    renderer.refreshCullEligibility()
    Console.printf("fixed streamed geometry: % indices, gpu instance eligibility %\n",
                   renderer.primitives[0].indexCount, renderer.cullPrimitives[0])
    Swag.require(renderer.cullPrimitives[0], "the camera still excludes the resident fixed prototype from GPU instance culling")
}

// Only opaque meshes known to retain a single level skip the CPU camera draw list.
#test
{
    var smallFiles = documentFiles()
    var largeFiles = documentFiles()
    let smallPath = writeSpheresDocument(ref smallFiles, 2, 0)
    let largePath = writeSpheresDocument(ref largeFiles, 1, 2)
    var scene = expect Scene.load(smallPath.toString(), {deferMeshBuffers: true})
    var detailed = expect Scene.load(largePath.toString(), {deferMeshBuffers: true})
    scene.meshes.add(#move detailed.meshes[0])
    scene.meshes[1].primitives[0].material = cast(u32, scene.materials.count)
    scene.materials.add({alphaMode: .Blend, baseColor: {1, 1, 1, 0.5}})

    var device: RecordingDevice
    let gpu: IDevice = ref device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory}})
    expect renderer.upload(ref scene)
    Swag.require(renderer.cullPrimitives.count == 3)
    Swag.require(renderer.cullPrimitives[0] and not renderer.cullPrimitives[1] and not renderer.cullPrimitives[2])
}
