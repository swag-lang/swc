#global internal

using Core, Swag

// Each classic level expires after its own last demand. Only the finest recent level is
// needed for residency planning, since the renderer keeps a contiguous range above it.
struct MeshLevelRetention
{
    finest:     u32 = NoLevel
    remaining: [MeshCook.MaxLevels] u8
}

impl MeshLevelRetention
{
    const Lifetime = MeshStreaming.RetainedPlans + 1
    #assert(Lifetime <= Swag.U8.Max)

    mtd update(needed: u32)
    {
        var finest = needed
        if needed <= .finest
        {
            // Every earlier request expires no later, and was for a level this one also keeps.
            Memory.clear(.remaining.buffer, #sizeof(.remaining))
        }
        else
        {
            for ref plans, level in .remaining where deref plans
            {
                deref plans -= 1
                if deref plans
                {
                    finest = Math.min(finest, cast(u32, level))
                }
            }
        }

        if needed < MeshCook.MaxLevels
        {
            .remaining[needed] = cast(u8, Lifetime)
        }

        .finest = finest
    }
}

struct MeshPlanScratch
{
    steps:  Array!{MeshPlanStep}
    keys:   Array!{u64}
    needed: u64     // Bytes of the last plan that no finer level could give back, the visible roots included.
}

impl MeshPlanScratch
{
    const ClusterShare = 4_u64     // Part of the bytes left to the clusters: one in this many.

