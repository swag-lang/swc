#global internal

using Core

// Names a target resource of a [[RenderGraph]] frame; the zero value names nothing.
struct GraphResource
{
    id: u32
}

impl GraphResource
{
    mtd const isValid()->bool => .id != 0
}

// Names a pass of a [[RenderGraph]] frame.
struct GraphPass
{
    id: u32
}

// Work a pass of a [[RenderGraph]] does, which decides the shader stages of its accesses.
enum GraphPassKind
{
    Graphics    // Draws, between passes of the command list.
    Compute     // Dispatches.
    Copy        // Copies only.
}

// How a pass of a [[RenderGraph]] uses a resource.
//
// Each usage needs one [[Prism.ResourceState]]; the graph moves the resource between them.
enum GraphUsage
{
    Sampled             // A target's color image, or a texture, sampled by shaders.
    ColorTarget         // A target drawn into: its color and depth images.
    DepthRead           // A target's depth image, tested or sampled without writes.
    StorageRead         // A buffer read as storage.
    StorageWrite        // A buffer read and written as storage.
    IndirectArgument    // A buffer of indirect draw or dispatch arguments.
    VertexInput         // A buffer of vertex attributes or indices.
    UniformRead         // A buffer of constants.
    CopySource          // A resource read by a copy.
    CopyDest            // A resource written by a copy.
    DepthTarget         // A depth texture drawn into by a depth pass.
}

impl GraphUsage
{
    // Reports whether the usage writes the resource.
    func isWrite(me)->bool => me == .ColorTarget or me == .StorageWrite or me == .CopyDest or me == .DepthTarget
}

// Records the GPU work of one pass of a [[RenderGraph]].
//
// A pass learns the physical resources it declared from the graph, and records into its own
// command list. Passes are recorded by parallel jobs: `record` may run on any worker thread at the
// same time as the other passes of the frame, so it reads the frame's shared data and writes only
// its own state and `commands`. The graph has already recorded the barriers the pass needs before
// it, and declared the list explicit: a pass records no barrier for the resources it declared.
interface IRenderPass
{
    // Records the pass into `commands`, after the barriers that precede it.
    mtd record(graph: *const RenderGraph, commands: *CommandList)
}

// Kind of resource a [[RenderGraph]] frame declares.
enum GraphResourceKind
{
    Target
    Buffer
    Texture     // A texture of the caller, declared with [[RenderGraph.importTexture]].
}

// One resource declared for the frame.
struct GraphResourceEntry
{
    name:        string               // Name for diagnostics.
    kind:        GraphResourceKind
    desc:        TargetDesc           // Description of a transient target.
    physical:    TargetHandle         // Target used this frame: the imported one, or one of the pool.
    buffer:      BufferHandle         // Imported buffer.
    texture:     TextureHandle        // Texture declared with `importTexture`.
    imported:    bool                 // Whether the resource belongs to the caller and outlives the frame.
    written:     bool                 // Whether a pass declared so far writes it.
    needed:      bool                 // Whether a live pass, or the caller, uses its content.
    lastUse:     u32                  // Last live pass that uses it, in execution order.
    importState: ResourceState        // State an imported resource enters and leaves the frame in.
    state:       GraphState           // State while the frame's barriers are computed.
    lastPass:    u32                  // One more than the last live pass whose barriers used it.
}

// State of one resource as the barriers of the frame leave it.
struct GraphState
{
    main:   ResourceState             // Only image of a buffer or texture, or color image of a target.
    depth:  ResourceState             // Depth image of a target.
    stages: ShaderStages              // Stages of a shader state of `main`.
    queue:  QueueKind                 // Queue that last used the resource.
}

// One pass declared for the frame.
struct GraphPassEntry
{
    name:        string
    kind:        GraphPassKind
    queue:       QueueKind
    firstAccess: u32                  // First entry of the pass in `accesses`.
    accessCount: u32
    live:        bool                 // Whether the pass contributes to an imported resource.
    firstBarrier: u32                 // First barrier recorded before the pass, in `barriers`.
    barrierCount: u32
    query:        u32                 // One more than the first of the two queries timing the pass, zero when untimed.
}

