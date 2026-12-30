#global public
#global namespace Threading

using Swag

// A graph of jobs whose edges say which job must complete before another starts.
//
// A frame of an interactive program is such a graph: culling before recording, animation before
// skinning, physics before the transforms are read. Each job runs on the runtime pool as a
// [[Swag.Work]] once every job before it has completed, so no worker waits on an edge.
//
// The graph is dynamic. A running job can spawn new jobs through its [[Core.Threading.TaskJob]],
// choosing how many from the load it measures, and link them with
// [[Core.Threading.TaskGraph.precede]]. A job completes only when every job it spawned has
// completed, so its successors see all of that work done. A graph is built, run, then reset and
// built again: the storage of nodes and edges is kept, so a frame that rebuilds a graph of the same
// size allocates nothing. Use job handles from the graph's current build for edges, executor
// affinity, priority, cancellation cleanup and waits.
//
// A graph does not have to be waited for at once. [[Core.Threading.TaskGraph.start]] returns
// immediately, and work that spans several frames, such as loading or streaming resources, runs
// as its own graph at `Background` priority beside the frame graphs, while a frame job only checks
// [[Core.Threading.TaskGraph.isDone]].
//
// Jobs added with [[Core.Threading.TaskGraph.addCaller]] run while the thread that started the
// graph waits for it. They can depend on pool jobs and still borrow resources owned by that
// thread, such as a graphics context.
//
// ```swag
// var cullResults: [4] u32
// var graph:       Threading.TaskGraph
// let cull = graph.add(func|ref cullResults|(job)
// {
//     // The number of partitions follows the load.
//     for i in 4
//     {
//         discard job.spawn(func|ref cullResults, i|(_) { cullResults[i] = cast(u32, i) })
//     }
// })
// let record = graph.add(func|ref cullResults|(_) { Swag.assert(cullResults[3] == 3) })
// graph.precede(cull, record)
// try graph.run()
// ```
#[Swag.NoCopy]
struct TaskGraph
{
    #[Swag.Owns]
    blocks:      Array!{*TaskGraphBlock}     // Node storage, kept from one build to the next.
    used:        u32                         // Nodes taken from the blocks.
    roots:       u32                         // Nodes added to the graph rather than spawned by a job.
    build:       u64                         // Advances whenever reset expires the existing handles.
    mutex:       Swag.Mutex                  // Guards node storage and the first failure.
    remaining:   AtomicValue!{u32}           // Added nodes that have not completed while the graph runs.
    started:     bool                        // Whether the graph was started and not reset since.
    timeReady:   bool                        // Read a clock before dispatching jobs.
    hasCaller:   bool                        // Whether a job must run on the calling thread.
    callerId:    u64                         // Thread that starts and waits for caller jobs.
    callerHead:  maybe *TaskGraphNode        // Ready caller jobs, guarded by mutex.
    callerTail:  maybe *TaskGraphNode
    callerReady: AtomicFlag     // The queue contains a job the caller can run.
    cancelled:   AtomicFlag     // Raised by a failure or a cancellation request.
    failure:     Swag.Error     // The first error a job raised.
}

// Names one job of a [[Core.Threading.TaskGraph]]; the zero value names nothing.
struct TaskNode
{
    node:  maybe *TaskGraphNode
    build: u64
}

// The job that is running, given to its body.
//
// It spawns jobs that belong to this one: they start once the body returns, and the job completes
// only when they have all completed.
struct TaskJob
{
    node: maybe *TaskGraphNode
}