    // Plans the finest level each primitive with levels keeps within `budget` bytes of GPU
    // memory (`target`). The bytes no plan takes back come first: the primitives drawn whole and
    // the coarsest level of each, down to its proxy level when the traced scene takes one. Then the finer levels of every primitive, most needed first, a
    // resident level counting as needed twice as much so that levels do not trade places for a
    // small change of the view: each is taken while it fits, and a primitive whose next level
    // does not fit takes no finer one. A primitive the last frame drew takes no level finer than
    // the screen needs or a draw still shows (`needed`); one it did not draw keeps its resident
    // levels as candidates, least needed of all, until their memory goes to others.
    //
    // The proxy levels the traced scene has yet to take are bounded first ([[coarsenProxies]]).
    //
    // With cluster hierarchies, the roots of the visible ones, or a share of the bytes when it is more
    // (`ClusterShare`), are set aside before the finer levels, up to half of the bytes: clusters
    // replace those levels, and until a root is resident the camera asks for them. Room for the roots
    // alone would leave the page pool none to spare: each mesh that arrives would evict a root.
    // The share does not wait for a visible one: a moving view can go a few plans without feedback
    // of its draws, and a plan without room for clusters would empty the whole pool.
    // Returns the bytes left to the clusters, those of the roots included.
    mtd planMeshes!{T}(meshes: [..] T, active: [..] const u32, budget, wholeBytes: u64, levelError, shadowError: f32)->u64
        where ends .keys
        where ends .steps
    {
        var fixed  = wholeBytes
        var detail = 0_u64
        var roots  = 0_u64
        var clustered = false
        for index in active where meshes[index].rootBytes
        {
            clustered = true
            roots     += meshes[index].seen ? meshes[index].rootBytes : 0
        }

        let free   = budget - Math.min(budget, wholeBytes)
        let aside  = clustered ? Math.min(Math.max(roots, free / ClusterShare), free / 2) : 0
        let levels = budget - aside
        coarsenProxies!{T}(meshes, active, levels - Math.min(levels, wholeBytes))
        .steps.clear()
        .keys.clear()
        for index in active where meshes[index].levels.count
        {
            let streamed = ref meshes[index]
            let coarsest = cast(u32, streamed.levels.count - 1)
            let proxy    = streamed.base()
            for level in proxy to coarsest
            {
                fixed += streamed.levels[level].bytes
            }

            streamed.target = proxy
            switch streamed.stage
            {
            case .Paused, .Failed: streamed.needed = streamed.resident
            default: streamed.needed = streamed.seen or streamed.shadow > 0 ? Math.min(wantedMeshLevel!{T}(streamed, levelError, shadowError), streamed.drawn) : streamed.resident
            }

            streamed.recentLevels.update(streamed.needed)

            // Most frames can keep every requested level without ranking primitives.
            if fixed < levels and detail <= levels - fixed
            {
                streamed.target = Math.min(proxy, Math.min(streamed.needed, Math.max(streamed.recentLevels.finest, streamed.held())))
                for level in streamed.target until proxy
                {
                    detail += streamed.levels[level].bytes
                }
            }
        }

        .needed = fixed - wholeBytes + roots
        let left = budget > fixed ? budget - fixed : 0
        let held = Math.min(aside, left)
        var room = left - held
        if detail <= room
        {
            return room - detail + held
        }

        // Restore the mandatory levels before competing for the remaining space.
        // Equal priorities keep the original coarse-to-fine order.
        for index in active where meshes[index].levels.count
        {
            let streamed = ref meshes[index]
            let proxy    = streamed.base()
            streamed.target = proxy
            if not room or streamed.needed >= proxy
            {
                continue
            }

            for offset in reversed(proxy - streamed.needed)
            {
                let level    = streamed.needed + cast(u32, offset)
                let resident = level >= streamed.resident
                let need     = meshLevelPriority!{T}(streamed, level, levelError, shadowError) + (resident ? ResidentBonus : 0)
                .keys.add((cast(u64, ~orderedBits(need)) << 32) | .steps.count)
                .steps.add(MeshPlanStep{index, level})
            }
        }

        Slice.sort(.keys.toSlice())
        for key in .keys
        {
            let step     = .steps[key & 0xFFFF_FFFF]
            let streamed = ref meshes[step.mesh]
            if step.level + 1 != streamed.target
            {
                continue
            }

            let bytes = streamed.levels[step.level].bytes
            if bytes <= room
            {
                streamed.target = step.level
                room -= bytes
            }
        }

        // Unused room can keep a recent level, resident or on its way, even when a requested one did not fit.
        for index in active where meshes[index].levels.count
        {
            if not room
            {
                break
            }

            let streamed = ref meshes[index]
            let retained = Math.max(streamed.recentLevels.finest, streamed.held())
            while streamed.target > retained
            {
                let finer = streamed.target - 1
                let bytes = streamed.levels[finer].bytes
                if bytes > room
                {
                    break
                }

                streamed.target = finer
                room -= bytes
            }
        }

        return room + held
    }
}

// Moves the proxy levels the traced scene has yet to take to coarser ones, the heaviest first,
// until together they need at most half of what the coarsest levels leave of `room` bytes.
//
// The error of a proxy is chosen for the probe spacing alone. In a scene of many dense meshes, the
// proxies would exceed the memory, and since every plan holds them, leave none to what the camera
// sees. A proxy never becomes finer again, so that a primitive does not wait for a level that moves.
func coarsenProxies!{T}(meshes: [..] T, active: [..] const u32, room: u64)
{
    var coarsest, proxies, largest = 0_u64
    for index in active where meshes[index].levels.count
    {
        let streamed = ref meshes[index]
        let last     = cast(u32, streamed.levels.count - 1)
        coarsest += streamed.levels[last].bytes
        for level in streamed.base() until last
        {
            proxies += streamed.levels[level].bytes
            largest = Math.max(largest, streamed.levels[level].bytes)
        }
    }

    let share = (room - Math.min(room, coarsest)) / 2
    var limit = largest
    while proxies > share and limit
    {
        limit   /= 2
        proxies = 0
        for index in active where meshes[index].levels.count
        {
            let streamed = ref meshes[index]
            let last     = cast(u32, streamed.levels.count - 1)
            for level in streamed.base() until last
            {
                if streamed.levels[level].bytes > limit
                {
                    streamed.proxy = level + 1
                }
            }

            for level in streamed.base() until last
            {
                proxies += streamed.levels[level].bytes
            }
        }
    }
}

func meshNeed!{T}(streamed: *const T)->f32
{
    if streamed.priority <= 0
    {
        return MeshStreaming.PausedNeed
    }

    let caller = Math.log2(streamed.priority)
    if not streamed.seen and not streamed.shadow
    {
        return MeshStreaming.UnseenNeed + caller
    }

    return Math.log2(Math.max(streamed.coverage, MeshStreaming.MinMeasure)) + caller
}

// Urgency of level `level` of a primitive: its coarsest one comes with the first data; a
// finer one is needed as much as the error of the level above it covers pixels on screen, or
// texels of a shadow view, in shares of what each allows.
func meshLevelPriority!{T}(streamed: *const T, level: u32, levelError, shadowError: f32)->f32
{
    let coarsest = cast(u32, streamed.levels.count - 1)
    if level >= coarsest
    {
        return (MeshStreaming.CoarsePriority + meshNeed!{T}(streamed))
    }

    // The levels down to the proxy come right after the coarsest one, whatever the view.
    if level >= streamed.base()
    {
        return (MeshStreaming.CoarsePriority + meshNeed!{T}(streamed)) - MeshStreaming.ProxyLag
    }

    if streamed.priority <= 0
    {
        return MeshStreaming.PausedNeed
    }

    let caller = Math.log2(streamed.priority)
    if not streamed.seen and not streamed.shadow
    {
        return MeshStreaming.UnseenNeed + caller
    }

    let error  = streamed.levels[level + 1].error
    let screen = error * streamed.scale / Math.max(levelError, MeshStreaming.MinMeasure)
    let shadow = error * streamed.shadow / Math.max(shadowError, MeshStreaming.MinMeasure)
    return Math.log2(Math.max(Math.max(screen, shadow), MeshStreaming.MinMeasure)) + caller
}

// Returns the coarsest level of a primitive whose error covers at most `levelError` pixels
// where the last frame drew it, and at most `shadowError` texels where a shadow view drew
// it: the finest level it needs.
func wantedMeshLevel!{T}(streamed: *const T, levelError, shadowError: f32)->u32
{
    // A flat simplification can have no position error and still lose authored detail.
    if streamed.seen and streamed.scale > 0 and levelError == 0
    {
        return 0
    }

    var level = cast(u32, streamed.levels.count - 1)
    while level and (streamed.levels[level].error * streamed.scale > levelError or streamed.levels[level].error * streamed.shadow > shadowError)
    {
        level -= 1
    }

    return level
}

struct MeshPlanLevel
{
    bytes: u64
    error: f32
}

struct MeshPlanEntry
{
    index:    u32
    revision: u64
    first:    u64
    count:    u64
    levels:   [..] const MeshPlanLevel = []

