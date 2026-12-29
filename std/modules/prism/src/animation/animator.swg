#global public

using Core, Core.Math

// Evaluates many [[Prism.AnimationInstance]] values as jobs of a [[Core.Threading.TaskGraph]].
//
// Instances are split into batches, one job per batch; each job poses its instances and writes
// them into the render world. Jobs write disjoint instances, and a render world only writes the
// ranges of the instances it is given, so no job waits for another. Once they are done, the
// instances and lights that clips show or hide are added and removed, and the animated materials
// are set, instance after instance: the last one of a scene decides the materials they share. The graph and its storage
// are kept from one call to the next: a frame that evaluates the same instances allocates
// nothing.
#[Swag.NoCopy]
struct Animator
{
    public batchSize: u32 = 16     // Instances one job evaluates.

    graph:     Threading.TaskGraph
    instances: [..] const (*AnimationInstance) = []
    world:     maybe *RenderWorld
}

impl Animator
{
    // Advances every player of `instances` by `seconds`, then evaluates them all into `world`.
    //
    // Returns once every instance is written. Fails only when a job raises, which evaluation does
    // not do today.
    mtd evaluate(instances: [..] const (*AnimationInstance), world: *RenderWorld, seconds: f32 = 0) fail
        where ends .graph
    {
        .instances = instances
        .world     = world
        defer
        {
            .instances = []
            .world     = null
        }

        let batch   = cast(u64, Math.max(.batchSize, 1))
        let batches = (instances.count + batch - 1) / batch
        let context = me
        var moved: Swag.AtomicFlag
        let changed = ref moved
        .graph.reset()
        for job in batches
        {
            discard .graph.add(func|context, job, seconds, changed|(_)
            {
                if context.evaluateBatch(job, seconds)
                {
                    changed.raise()
                }
            })
        }

        defer
        {
            if moved.isRaised()
            {
                world.notePlacementChange(depthChanged: true)
            }
        }

        try .graph.run()
        for instance in instances
        {
            instance.settle(world)
        }

        world.recastShadows()
    }
}

private impl Animator
{
    // Advances the instances of batch `job` and reports changed mesh placements.
    mtd evaluateBatch(job: u64, seconds: f32)->bool
    {
        let batch = cast(u64, Math.max(.batchSize, 1))
        let first = job * batch
        let end   = Math.min(first + batch, .instances.count)
        let world = unwrap .world
        var moved = false
        for index in first until end
        {
            let instance = .instances[index]
            let rig      = instance.animationRig()
            for ref player in instance.players where player.clip < rig.clipCount()
            {
                player.advance(seconds, rig.duration(player.clip))
            }

            if instance.evaluatePose(world)
            {
                moved = true
            }
        }

        return moved
    }
}