// One job of a graph. Its address does not change while the graph lives.
#[Swag.NoDoc, Swag.NoCopy]
struct TaskGraphNode
{
    work:         Swag.Work     // Runs the job on the pool or on its executor.
    graph:        maybe *TaskGraph
    parent:       maybe *TaskGraphNode     // The job that spawned this one.
    body:         maybe func||(TaskJob) fail
    executor:     maybe *Swag.Executor
    pending:      AtomicValue!{u32}          // Predecessors not completed, plus one while held.
    unfinished:   AtomicValue!{u32}          // This job and the jobs it spawned, until each completes.
    lock:         Swag.Mutex                 // Guards `successors` against `completed`.
    successors:   Array!{*TaskGraphNode}     // Jobs that wait for this one; kept between builds.
    firstSpawned: maybe *TaskGraphNode       // Jobs spawned by this one, released when its body returns.
    nextSpawned:  maybe *TaskGraphNode
    readyTick:    u64     // When a timed job became runnable, before queue submission.
    nextReady:    maybe *TaskGraphNode
    priority:     Swag.TaskPriority
    completed:    bool
    held:         bool     // Whether the hold is still counted in `pending`.
    onCaller:     bool     // Runs in wait, on the thread that starts the graph.
    keepOnCancel: bool     // A cleanup job also runs after the graph has failed or been cancelled.
    inCheck:      bool     // Scratch for the cycle check.
    degree:       u32
}

// Nodes allocated together, so a node never moves.
#[Swag.NoDoc]
struct TaskGraphBlock
{
    nodes: [TaskGraph.BlockCapacity] TaskGraphNode
}

impl TaskNode
{
    // Tells whether two handles name the same job in the same graph build.
    mtd const opEquals(other: TaskNode)->bool => .node == other.node and .build == other.build

    // Returns whether the handle is nonempty.
    //
    // Use [[Core.Threading.TaskGraph.contains]] to check that the job is in a graph's current build.
    mtd const isValid()->bool => .node != null
}

impl TaskJob
{
    // Returns the running job as a node, to link it with [[Core.Threading.TaskGraph.precede]].
    mtd const current()->TaskNode => .node ? {.node, .graph().build} : {}

    // Returns the graph the job belongs to.
    mtd const graph()->*TaskGraph => unwrap (unwrap .node).graph

    // Returns the time when this job became runnable, in [[Core.Time.monotonicTicks]] units.
    //
    // The sample precedes dispatch to the caller, a worker or an executor. Returns zero when
    // [[Core.Threading.TaskGraph.setRunnableTiming]] is disabled.
    mtd const readyAt()->u64
    {
        let node = unwrap .node
        return (unwrap node.graph).timeReady ? node.readyTick : 0
    }

    // Returns whether the graph was cancelled, or a job failed, so the job can return early.
    mtd const isCancelled()->bool => .graph().cancelled.isRaised()

    // Spawns a job that belongs to the running one.
    //
    // It starts after the running body returns and after its own predecessors, and the running
    // job completes only once it has. It takes the priority of the running job. An error it
    // raises cancels the graph and is raised by [[Core.Threading.TaskGraph.run]] or
    // [[Core.Threading.TaskGraph.join]].
    mtd const spawn(body: func||(TaskJob) fail)->TaskNode
        where result from me
        where result from body
        where .node keeps body
        where ends any TaskGraph.blocks
    {
        let graph = .graph()
        let node  = graph.reserve(.node)
        node.body = body
        return {node, graph.build}
    }

    // Spawns a job that belongs to the running one and runs on the thread that started the graph,
    // as a job added with [[Core.Threading.TaskGraph.addCaller]] does.
    //
    // A job that borrows a resource of that thread, such as a graphics device, can hand the rest
    // of its work to jobs ordered among themselves without waiting for a graph of its own. The
    // graph must have a caller job, so that the thread that started it runs the ones it spawns.
    mtd const spawnCaller(body: func||(TaskJob) fail)->TaskNode
        where result from me
        where result from body
        where .node keeps body
        where ends any TaskGraph.blocks
    {
        let graph = .graph()
        Swag.assert(graph.hasCaller, "a graph without caller jobs has no thread to run a spawned caller job")
        let node = graph.reserve(.node)
        node.body     = body
        node.onCaller = true
        return {node, graph.build}
    }
}

