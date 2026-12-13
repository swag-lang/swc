#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A thousand skinned foxes, each playing one of the three clips at its own time, evaluated as
// task graph jobs into one render world: every frame poses 26 nodes and writes 24 joint matrices
// and a culling box per fox. The frame times of the jobs and of one thread are printed.
#[Swag.TestTag("stress")]
#test
{
    const Count  = 1000
    const Frames = 30

    let scene = expect Scene.load(testFixturePath("khronos/fox.glb"))
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    var instances: Array!{*AnimationInstance}
    defer
    {
        for instance in instances
        {
            Memory.delete(instance)
        }
    }

    for index in Count
    {
        let instance = Memory.new!{AnimationInstance}()
        deref instance = AnimationInstance.create(ref rig)
        let column = cast(f32, index % 32)
        let row    = cast(f32, index / 32)
        instance.root = Matrix4x4.createTranslation({column * 150, 0, row * 150})
        instance.players.add(AnimationPlayer{clip: cast(u32, index % 3), time: cast(f32, index) * 0.013})
        instance.attach(ref world)
        instances.add(instance)
    }

    Swag.require(world.instanceCount() == Count + 1)

    var animator: Animator
    let revisionBefore = world.placementRevision
    instances[0].root = Matrix4x4.createTranslation({1, 0, 0})
    expect animator.evaluate(instances.toSlice(), ref world, 1 / 60.0)
    Swag.require(world.placementRevision != revisionBefore)

    // Steady frames: measure the parallel evaluation.
    var watch: Time.Stopwatch
    watch.start()
    for Frames
    {
        expect animator.evaluate(instances.toSlice(), ref world, 1 / 60.0)
    }

    watch.stop()
    let inJobs = cast(f64, watch.elapsedMicroseconds()) / Frames / 1000

    // The same frames on one thread.
    watch.reset()
    watch.start()
    for Frames
    {
        for instance in instances
        {
            instance.evaluate(ref world)
        }
    }

    watch.stop()
    let sequential = cast(f64, watch.elapsedMicroseconds()) / Frames / 1000
    Console.printf("animation of % skinned instances: % ms per frame in jobs, % ms on one thread\n", Count, inJobs, sequential)

    // Every fox stays inside the boxes culling sees.
    let joint = rig.skins[0].joints[0]
    let box   = world.bounds()
    for instance in instances
    {
        let point = instance.nodeWorld(joint).transformPoint({0, 0, 0})
        Swag.require(point.x >= box.min.x and
                     point.x <= box.max.x and
                     point.z >= box.min.z and
                     point.z <= box.max.z)
    }
}