    stage:    StreamedMeshStage
    seen:     bool
    traced:   bool     // Whether the traced scene held its proxy already, which `proxy` then leaves out.
    proxy:    u32
    resident: u32
    arriving: u32 = NoLevel     // Finer level whose read is asked for, or that fills its buffers.
    drawn:    u32
    recentLevels: MeshLevelRetention
    scale:    f32
    shadow:   f32
    coverage: f32
    priority: f32
    rootBytes: u64

    target: u32
    needed: u32
}

impl MeshPlanEntry
{
    // Finest level that has to be resident, whatever the views need.
    mtd const base()->u32 => Math.min(.proxy, cast(u32, .levels.count - 1))

    // Finest level a plan keeps when a view that wanted it a moment ago does not ask for it: a level on its
    // way counts as a resident one. A shadow view is not sampled at each plan, and a level given up at each of
    // those pauses would be read from the start again, without end for one that takes longer to arrive.
    mtd const held()->u32 => Math.min(.resident, .arriving)
}

struct CameraMeshDemand
{
    mesh:     u32
    scale:    f32
    coverage: f32
}

struct MeshCutRequest
{
    mesh:   u32
    level:  u32
    ticket: u64
}

struct MeshCutInput
{
    pack:      maybe *Streaming.Pack.Source
    groups:    [..] const MeshClusterGroup = []
    clusters:  [..] const MeshCluster = []
    threshold: f32
    priority:  f32
    asset:     string = ""
}

// Owns a queued cut and a cut on the worker. Pack metadata stays available until the work returns.
#[Swag.NoCopy]
struct MeshCutRequests
{
    work:    Swag.Work
    waiting: MeshCutRequest
    running: MeshCutRequest
    input:   MeshCutInput
    result:  Streaming.Request
    ticket:  u64
}

impl MeshCutRequests
{
    const InlinePages = 256_u64

    mtd const pending()->bool => .waiting.ticket or .running.ticket

    mtd enqueue(mesh, level: u32)->u64
    {
        if .waiting.ticket
        {
            return 0
        }

        .ticket += 1
        .waiting = {mesh, level, .ticket}
        return .ticket
    }

    mtd clear(loader: *Streaming.Loader)
    {
        .work.wait()
        if .result.isValid()
        {
            loader.release(.result)
        }

        .waiting = {}
        .running = {}
        .input   = {}
        .result  = {}
    }