impl TaskGraph
{
    // Nodes per storage block.
    internal const BlockCapacity = 64_u32

    // Waits for a started graph, then releases its storage.
    mtd opDrop()
    {
        .wait()
        .clearNodes()
        for block in .blocks
        {
            Memory.delete(block)
        }
    }

    // Adds a job to a graph that has not started.
    //
    // Jobs added to a running graph come from [[Core.Threading.TaskJob.spawn]]. An error the job
    // raises cancels the graph; [[Core.Threading.TaskGraph.run]] raises the first one.
    mtd add(body: func||(TaskJob) fail)->TaskNode
        where result from me
        where result from body
        where me keeps body
        where ends .blocks
    {
        let node = .reserveRoot()
        node.body = body
        return {node, .build}
    }

    // Adds a job to run on the thread that starts the graph.
    //
    // The thread runs it when it waits for the graph, after its predecessors complete.
    // Start and wait for a graph with caller jobs on the same thread. A caller job can spawn
    // pool jobs through [[Core.Threading.TaskJob.spawn]].
    mtd addCaller(body: func||(TaskJob) fail)->TaskNode
        where result from me
        where result from body
        where me keeps body
        where ends .blocks
    {
        let node = .reserveRoot()
        node.body     = body
        node.onCaller = true
        .hasCaller    = true
        return {node, .build}
    }

    // Reports whether `node` belongs to this graph's current build.
    //
    // A job handle expires when its graph is reset. A handle from a destroyed graph cannot be read.
    mtd const contains(node: TaskNode)->bool
    {
        let target = node.node
        return node.build == .build and target != null and target.graph == me
    }

    #[Swag.Inline]
    private mtd const checkedNode(node: TaskNode)->*TaskGraphNode
        where result from node
    {
        Swag.assert(.contains(node), "a task graph operation needs a job in its current build")
        return unwrap node.node
    }

    // Makes `after` start only once `before` has completed.
    //
    // `after` must not have started: it is a job added before the graph started, or one spawned
    // by the job that is running this call. `before` can be any job of the graph; when it has
    // already completed, the edge is satisfied. A cycle among jobs that have not started is
    // reported when they are released.
    mtd precede(before, after: TaskNode)
        where before.node keeps after
        where ends any TaskGraphNode.successors
    {
        let first  = .checkedNode(before)
        let second = .checkedNode(after)
        Swag.assert(second.held, "a job gets predecessors only before it starts")
        Swag.assert(first != second, "a job cannot precede itself")

        // A job completes after the jobs it spawned, so none of them can wait for it.
        var parent = second.parent
        while parent
        {
            Swag.assert(parent != first, "a job cannot precede a job it spawned")
            parent = parent.parent
        }

        first.lock.lock()

        // A repeated link to the last successor shares its pending dependency.
        if not first.completed and (first.successors.isEmpty() or first.successors.back() != second)
        {
            first.successors.add(second)
            second.pending.add(1)
        }

        first.lock.unlock()
    }

    // Runs `node` on `executor` instead of the pool: for a job that must stay on one thread,
    // such as one that submits to a graphics device.
    mtd pin(node: TaskNode, executor: *Swag.Executor)
        where node.node keeps executor
    {
        let target = .checkedNode(node)
        Swag.assert(target.held, "a job is pinned before it starts")
        Swag.assert(not target.onCaller, "a caller job already has a thread")
        target.executor = executor
    }

    // Sets how urgently `node` runs; a spawned job inherits the priority of its parent.
    mtd setPriority(node: TaskNode, priority: Swag.TaskPriority)
    {
        let target = .checkedNode(node)
        Swag.assert(target.held, "the priority of a job is set before it starts")
        target.priority = priority
    }

    // Keeps a cleanup job runnable after a failure or cancellation.
    //
    // Its predecessors, including their spawned jobs, still complete first.
    // The job can check [[Core.Threading.TaskJob.isCancelled]] before releasing
    // resources whose preparation may have been skipped.
    mtd keepOnCancel(node: TaskNode)
    {
        let target = .checkedNode(node)
        Swag.assert(target.held, "a cleanup job is marked before it starts")
        target.keepOnCancel = true
    }

