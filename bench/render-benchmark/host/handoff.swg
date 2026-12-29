#global private

using Core, Core.Math, Core.Threading

const Placements = 1024_u32
const Warmup     = 8_u32
const Samples    = 100_u32
const FinalTick  = 3_u64

struct FinalTickDelivery
{
    handoff: *WorldHandoff
    source:  *const RenderWorld
    request: RenderView
    result:  WorldDelivery
}

func deliverFinalTick(thread: *const Thread)
{
    let delivery = expect cast(*FinalTickDelivery, thread.userParam)
    delivery.result = delivery.handoff.deliverFrame(delivery.source, [delivery.request], FinalTick, originRevision: 2)
}

func waitForPublishedPacket(handoff: *WorldHandoff, ready: u32)
{
    var timeout: Time.Stopwatch
    timeout.start()
    for
    {
        for index in 3_u32 where Swag.atomicLoad(ref handoff.states[index]) == ready
        {
            return
        }

        Swag.require(timeout.elapsedMilliseconds() < 5_000, "final world packet did not arrive")
        Thread.yield()
    }
}

func transitionTarget(gpu: IDevice, target: TargetHandle, before, after: ResourceState)->SubmitTicket fail
{
    var commands: CommandList
    commands.barrier(Barrier.ofTarget(target, .Color, before, after))
    let lists: [1] *const CommandList = [ref commands]
    return try gpu.submit({lists: lists})
}

func placement(index: u32, z: f32)->Matrix4x4
{
    return Matrix4x4.createTranslation({cast(f32, index % 32) * 0.2 - 3.2, cast(f32, index / 32) * 0.2 - 3.2, z})
}

func replayFinalTick(renderer: *Renderer, gpu: IDevice, scene: *const Scene, request: RenderView, replaceMirror: bool)->[3] u64 fail
{
    var source, mirror, replacement: RenderWorld
    source.extract(scene)
    var instances: [Placements] InstanceHandle
    for ref instance, index in instances
    {
        deref instance = source.add(0, placement(cast(u32, index), 0))
    }

    var handoff: WorldHandoff
    var frame:   WorldFrameSnapshot
    let first = handoff.writer
    Swag.require(handoff.publishFrame(ref source, [request], 0))
    let published = Swag.atomicLoad(ref handoff.states[first])
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1)
    Swag.require(handoff.publishFrame(ref source, [request], 1, originRevision: 1))
    Swag.require(handoff.publishFrame(ref source, [request], 2, originRevision: 1))
    for index in Placements / 16
    {
        let slot = index * 16
        source.setTransform(instances[slot], placement(slot, 0.25))
    }

    var delivery = FinalTickDelivery{handoff: ref handoff, source: ref source, request: request}
    delivery.request.camera.distance = 6
    var producer: Thread
    try producer.init(ref deliverFinalTick, ref delivery)
    try producer.start()
    defer if producer.isValid()
    {
        handoff.cancelDelivery()
        producer.wait()
    }

    Threading.waitUntil("the final minimap tick is blocked by two queued packets",
                        func|ref handoff|()->bool => Swag.atomicLoad(ref handoff.deliveryWaiting) != 0)
    let resumed = Time.monotonicTicks()
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 2 and frame.simulationTick() == 2)
    waitForPublishedPacket(ref handoff, published)

    let chosen = replaceMirror ? ref replacement : ref mirror
    if replaceMirror
    {
        // The queued final delta has no baseline on the replacement. Its receipt frees the
        // packet and asks the blocked producer for a complete snapshot of the same tick.
        Swag.require(handoff.receiveFrame(chosen, ref frame) == 0 and frame.simulationTick() == 2)
        waitForPublishedPacket(ref handoff, published)
    }

    Swag.require(handoff.receiveFrame(chosen, ref frame) == 1)
    let received = Time.monotonicTicks()
    Swag.require(frame.simulationTick() == FinalTick and frame.originRevision() == 2 and frame.views()[0].camera.distance == 6)

    var reports:  [1] ViewSubmission
    var exchange: ViewTargetExchange
    let lease = exchange.reserve(0)
    let renderStarted = Time.monotonicTicks()
    try renderer.renderViews(chosen, frame.views(), reports)
    let rendered = Time.monotonicTicks()
    let report = ref reports[0]
    let draw   = report.tickets[cast(u32, QueueKind.Graphics)]
    Swag.require(report.status == .Submitted and draw.isValid())
    let ready = try transitionTarget(gpu, request.target, .ColorTarget, .ShaderRead)
    Swag.require(ready.value > draw.value and exchange.publish(lease, request.target, ready, report.serial))
    try gpu.wait(ready)
    let presented = exchange.take(ready.value)
    let taken = Time.monotonicTicks()

    Swag.require(presented.lease == lease and presented.serial == report.serial and presented.ready == ready)
    Swag.require(exchange.release(lease) and exchange.isDrained(ready.value) and not exchange.take(ready.value).lease.isValid())
    Swag.require(try producer.waitFor(5_s))
    Swag.require(delivery.result == .Received and chosen.instanceCount() == Placements)
    for instance in instances
    {
        Swag.require(chosen.contains(instance) and chosen.transform(instance).m[3, 2] == source.transform(instance).m[3, 2])
    }

    try report.waitForUses(gpu)
    try gpu.wait(try transitionTarget(gpu, request.target, .ShaderRead, .ColorTarget))
    return [received - resumed, rendered - renderStarted, taken - rendered]
}

#test
{
    let cache = expect Path.absolute("shader-cache")
    expect Directory.create(cache, recurse: true)
    let native = expect Prism.openVulkanDevice({cacheDirectory: cache, shaderFallbacks: false, rayQueries: false,
                                              validation: Env.variable("SWAG_PRISM_VALIDATION") == "1"})
    defer VulkanDevice.close(native)
    let gpu: IDevice = native
    let target = expect gpu.createTarget({width: 48, height: 48, sampled: true})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene: Scene
    var mesh: Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, {0, 0.1, 0}, {0.1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move triangle)
    scene.meshes.add(#move mesh)
    expect renderer.upload(ref scene)
    let request = RenderView{view: renderer.createView(), target,
                             camera: {distance: 5, halfHeight: 3.2, sceneRadius: 5},
                             settings: {neutralLighting: true, samples: 1}}

    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1" ? 1_u32 : 0_u32
    Console.printf("host clock %\n", Time.monotonicFrequency())
    for tick in Warmup + Samples
    {
        for order in 2_u32
        {
            let mode = (tick + order + reverse) % 2
            let spans = expect replayFinalTick(ref renderer, gpu, ref scene, request, mode != 0)
            if tick >= Warmup
            {
                Console.printf("handoff sample % % % % %\n", mode, tick - Warmup, spans[0], spans[1], spans[2])
            }
        }
    }

    renderer.destroyView(request.view)
    let stats = native.stats()
    Swag.require(stats.stateMismatches == 0 and stats.validationMessages == 0)
}