    mtd publish(streaming: *MeshStreaming)
    {
        if not .running.ticket or .work.isPending()
        {
            return
        }

        let plan = .running
        let request = .result
        .running = {}
        .input   = {}
        .result  = {}
        let mesh = ref streaming.meshes[plan.mesh]
        if plan.level < mesh.levels.count
        {
            let slot = ref mesh.levels[plan.level]
            if slot.cutTicket == plan.ticket
            {
                slot.cutTicket = 0
                if mesh.stage == .Levels and mesh.pack and plan.level >= mesh.target and plan.level < mesh.resident and request.isValid()
                {
                    slot.request = request
                    streaming.owners.add(request.id(), plan.mesh)

                    // The loader may already have pumped the completion while the worker was returning.
                    let state = streaming.loader.state(request)
                    if state == .Ready or state == .Failed
                    {
                        streaming.deliver(request)
                    }

                    return
                }
            }
        }

        streaming.loader.release(request)
    }

    mtd dispatch(streaming: *MeshStreaming, scheduler: *StreamingScheduler)
    {
        if .running.ticket or not .waiting.ticket
        {
            return
        }

        let plan = .waiting
        .waiting = {}
        let mesh = ref streaming.meshes[plan.mesh]
        if mesh.stage != .Levels or plan.level >= mesh.levels.count
        {
            return
        }

        let slot = ref mesh.levels[plan.level]
        if slot.cutTicket != plan.ticket
        {
            return
        }

        if plan.level < mesh.target or plan.level >= mesh.resident or not mesh.pack
        {
            slot.cutTicket = 0
            return
        }

        let queue    = me
        let loader   = ref streaming.loader
        let priority = streaming.levelPriority(mesh, plan.level)
        slot.priority = priority
        .running      = plan

        // Streaming keeps the topology until clear joins this work. Residency changes leave the page descriptors alone.
        .input = {mesh.pack, mesh.clusters.groups.toSlice(), mesh.clusters.clusters.toSlice(),
                         slot.threshold, priority, mesh.profileName}
        let prepareBounds = streaming.prepareBounds
        scheduler.submit(ref .work, func|queue, scheduler, loader, prepareBounds|()
        {
            let span = scheduler.beginWork("Prepare classic mesh cut")
            defer span.finish()
            loader.batch(func|queue, loader, prepareBounds|()
            {
                let input = ref queue.input
                queue.result = requestMeshCut(loader, unwrap input.pack, input.groups, input.clusters,
                                              input.threshold, input.priority, input.asset, prepareBounds)
            })
        })
    }
}

struct MeshPlanPolicy
{
    budget:      u64
    wholeBytes:  u64
    levelError:  f32
    shadowError: f32
}

impl MeshPlanPolicy
{
    func capture(streaming: *const MeshStreaming, budget: u64)->MeshPlanPolicy
    {
        return {budget, streaming.wholeBytes, streaming.levelError, streaming.shadowError}
    }

    mtd const matches(other: MeshPlanPolicy)->bool
    {
        return .budget == other.budget and .wholeBytes == other.wholeBytes and
               .levelError == other.levelError and .shadowError == other.shadowError
    }

    // Bytes left to streamed detail beside the primitives drawn whole.
    mtd const detail()->u64 => .budget - Math.min(.budget, .wholeBytes)

    // Whether a plan made for this policy can still be applied under `now`. The budget follows the
    // device memory and moves at almost every frame of a large load: a plan that waited for it to
    // rest would never be applied. Admission still refuses what no longer fits, and the next plan
    // starts from the new budget. A trim or a change by more than a quarter needs a new plan first:
    // the old one would read levels that have no room, or drop levels that have some again.
    mtd const serves(now: MeshPlanPolicy)->bool
    {
        let planned = .detail()
        return .levelError == now.levelError and .shadowError == now.shadowError and
               (now.budget != 0 or .budget == 0) and
               now.detail() >= planned - planned / 4 and
               now.detail() - Math.min(now.detail(), planned / 4) <= planned
    }

    // What `bytes` that a plan of this policy left free become under `now`.
    mtd const remaining(bytes: u64, now: MeshPlanPolicy)->u64
    {
        let lost = .detail() - Math.min(.detail(), now.detail())
        return bytes - Math.min(bytes, lost)
    }
}

// Snapshots only the demand and level metadata needed to make a plan. The worker does not
// borrow live mesh records, since draws and cluster feedback read and update them.
#[Swag.NoCopy]
struct MeshPlanner
{
    scheduler:  maybe *StreamingScheduler
    work:       Swag.Work
    scratch:    MeshPlanScratch
    clusters:   ClusterPlanner
    headers:    MeshHeaderQueue
    cuts:       MeshCutRequests
    retireWork: Swag.Work