    // Starts the graph and returns at once. [[Core.Threading.TaskGraph.wait]] or
    // [[Core.Threading.TaskGraph.join]] waits for it and runs any caller jobs.
    //
    // Panics when the jobs form a cycle.
    mtd start()
    {
        Swag.assert(not .started, "a graph is reset before it starts again")
        .started = true
        .checkCycles(null)
        .remaining.store(.roots)
        if .hasCaller
        {
            .callerId = Env.Process.currentThreadId()
        }

        // Link the roots before any job can spawn children and grow the node storage.
        var root: maybe *TaskGraphNode
        for index in .roots
        {
            let node = .nodeAt(.roots - index - 1)
            node.nextReady = root
            root = node
        }

        while root
        {
            let node = root
            root = node.nextReady
            .releaseHold(node)
        }
    }

    // Enables a readiness timestamp for each job during the next run of this graph.
    //
    // Call before starting the graph. The setting is off by default and persists across
    // [[Core.Threading.TaskGraph.reset]]. A job reads its timestamp with [[Core.Threading.TaskJob.readyAt]].
    mtd setRunnableTiming(enabled: bool)
    {
        Swag.assert(not .started, "runnable timing is configured before the graph starts")
        .timeReady = enabled
    }

    // Returns whether the graph was started since its last reset.
    //
    // Once started, jobs can only be added by a running job through [[Core.Threading.TaskJob.spawn]]
    // or [[Core.Threading.TaskJob.spawnCaller]] until the host resets the graph.
    mtd const isStarted()->bool => .started

    // Returns whether every job of a started graph has completed.
    mtd const isDone()->bool => .started and .remaining.load() == 0

    // Waits until every job of a started graph has completed.
    //
    // The waiting thread runs ready work of the pool meanwhile ([[Swag.helpUntil]]), so it must not
    // hold a lock a job needs. A job may wait for another graph this way.
    // With caller jobs the waiting thread must be the one that started the graph.
    // Set helpPool to false on an external thread to run only the graph's
    // caller jobs and let its other jobs finish on their workers.
    mtd wait(helpPool = true)
    {
        if not .started
        {
            return
        }

        let graph = me
        if .hasCaller
        {
            Swag.assert(.callerId == Env.Process.currentThreadId(), "caller jobs run on the thread that starts the graph")
            while .remaining.load()
            {
                waitReady(helpPool, func|graph|()->bool => graph.callerReady.isRaised() or graph.remaining.load() == 0)
                if let node = .takeCaller()
                {
                    .runNode(node)
                }
            }
        }
        else
        {
            waitReady(helpPool, func|graph|()->bool => graph.remaining.load() == 0)
        }

        // A job publishes its completion just before its unit reads as done.
        for index in .used
        {
            .nodeAt(index).work.wait()
        }
    }

    // Waits until the job `node` names has completed, running the caller jobs that become ready
    // meanwhile, and returns while the other jobs may still run.
    //
    // A thread that starts a graph whose last caller job is `node` can take other work once the
    // jobs it must run are done, and wait for the rest with [[Core.Threading.TaskGraph.wait]] or
    // [[Core.Threading.TaskGraph.join]] later: a frame whose recording goes on while the thread
    // prepares the next one. With caller jobs the waiting thread must be the one that started the
    // graph.
    // With helpPool false the caller only runs its graph jobs. The other
    // jobs must be able to finish on threads independent of the caller.
    mtd waitFor(node: TaskNode, helpPool = true)
    {
        let target = .checkedNode(node)
        Swag.assert(.started, "a graph is started before a thread waits for one of its jobs")
        let graph = me
        if .hasCaller
        {
            Swag.assert(.callerId == Env.Process.currentThreadId(), "caller jobs run on the thread that starts the graph")
            while not isCompleted(target)
            {
                waitReady(helpPool, func|graph, target|()->bool => graph.callerReady.isRaised() or isCompleted(target))
                if let ready = .takeCaller()
                {
                    .runNode(ready)
                }
            }
        }
        else
        {
            waitReady(helpPool, func|target|()->bool => isCompleted(target))
        }
    }