// One resource a pass uses.
struct GraphAccess
{
    resource: u32                     // Index in `resources`.
    usage:    GraphUsage
}

// A barrier recorded after a pass: the release of a queue transfer, or the return of an imported
// resource to the state it entered the frame in.
struct GraphPostBarrier
{
    pass:    u32
    barrier: Barrier
}

// A pass that must wait for a pass of another queue.
struct GraphWait
{
    pass:     u32
    producer: u32
}

// A transient target kept between frames.
struct PooledTarget
{
    desc:     TargetDesc
    handle:   TargetHandle
    held:     bool                    // Whether a resource of the current frame uses it.
    lastUsed: u64                     // Frame that last used it.
    state:    GraphState              // State the last frame left it in.
}

// Orders the GPU passes of one frame from the resources they declare, owns their transient
// targets, and computes the barriers between them.
//
// Each frame, the renderer declares resources, imported from the caller or transient targets,
// then the passes in the order they run with the usage each makes of each resource, and executes
// the graph with one recorder per pass. Execution drops the passes whose output reaches no
// imported resource, gives each transient target a physical target from a pool kept between
// frames (two resources whose lifetimes do not overlap share one), and computes the state every
// resource must be in for each pass and the [[Prism.Barrier]] values that move it there. It then
// records every live pass into its own explicit command list, its barriers first, from parallel
// jobs of a task graph, and submits the lists in order on the device thread, one submission per run
// of passes on the same queue.
//
// A pass runs on a queue. When a resource moves to a pass of another queue, the graph records the
// release of a queue transfer after the last pass that used it, its acquisition before the next
// pass, and makes the submission of that pass wait for the submission of the first. An imported
// resource enters the frame in the state its import names and leaves it in that state again. The
// state of a pooled target carries over from frame to frame, so its first barrier of a frame
// waits for the accesses of the previous frame; a transient resource never reads the content a
// previous one left, so that barrier discards it.
//
// With a profiler, the graph marks its compilation, recording and submission as jobs, and times
// every live pass that does not run on the copy queue with two timestamps: one before the barriers
// that precede the pass, one after those that follow it.
//
// The graph owns pooled targets of the device it executes on; release them with
// [[RenderGraph.release]] before the device goes.
#[Swag.NoCopy]
struct RenderGraph
{
    resources:   Array!{GraphResourceEntry}
    passes:      Array!{GraphPassEntry}
    accesses:    Array!{GraphAccess}
    barriers:    Array!{Barrier}               // Barriers before each pass, pass after pass.
    post:        Array!{GraphPostBarrier}      // Barriers after passes, in pass order.
    waits:       Array!{GraphWait}             // Cross-queue dependencies between passes.
    lists:       Array!{CommandList}           // Command list of each pass, kept between frames.
    submitted:   Array!{*const CommandList}    // Lists of one submission.
    waitTickets: Array!{SubmitTicket}          // Waits of one submission.
    passTickets: Array!{SubmitTicket}          // Ticket of the submission of each pass.
    tickets:     Array!{SubmitTicket}          // Ticket of each submission of the last execution.
    jobs:        Threading.TaskGraph           // Recording jobs.
    pool:        Array!{PooledTarget}
    frame:       u64
    badRead:     u32                           // One more than the first resource read before any write.
    profiler:    maybe *FrameProfiler          // Measures the executions, when set.
    queryPool:   QueryPoolHandle               // Pool of the timestamps of the execution, invalid when untimed.
}

impl RenderGraph
{
    // Frames a pooled target stays alive unused, enough for a few frames in flight.
    const RetainFrames = 3_u64

    mtd opDrop()
    {
        Swag.assert(.pool.isEmpty(), "release the render graph's targets before dropping it")
    }

    // Destroys every pooled target on `device`.
    mtd release(device: IDevice)
    {
        for pooled in .pool
        {
            device.destroyTarget(pooled.handle)
        }

        .pool.clear()
    }