    entries:       Array!{MeshPlanEntry}
    levels:        Array!{MeshPlanLevel}
    active:        Array!{u32}
    running:       bool
    input:         u64
    inputRevision: u64
    output:        u64
    policy:        MeshPlanPolicy
    appliedPolicy: MeshPlanPolicy
    clusterBudget: u64

    residencyRevision: u64     // Changes to the LOD layout, decoded costs or final camera demand.
    capturedResidency: u64
    appliedResidency:  u64
    cameraDemand:      Array!{CameraMeshDemand}   // CPU demand before adding the batch's GPU samples.

    nextDelivery:    u64
    nextRequest:     u64
    requestsToVisit: u64     // Active meshes to revisit after applying a new budget or residency input.
    nextUpload:      u64
    nextCleanup:     u64

    // Most meshes a frame captures, applies and requests. The clock of the frame is the usual
    // limit: a slow frame of a large scene must not need tens of others to finish one plan.
    frameMeshes: u64 = 2048
}

impl MeshPlanner
{
    mtd const hasPendingResidency(streaming: *const MeshStreaming, budget: u64)->bool
    {
        return .requestsToVisit != 0 or .appliedResidency != .residencyRevision or
               not .appliedPolicy.matches(MeshPlanPolicy.capture(streaming, budget))
    }

    mtd captureCameraDemand(streaming: *const MeshStreaming)
    {
        for ref sample in .cameraDemand
        {
            let mesh = ref streaming.meshes[sample.mesh]
            sample.scale    = mesh.scale
            sample.coverage = mesh.coverage
        }
    }

    mtd clearPlan()
    {
        .entries.clear()
        .levels.clear()
        .active.clear()
        .running = false
        .input   = 0
        .output  = 0
    }