    private func waitReady(helpPool: bool, done: func||()->bool)
    {
        if helpPool
        {
            Swag.helpUntil(done)
        }
        else
        {
            Swag.waitUntilWork(done)
        }
    }

    // Waits for the graph using the same options as [[Core.Threading.TaskGraph.wait]],
    // then raises the first error a job raised, if any.
    mtd join(helpPool = true) fail
    {
        .wait(helpPool)
        try .failure.raise()
    }

    // Starts the graph, waits for it, and raises the first error a job raised.
    mtd run() fail
    {
        .start()
        try .join()
    }

    // Asks pending jobs to be skipped and running jobs to stop through
    // [[Core.Threading.TaskJob.isCancelled]]. Jobs marked with
    // [[Core.Threading.TaskGraph.keepOnCancel]] still run.
    mtd cancel()
    {
        discard .cancelled.raise()
    }

    // Waits for the graph, expires its job handles, and keeps the storage for the next build.
    mtd reset()
        where ends any TaskGraphBlock
    {
        .wait()
        .clearNodes()
        .build     += #wrap 1
        .used      = 0
        .roots     = 0
        .started   = false
        .hasCaller = false
        .cancelled.reset()
        .failure.reset()
    }

    // Returns the number of jobs added or spawned since the last reset.
    mtd const count()->u32 => .used

    private mtd const nodeAt(index: u32)->*TaskGraphNode => ref .blocks[index / BlockCapacity].nodes[index % BlockCapacity]

    // Returns every node to its unused state, keeping the capacity of its successor list.
    private mtd clearNodes()
    {
        for index in .used
        {
            let node = .nodeAt(index)
            node.graph        = null
            node.parent       = null
            node.body         = null
            node.executor     = null
            node.priority     = .Normal
            node.completed    = false
            node.held         = false
            node.onCaller     = false
            node.keepOnCancel = false
            node.firstSpawned = null
            node.nextSpawned  = null
            node.successors.clear()
        }
    }

    private mtd reserveRoot()->*TaskGraphNode
    {
        Swag.assert(not .started, "a running graph grows through TaskJob.spawn")
        .roots += 1
        return .reserve(null)
    }

    // Takes one node, held until it is released.
    private mtd reserve(parent: maybe *TaskGraphNode)->*TaskGraphNode
    {
        var node: *TaskGraphNode
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            if .used == .blocks.count * BlockCapacity
            {
                .blocks.add(Memory.new!{TaskGraphBlock}())
            }

            node  = .nodeAt(.used)
            .used += 1
        }

        node.graph  = me
        node.parent = parent
        node.held   = true
        node.pending.store(1)
        node.unfinished.store(1)
        if parent
        {
            node.priority = parent.priority
            parent.unfinished.add(1)
            node.nextSpawned    = parent.firstSpawned
            parent.firstSpawned = node
        }