    // Starts the declarations of a new frame, forgetting those of the previous one.
    mtd begin()
    {
        .resources.clear()
        .passes.clear()
        .accesses.clear()
        .barriers.clear()
        .post.clear()
        .waits.clear()
        .badRead = 0
        .frame   += 1
    }

    // Declares the caller's `target`, whose content is the frame's result.
    //
    // Its color image enters the frame in `state` and leaves it in that state, and its depth
    // image in `DepthWrite`.
    mtd importTarget(name: string, target: TargetHandle, state: ResourceState = .ColorTarget)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Target, physical: target, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares the caller's `buffer`, which enters and leaves the frame in `state`.
    mtd importBuffer(name: string, buffer: BufferHandle, state: ResourceState = .AnyRead)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Buffer, buffer: buffer, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares a renderable texture of the caller that passes draw into and read.
    //
    // Unlike an imported target, the texture is not a result of the frame: a pass that writes it
    // runs only when a later live pass reads it, and its content does not outlive the frame. It
    // is how a pass hands a mip-chained texture, such as the copy of the opaque scene that
    // transmission refracts, to the passes after it.
    mtd importTexture(name: string, texture: TextureHandle)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, texture: texture})
        return {cast(u32, .resources.count)}
    }

    // Declares a target that lives within the frame, created or reused by the graph.
    mtd createTarget(name: string, desc: TargetDesc)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Target, desc: desc})
        return {cast(u32, .resources.count)}
    }

    // Declares a pass of `kind` on `queue`, which runs after the passes declared before it.
    mtd addPass(name: string, kind: GraphPassKind = .Graphics, queue: QueueKind = .Graphics)->GraphPass
    {
        Swag.assert(queue != .Transfer or kind == .Copy, "only copy passes run on the transfer queue")
        .passes.add(GraphPassEntry{name: name, kind: kind, queue: queue, firstAccess: cast(u32, .accesses.count)})
        return {cast(u32, .passes.count)}
    }

    // Declares that `pass` reads the content of `resource`: samples a target, or reads a buffer as
    // storage.
    //
    // A pass that reads and writes one target loads its content to draw over it.
    mtd read(pass: GraphPass, resource: GraphResource)
    {
        .use(pass, resource, .resources[resource.id - 1].kind == .Buffer ? .StorageRead : .Sampled)
    }

    // Declares that `pass` draws into `resource`, or writes a buffer as storage.
    mtd write(pass: GraphPass, resource: GraphResource)
    {
        .use(pass, resource, .resources[resource.id - 1].kind == .Buffer ? .StorageWrite : .ColorTarget)
    }

    // Declares that `pass` uses `resource` as `usage`.
    mtd use(pass: GraphPass, resource: GraphResource, usage: GraphUsage)
    {
        Swag.assert(pass.id == .passes.count, "declare the accesses of a pass right after the pass")
        Swag.assert(resource.isValid() and resource.id <= .resources.count, "the resource is not declared")
        let entry = ref .resources[resource.id - 1]
        if usage.isWrite()
        {
            entry.written = true
        }
        else if not entry.written and not .badRead
        {
            .badRead = resource.id
        }

        .accesses.add(GraphAccess{resource.id - 1, usage})
        .passes.backPtr().accessCount += 1
    }

    // Returns the physical target of `resource` during [[RenderGraph.execute]].
    mtd const target(resource: GraphResource)->TargetHandle => .resources[resource.id - 1].physical

    // Returns the buffer of `resource`.
    mtd const buffer(resource: GraphResource)->BufferHandle => .resources[resource.id - 1].buffer

    // Returns the texture of a resource declared with [[RenderGraph.importTexture]].
    mtd const texture(resource: GraphResource)->TextureHandle => .resources[resource.id - 1].texture

    // Reports whether the pass `pass` ran in the last execution.
    mtd const isLive(pass: GraphPass)->bool => .passes[pass.id - 1].live

    // Returns the barriers recorded before `pass` in the last execution.
    mtd const barriersBefore(pass: GraphPass)->[..] const Barrier
    {
        let entry = .passes[pass.id - 1]
        return .barriers.toSlice()[entry.firstBarrier until entry.firstBarrier + entry.barrierCount]
    }

    // Returns the ticket of each submission of the last execution, in order.
    mtd const submissions()->[..] const SubmitTicket => .tickets.toSlice()

    // Runs the declared frame on `device`, recording pass `i` with `recorders[i]`.
    //
    // Fails when a pass reads a transient resource that no earlier pass writes, or when the
    // device fails to create a target or to run a pass.
    mtd execute(device: IDevice, recorders: [..] const IRenderPass) fail
    {
        Swag.assert(recorders.count == .passes.count, "give one recorder per declared pass")
        let compiling = .beginJob("compile graph")
        try .cullPasses()
        try .compile(device)
        try .reserveTimestamps(device)
        .endJob(compiling)

        // Record every live pass into its own list, from parallel jobs when there are several.
        if .lists.count < .passes.count
        {
            .lists.resize(.passes.count)
        }

        let recording = .beginJob("record")

        var liveCount = 0_u32
        for passEntry in .passes where passEntry.live
        {
            liveCount += 1
        }

        if liveCount > 1
        {
            .jobs.reset()
            let graph = me
            for passEntry, index in .passes where passEntry.live
            {
                let recorder = recorders[index]
                discard .jobs.add(func|graph, recorder, index, recording|(_) { graph.recordPass(index, recorder, recording) })
            }

            try .jobs.run()
        }
        else
        {
            for passEntry, index in .passes where passEntry.live
            {
                .recordPass(index, recorders[index], recording)
            }
        }

        .endJob(recording)

        let submitting = .beginJob("submit")
        try .submit(device)
        .endJob(submitting)
        .trimPool(device)
    }

    // Returns the number of targets the pool holds.
    mtd const pooledCount()->u64 => .pool.count
}