    mtd capture(streaming: *const MeshStreaming, budget: u64, clock: Time.Stopwatch)
        where ends .active
        where ends .entries
        where ends .levels
    {
        // Removing an active primitive moves the last entry into its position.
        if .inputRevision != streaming.active.revision
        {
            .clearPlan()
            .inputRevision = streaming.active.revision
        }

        if not .input
        {
            .capturedResidency = .residencyRevision
        }

        let active = streaming.active.items.toSlice()
        let end    = Math.min(active.count, .input + .frameMeshes)
        while .input < end and clock.elapsedMicroseconds() < streaming.slice(1500)
        {
            let index = active[.input]
            .input += 1
            let mesh = ref streaming.meshes[index]
            if mesh.levels.isEmpty()
            {
                continue
            }

            .active.add(cast(u32, .entries.count))
            .entries.add({index: index, revision: mesh.levelRevision, first: .levels.count, count: mesh.levels.count,
                          stage: mesh.stage, seen: mesh.seen, traced: mesh.traced, proxy: mesh.base(),
                          resident: mesh.resident, arriving: mesh.arriving(), drawn: mesh.drawn, recentLevels: mesh.recentLevels,
                          scale: mesh.scale, shadow: mesh.shadow, coverage: mesh.coverage, priority: mesh.priority, rootBytes: mesh.rootBytes})
            for level in mesh.levels
            {
                .levels.add({level.bytes, level.error})
            }
        }

        if .input != active.count
        {
            return
        }

        let planner = me
        let policy  = MeshPlanPolicy.capture(streaming, budget)
        .running = true
        .policy  = policy
        let scheduler = unwrap .scheduler
        scheduler.submit(ref .work, func|planner, scheduler, policy|()
        {
            let span = scheduler.beginWork("Plan mesh residency")
            defer span.finish()

            // Keep priority ties and application order in stable catalog order.
            func compare(left, right: MeshPlanEntry)->s32 => left.index <=> right.index
            let entries = planner.entries.toSlice()
            if not Slice.isSorted(entries, ref compare)
            {
                Slice.sort(entries, ref compare)
            }

            let levels = planner.levels.toSlice()
            for ref entry in planner.entries
            {
                entry.levels = levels[entry.first until entry.first + entry.count]
            }

            planner.clusterBudget = planner.scratch.planMeshes!{MeshPlanEntry}(planner.entries.toSlice(), planner.active.toSlice(), policy.budget,
                                                                               policy.wholeBytes, policy.levelError, policy.shadowError)
        })
    }
}

impl Renderer
{
    mtd prepareMeshPlan(streaming: *MeshStreaming, planner: *MeshPlanner, budget: u64)->bool
    {
        // A clock that never starts keeps every time limit below open.
        var clock: Time.Stopwatch
        if not streaming.untimed
        {
            clock.start()
        }

        let policy = MeshPlanPolicy.capture(streaming, budget)
        var published = false
        if planner.running and not planner.work.isPending()
        {
            // The device budget and both error tolerances can change between publication batches.
            if not planner.policy.serves(policy)
            {
                planner.clearPlan()
            }

            let end = Math.min(planner.entries.count, planner.output + planner.frameMeshes)
            while planner.output < end and clock.elapsedMicroseconds() < streaming.slice(700)
            {
                let entry = ref planner.entries[planner.output]
                planner.output += 1
                let mesh = ref streaming.meshes[entry.index]
                if not streaming.active.positions[entry.index] or
                   mesh.levelRevision != entry.revision or
                   mesh.levels.count != entry.count or
                   mesh.priority != entry.priority or
                   mesh.stage != entry.stage
                {
                    continue
                }

                mesh.target       = entry.target
                mesh.proxy        = mesh.traced or entry.traced ? mesh.proxy : Math.max(mesh.proxy, entry.proxy)
                mesh.needed       = entry.needed
                mesh.recentLevels = entry.recentLevels
                .dropMeshLevelsOf(streaming, mesh)
            }

            if planner.running and planner.output == planner.entries.count
            {
                published = true
                streaming.clusterBudget = planner.clusterBudget
                streaming.neededBytes   = planner.scratch.needed
                if not planner.appliedPolicy.matches(planner.policy) or planner.appliedResidency != planner.capturedResidency
                {
                    planner.requestsToVisit = streaming.active.items.count
                }

                planner.appliedResidency = planner.capturedResidency
                planner.appliedPolicy    = planner.policy
                planner.clearPlan()
            }
        }

        let arriving = .frameProfiler.beginJob("stream mesh headers")
        planner.headers.publish(streaming, clock)
        planner.cuts.publish(streaming)
        .frameProfiler.endJob(arriving)
        let delivering = .frameProfiler.beginJob("stream mesh requests")

        let meshes = streaming
        meshes.loader.batch(func|meshes, planner, clock|()
        {
            if planner.nextDelivery == meshes.delivered.count
            {
                planner.nextDelivery = 0
                meshes.delivered.clear()
                // Let new urgent completions overtake the notifications still in the loader.
                meshes.loader.pumpReady(ref meshes.delivered, meshes.slice(64))
            }

            // Give older headers a turn and leave time for whole meshes and ready levels.
            while not planner.headers.deferred.isEmpty() and
                  planner.headers.waiting.count < meshes.slice(MeshHeaderQueue.FrameHeaders) and
                  clock.elapsedMicroseconds() < meshes.slice(950)
            {
                meshes.deliver(planner.headers.deferred.popFront())
            }

            while planner.nextDelivery < meshes.delivered.count and clock.elapsedMicroseconds() < meshes.slice(1100)
            {
                meshes.deliver(meshes.delivered[planner.nextDelivery])
                planner.nextDelivery += 1
            }

            let count = meshes.active.items.count
            planner.requestsToVisit = Math.min(count, planner.requestsToVisit)
            if count
            {
                for _ in Math.min(count, planner.frameMeshes)
                {
                    if clock.elapsedMicroseconds() >= meshes.slice(1250)
                    {
                        break
                    }

                    planner.nextRequest %= count
                    meshes.followDemandOf(meshes.active.items[planner.nextRequest])
                    planner.nextRequest += 1
                    if planner.requestsToVisit
                    {
                        planner.requestsToVisit -= 1
                    }
                }
            }
        })

        .frameProfiler.endJob(delivering)
        planner.headers.dispatch(streaming, unwrap planner.scheduler)

        if not planner.retireWork.isPending()
        {
            let borrowed = planner.cuts.work.isPending() ? planner.cuts.input.pack : null
            if let pack = streaming.takeIdleRetiredPack(borrowed)
            {
                planner.scheduler.submit(ref planner.retireWork, func|pack|() { Memory.delete(pack) })
            }
        }

        if not planner.running and not streaming.active.items.isEmpty()
        {
            let capturing = .frameProfiler.beginJob("stream mesh capture")
            planner.capture(streaming, budget, clock)
            .frameProfiler.endJob(capturing)
        }

        planner.cuts.dispatch(streaming, planner.scheduler)
        return published or streaming.active.items.isEmpty()
    }
}