        return node
    }

    // Drops the hold of a node; it starts if no predecessor remains.
    private mtd releaseHold(node: *TaskGraphNode)
    {
        node.held = false
        .releaseOne(node)
    }

    // Counts down one reason for `node` to wait, and submits it at zero.
    private mtd releaseOne(node: *TaskGraphNode)
    {
        if node.pending.sub(1) != 1
        {
            return
        }

        if .timeReady
        {
            node.readyTick = Time.monotonicTicks()
        }

        if node.onCaller
        {
            .mutex.lock()
            defer .mutex.unlock()
            node.nextReady = null
            if let tail = .callerTail
            {
                tail.nextReady = node
            }
            else
            {
                .callerHead = node
            }

            .callerTail = node
            discard .callerReady.raise()
            return
        }

        node.work.submit(func|node|() { (unwrap node.graph).runNode(node) }, node.priority, node.executor)
    }

    // Reports whether `node` and the jobs it spawned have completed.
    private func isCompleted(node: *TaskGraphNode)->bool
    {
        node.lock.lock()
        defer node.lock.unlock()
        return node.completed
    }

    private mtd takeCaller()->maybe *TaskGraphNode
    {
        .mutex.lock()
        defer .mutex.unlock()
        let node = .callerHead
        if node
        {
            .callerHead = node.nextReady
            if not .callerHead
            {
                .callerTail = null
                .callerReady.reset()
            }
        }

        return node
    }

    private mtd runNode(node: *TaskGraphNode)
    {
        if node.keepOnCancel or not .cancelled.isRaised()
        {
            if let body = node.body
            {
                catch body(TaskJob{node}) as e { .recordFailure(e) }
            }
        }

        // The jobs the body spawned start now, after the edges it gave them.
        if node.firstSpawned
        {
            .checkCycles(node)
            var spawned = node.firstSpawned
            while spawned
            {
                let next = spawned.nextSpawned
                .releaseHold(spawned)
                spawned = next
            }
        }

        .finishOne(node)
    }

    // Counts down one unfinished part of `node`, and completes it at zero.
    private mtd finishOne(node: *TaskGraphNode)
    {
        if node.unfinished.sub(1) != 1
        {
            return
        }

        node.lock.lock()
        node.completed = true
        node.lock.unlock()

        // Nothing is added to the list once the node reads as completed.
        for successor in node.successors
        {
            .releaseOne(successor)
        }

        if let parent = node.parent
        {
            .finishOne(parent)
        }
        else
        {
            discard .remaining.sub(1)
        }
    }

    private mtd recordFailure(error: any)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            if .failure.isEmpty()
            {
                .failure.capture(error)
            }
        }

        .cancel()
    }

    // Panics when the held jobs about to be released form a cycle: the jobs spawned by `parent`,
    // or the added jobs when `parent` is null. Only held jobs can be on such a cycle, because an
    // edge always leads to a held job.
    private mtd checkCycles(parent: maybe *TaskGraphNode)
    {
        var members = 0_u32
        .forMembers(parent, func|ref members|(node: *TaskGraphNode)
        {
            node.inCheck = true
            node.degree  = 0
            members      += 1
        })

        // Counts the edges between members, then removes members without predecessors until none
        // is left, or a cycle remains.
        .forMembers(parent, func(node: *TaskGraphNode)
        {
            for successor in node.successors where successor.inCheck
            {
                successor.degree += 1
            }
        })

        var ready: maybe *TaskGraphNode
        .forMembers(parent, func|ref ready|(node: *TaskGraphNode)
        {
            if node.degree == 0
            {
                node.nextReady = ready
                ready = node
            }
        })

        var removed = 0_u32
        while ready
        {
            let node = ready
            ready   = node.nextReady
            removed += 1
            for successor in node.successors where successor.inCheck
            {
                successor.degree -= 1
                if successor.degree == 0
                {
                    successor.nextReady = ready
                    ready = successor
                }
            }
        }

        .forMembers(parent, func(node: *TaskGraphNode) { node.inCheck = false })
        if removed != members
        {
            Swag.panic("the jobs of a task graph form a cycle", #curlocation)
        }
    }

    // Calls `visit` on each job spawned by `parent`, or on each added job when `parent` is null.
    private mtd forMembers(parent: maybe *TaskGraphNode, visit: func||(*TaskGraphNode))
    {
        if parent
        {
            var node = parent.firstSpawned
            while node
            {
                visit(node)
                node = node.nextSpawned
            }

            return
        }

        for index in .used
        {
            let node = .nodeAt(index)
            if not node.parent
            {
                visit(node)
            }
        }
    }
}