private impl RenderGraph
{
    // Keeps only the passes whose writes reach an imported resource, walking back from the last.
    mtd cullPasses() fail
    {
        if .badRead
        {
            let name = .resources[.badRead - 1].name
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the render graph reads '%' before any pass writes it", name))}
        }

        for ref resource in .resources
        {
            resource.needed  = resource.imported
            resource.lastUse = 0
        }

        for index in reversed(.passes.count)
        {
            let pass = ref .passes[index]
            pass.live = false
            for i in pass.firstAccess until pass.firstAccess + pass.accessCount
            {
                let access = .accesses[i]
                pass.live = pass.live or (access.usage.isWrite() and .resources[access.resource].needed)
            }

            if not pass.live
            {
                continue
            }

            for i in pass.firstAccess until pass.firstAccess + pass.accessCount
            {
                let resource = ref .resources[.accesses[i].resource]
                resource.needed  = true
                resource.lastUse = Math.max(resource.lastUse, cast(u32, index))
            }
        }
    }

    // Walks the live passes in order: gives each needed transient target a pooled target at its
    // first use, computes the barriers each pass needs, and returns each transient target to the
    // pool after its last use, with the state it leaves it in, so that later resources reuse it.
    mtd compile(device: IDevice) fail
    {
        for ref pooled in .pool
        {
            pooled.held = false
        }

        var holders: Array!{u32}     // Pool entry of each resource, while it holds one.
        holders.resize(.resources.count)
        for ref resource in .resources
        {
            resource.lastPass = 0
            if resource.imported
            {
                resource.state = {main: resource.importState, depth: .DepthWrite}
            }
        }

        for ref passEntry, passIndex in .passes
        {
            passEntry.firstBarrier = cast(u32, .barriers.count)
            passEntry.barrierCount = 0
            if not passEntry.live
            {
                continue
            }

            for i in passEntry.firstAccess until passEntry.firstAccess + passEntry.accessCount
            {
                let access   = .accesses[i]
                let resource = ref .resources[access.resource]
                if resource.imported or resource.kind != .Target or resource.physical.isValid()
                {
                    continue
                }

                let entry = try .acquire(device, resource.desc)
                holders[access.resource] = entry
                resource.physical        = .pool[entry].handle
                resource.state           = .pool[entry].state
            }

            .passBarriers(cast(u32, passIndex))
            passEntry.barrierCount = cast(u32, .barriers.count) - passEntry.firstBarrier

            for ref resource, index in .resources where not resource.imported and resource.physical.isValid() and resource.lastUse == passIndex
            {
                let pooled = ref .pool[holders[index]]
                pooled.held  = false
                pooled.state = resource.state
            }
        }

        // Imported resources leave the frame in the state they entered it in.
        for ref resource in .resources where resource.imported and resource.lastPass
        {
            let pass  = resource.lastPass - 1
            let queue = .passes[pass].queue
            if resource.state.main != resource.importState
            {
                var barrier = .barrierOf(resource, .Color, resource.state.main, resource.importState)
                barrier.beforeStages = resource.state.stages
                barrier.fromQueue    = queue
                barrier.toQueue      = queue
                .post.add(GraphPostBarrier{pass, barrier})
            }

            if resource.kind == .Target and resource.state.depth != .DepthWrite
            {
                var barrier = .barrierOf(resource, .Depth, resource.state.depth, .DepthWrite)
                barrier.fromQueue = queue
                barrier.toQueue   = queue
                .post.add(GraphPostBarrier{pass, barrier})
            }
        }
    }

