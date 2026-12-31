#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A million placements share the same 131,072-triangle source and are extracted by the renderer.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 256, 0.07)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.nodes.clear()
    scene.roots.clear()
    let receiver: [1] Scatter.Triangle  = [{{0, 0, 0}, {0, 0, 2_000}, {2_000, 0, 0}}]
    let palette:  [1] Scatter.Prototype = [{mesh: 0, randomYaw: false}]
    let count = expect Scatter.place(ref scene, receiver, palette)
    Swag.require(count == 1_000_000 and scene.nodes.count == 1 and scene.meshes.count == 1)
    Swag.require(scene.meshes[0].primitives[0].deferred.indexCount == 3 * 131_072)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.instanceCount() == count and world.instancesOf(0).count == count)
}