    // Returns a barrier on the image `aspect` of `resource`.
    func barrierOf(resource: *const GraphResourceEntry, aspect: TargetAspect, before, after: ResourceState)->Barrier
    {
        if resource.kind == .Buffer
        {
            return Barrier.ofBuffer(resource.buffer, before, after)
        }

        if resource.kind == .Texture
        {
            return Barrier.ofTexture(resource.texture, before, after)
        }

        return Barrier.ofTarget(resource.physical, aspect, before, after)
    }

    // Appends the barriers that move every resource of pass `pass` into the states it needs.
    mtd passBarriers(pass: u32)
    {
        let passEntry = .passes[pass]
        var stages = ShaderStages.All
        switch passEntry.kind
        {
        case .Graphics: stages = .Vertex | .Fragment
        case .Compute:  stages = .Compute
        case .Copy:     stages = .All
        }

        for i in passEntry.firstAccess until passEntry.firstAccess + passEntry.accessCount
        {
            let resourceIndex = .accesses[i].resource
            let resource      = ref .resources[resourceIndex]
            if resource.lastPass == pass + 1
            {
                continue     // Every usage of the pass was combined at its first access.
            }

            let need = .neededStates(passEntry, resourceIndex)
            if need.usesMain
            {
                let shaderState = need.main == .ShaderRead or need.main == .ShaderWrite or need.main == .UniformRead
                .transition(resource, .Color, need.main, shaderState ? stages : .All, pass)
            }

            // Only a target has a depth image; a texture drawn into has its color image alone.
            if need.usesDepth and resource.kind == .Target
            {
                .transition(resource, .Depth, need.depth, .All, pass)
            }

            resource.lastPass    = pass + 1
            resource.state.queue = passEntry.queue
        }
    }

    // Combines every usage `pass` makes of resource `resourceIndex` into the states it needs.
    mtd const neededStates(pass: GraphPassEntry, resourceIndex: u32)->{usesMain: bool, main: ResourceState, usesDepth: bool, depth: ResourceState}
    {
        var colorTarget, depthRead, write: bool
        var reads:  u32                         // One bit per read state asked for.
        var main = ResourceState.Undefined
        for j in pass.firstAccess until pass.firstAccess + pass.accessCount where .accesses[j].resource == resourceIndex
        {
            var read = ResourceState.Undefined
            switch .accesses[j].usage
            {
            case .ColorTarget:
                colorTarget = true
            case .DepthRead:
                depthRead = true
            case .StorageWrite:
                main  = .ShaderWrite
                write = true
            case .CopyDest:
                main  = .CopyDest
                write = true
            case .DepthTarget:
                main  = .DepthWrite
                write = true
            case .Sampled, .StorageRead:
                read = .ShaderRead
            case .IndirectArgument:
                read = .IndirectArgument
            case .VertexInput:
                read = .VertexInput
            case .UniformRead:
                read = .UniformRead
            case .CopySource:
                read = .CopySource
            }

            if read != .Undefined and not write
            {
                reads |= 1_u32 << cast(u32, read)
                main = Math.countOnes(reads) > 1 ? .AnyRead : read
            }
        }

        // Drawing into a target loads what it holds, so a read of it in the same pass is that
        // load, never a sample.
        var result: #returntype
        result.depth = .DepthWrite
        if colorTarget
        {
            result = {true, .ColorTarget, true, .DepthWrite}
        }
        else
        {
            result.usesMain  = main != .Undefined
            result.main      = main
            result.usesDepth = depthRead
            result.depth     = .DepthRead
        }

        return result
    }

    // Moves one image of `resource` into `state` for pass `pass`, when that needs a barrier.
    //
    // A state that lets the GPU write needs a barrier even when it does not change, to order the
    // write after the previous accesses; so does a read by stages the last barrier did not make
    // the content visible to, and a use on another queue.
    mtd transition(resource: *GraphResourceEntry, aspect: TargetAspect, state: ResourceState, stages: ShaderStages, pass: u32)
    {
        let current   = aspect == .Depth ? resource.state.depth : resource.state.main
        let seen      = aspect == .Depth ? ShaderStages.All : resource.state.stages
        let queue     = .passes[pass].queue
        let firstUse  = resource.lastPass == 0
        let usedQueue = firstUse ? queue : resource.state.queue
        if current == state and not state.isWrite() and covers(seen, stages) and usedQueue == queue
        {
            return
        }

        var barrier = .barrierOf(resource, aspect, current, state)
        barrier.beforeStages = seen
        barrier.afterStages  = stages

        // A transient resource never reads what the previous user of its pooled target left.
        barrier.discardContent = firstUse and not resource.imported
        if usedQueue != queue
        {
            // Released after the last pass of the other queue, acquired here, and this
            // submission waits for that one.
            barrier.fromQueue = usedQueue
            barrier.toQueue   = queue
            .post.add(GraphPostBarrier{resource.lastPass - 1, barrier})
            .waits.add(GraphWait{pass, resource.lastPass - 1})
        }

        .barriers.add(barrier)
        if aspect == .Depth
        {
            resource.state.depth = state
        }
        else if current == state and not state.isWrite()
        {
            resource.state.stages = cast(ShaderStages, cast(u32, seen) | cast(u32, stages))
        }
        else
        {
            resource.state.main   = state
            resource.state.stages = stages
        }
    }

    // Reports whether content made visible to the stages `seen` is visible to `wanted`.
    func covers(seen, wanted: ShaderStages)->bool
    {
        if seen == .All
        {
            return true
        }

        return wanted != .All and (cast(u32, seen) & cast(u32, wanted)) == cast(u32, wanted)
    }

    // Records pass `index` into its list: the barriers before it, the pass, the barriers after it,
    // between the timestamps of the pass. Marks the recording as a job of `parent`.
    mtd recordPass(index: u64, recorder: IRenderPass, parent: ProfileJob)
    {
        let list  = ref .lists[index]
        let entry = .passes[index]
        let job   = .beginJob(entry.name, parent)
        list.clear()
        list.declareExplicit()
        if entry.query
        {
            list.resetQueries(.queryPool, entry.query - 1, 2)
            list.writeTimestamp(.queryPool, entry.query - 1)
        }

        list.barriers(.barriers.toSlice()[entry.firstBarrier until entry.firstBarrier + entry.barrierCount])
        recorder.record(me, list)
        for post in .post where post.pass == index
        {
            list.barrier(post.barrier)
        }

        if entry.query
        {
            list.writeTimestamp(.queryPool, entry.query)
        }

        .endJob(job)
    }

    // Gives two queries to each live pass the profiler times, in execution order, and names the
    // passes to the profiler in that order. The copy queue cannot reset queries: its passes stay
    // untimed.
    mtd reserveTimestamps(device: IDevice) fail
    {
        .queryPool = {}
        for ref passEntry in .passes
        {
            passEntry.query = 0
        }

        let profiler = .profiler
        if not profiler
        {
            return
        }

        var timed = 0_u32
        for passEntry in .passes where passEntry.live and passEntry.queue != .Transfer
        {
            timed += 1
        }

        .queryPool = try profiler.reserveQueries(device, timed)
        if not .queryPool.isValid()
        {
            return
        }

        var query = 0_u32
        for ref passEntry in .passes where passEntry.live and passEntry.queue != .Transfer
        {
            passEntry.query = query + 1
            query += 2
            profiler.notePass(passEntry.name, passEntry.queue)
        }
    }

    // Starts measuring a job of the execution, when a profiler is set.
    mtd beginJob(name: string, parent: ProfileJob = {})->ProfileJob
    {
        if let profiler = .profiler
        {
            return profiler.beginJob(name, parent)
        }

        return {}
    }

    // Ends a job begun by [[RenderGraph.beginJob]].
    mtd endJob(job: ProfileJob)
    {
        if let profiler = .profiler
        {
            profiler.endJob(job)
        }
    }

    // Submits the live lists in order, one submission per run of passes on one queue, each waiting
    // for the submissions of other queues it depends on.
    mtd submit(device: IDevice) fail
    {
        .tickets.clear()
        .passTickets.clear()
        .passTickets.resize(.passes.count)
        var index = 0_u64
        while index < .passes.count
        {
            if not .passes[index].live
            {
                index += 1
                continue
            }

            // Gather the run of live passes on this queue.
            let queue = .passes[index].queue
            .submitted.clear()
            .waitTickets.clear()
            var last = index
            var scan = index
            while scan < .passes.count and (not .passes[scan].live or .passes[scan].queue == queue)
            {
                if .passes[scan].live
                {
                    .submitted.add(ref .lists[scan])
                    last = scan
                    for wait in .waits where wait.pass == scan
                    {
                        .waitTickets.add(.passTickets[wait.producer])
                    }
                }

                scan += 1
            }

            let ticket = try device.submit(SubmitDesc{queue: queue, lists: .submitted.toSlice(), waits: .waitTickets.toSlice()})
            .tickets.add(ticket)
            for pass in index until last + 1
            {
                .passTickets[pass] = ticket
            }

            index = last + 1
        }
    }

    // Returns the index of a free pooled target matching `desc`, creating one when none is.
    mtd acquire(device: IDevice, desc: TargetDesc)->u32 fail
    {
        for ref pooled, index in .pool where not pooled.held
        {
            let have = pooled.desc
            if have.width == desc.width and
               have.height == desc.height and
               have.samples == desc.samples and
               have.format == desc.format and
               have.sampled == desc.sampled
            {
                pooled.held     = true
                pooled.lastUsed = .frame
                return cast(u32, index)
            }
        }

        // A new target rests with its images ready to be drawn into.
        let handle = try device.createTarget(desc)
        .pool.add(PooledTarget{desc: desc, handle: handle, held: true, lastUsed: .frame, state: {main: .ColorTarget, depth: .DepthWrite}})
        return cast(u32, .pool.count - 1)
    }

    // Destroys the pooled targets that no recent frame used, such as those of a previous size.
    mtd trimPool(device: IDevice)
    {
        var index = 0_u64
        while index < .pool.count
        {
            if .frame - .pool[index].lastUsed >= RetainFrames
            {
                device.destroyTarget(.pool[index].handle)
                .pool.removeAt(index)
            }
            else
            {
                index += 1
            }
        }
    }
}
