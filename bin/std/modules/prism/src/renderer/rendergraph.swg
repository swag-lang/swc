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

// Records the GPU work of one pass of a [[RenderGraph]].
//
// A pass learns the physical targets of the resources it declared from the graph, and records
// into its own command list, so passes can later be recorded by parallel jobs.
interface IRenderPass
{
    // Records the pass into `commands`, which is empty.
    mtd record(graph: *const RenderGraph, commands: *CommandList)
}

// One target resource declared for the frame.
struct GraphResourceEntry
{
    name:     string             // Name for diagnostics.
    desc:     TargetDesc         // Description of a transient target.
    physical: TargetHandle       // Target used this frame: the imported one, or one of the pool.
    texture:  TextureHandle      // Texture of a resource declared with `importTexture`.
    imported: bool               // Whether the target belongs to the caller and outlives the frame.
    written:  bool               // Whether a pass declared so far writes it.
    needed:   bool               // Whether a live pass, or the caller, uses its content.
    lastUse:  u32                // Last live pass that uses it, in execution order.
}

// One pass declared for the frame.
struct GraphPassEntry
{
    name:        string
    firstAccess: u32             // First entry of the pass in `accesses`.
    accessCount: u32
    live:        bool            // Whether the pass contributes to an imported target.
}

// One resource a pass reads or writes.
struct GraphAccess
{
    resource: u32                // Index in `resources`.
    write:    bool
}

// A transient target kept between frames.
struct PooledTarget
{
    desc:     TargetDesc
    handle:   TargetHandle
    held:     bool               // Whether a resource of the current frame uses it.
    lastUsed: u64                // Frame that last used it.
}

// Orders the GPU passes of one frame from the resources they declare, and owns their transient
// targets.
//
// Each frame, the renderer declares targets, imported from the caller or transient, then the
// passes in the order they run with the targets each reads and writes, and executes the graph
// with one recorder per pass.
// Execution drops the passes whose output reaches no imported target, gives each transient target
// a physical target from a pool kept between frames (two resources whose lifetimes do not overlap
// share one), records every live pass into its own command list, and submits the lists in order.
//
// The graph is where the rest of the frame plugs in. Because it knows which pass writes and which
// later pass reads each resource, it is the place that will emit the barriers and layout
// transitions an explicit API needs (std.prism.010), time each pass (std.prism.026), and run the
// recording of passes as jobs of the frame's task graph while submission stays on the device
// thread (std.prism.009, std.prism.014). A shadow pass is one more pass writing a target that the
// forward pass reads.
//
// The graph owns pooled targets of the device it executes on; release them with
// [[RenderGraph.release]] before the device goes.
#[Swag.NoCopy]
struct RenderGraph
{
    resources: Array!{GraphResourceEntry}
    passes:    Array!{GraphPassEntry}
    accesses:  Array!{GraphAccess}
    lists:     Array!{CommandList}      // Command list of each pass, kept between frames.
    pool:      Array!{PooledTarget}
    frame:     u64
    badRead:   u32                      // One more than the first resource read before any write.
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
        .badRead = 0
        .frame += 1
    }

    // Declares the caller's `target`, whose content is the frame's result.
    mtd importTarget(name: string, target: TargetHandle)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, physical: target, imported: true, written: true})
        return {cast(u32, .resources.count)}
    }

    // Declares a renderable texture of the caller that passes draw into and read.
    //
    // Unlike an imported target, the texture is not a result of the frame: a pass that writes it
    // runs only when a later live pass reads it. It is how a pass hands a mip-chained texture,
    // such as the copy of the opaque scene that transmission refracts, to the passes after it.
    mtd importTexture(name: string, texture: TextureHandle)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, texture: texture})
        return {cast(u32, .resources.count)}
    }

    // Declares a target that lives within the frame, created or reused by the graph.
    mtd createTarget(name: string, desc: TargetDesc)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, desc: desc})
        return {cast(u32, .resources.count)}
    }

    // Declares a pass, which runs after the passes declared before it.
    mtd addPass(name: string)->GraphPass
    {
        .passes.add(GraphPassEntry{name: name, firstAccess: cast(u32, .accesses.count)})
        return {cast(u32, .passes.count)}
    }

    // Declares that `pass` reads the content of `resource`.
    mtd read(pass: GraphPass, resource: GraphResource)
    {
        .access(pass, resource, false)
    }

    // Declares that `pass` draws into `resource`.
    mtd write(pass: GraphPass, resource: GraphResource)
    {
        .access(pass, resource, true)
        .resources[resource.id - 1].written = true
    }

    // Returns the physical target of `resource` during [[RenderGraph.execute]].
    mtd const target(resource: GraphResource)->TargetHandle => .resources[resource.id - 1].physical

    // Returns the texture of a resource declared with [[RenderGraph.importTexture]].
    mtd const texture(resource: GraphResource)->TextureHandle => .resources[resource.id - 1].texture

    // Reports whether the pass `pass` ran in the last execution.
    mtd const isLive(pass: GraphPass)->bool => .passes[pass.id - 1].live

    // Runs the declared frame on `device`, recording pass `i` with `recorders[i]`.
    //
    // Fails when a pass reads a transient target that no earlier pass writes, or when the device
    // fails to create a target or to run a pass.
    mtd execute(device: IDevice, recorders: [..] const IRenderPass) fail
    {
        Swag.assert(recorders.count == .passes.count, "give one recorder per declared pass")
        try .cullPasses()
        try .allocateTargets(device)

        // Record every live pass, then submit the lists in order.
        if .lists.count < .passes.count
        {
            .lists.resize(.passes.count)
        }

        for passEntry, index in .passes where passEntry.live
        {
            .lists[index].clear()
            recorders[index].record(me, ref .lists[index])
        }

        for passEntry, index in .passes where passEntry.live
        {
            try device.submit(ref .lists[index])
        }

        .trimPool(device)
    }

    // Returns the number of targets the pool holds.
    mtd const pooledCount()->u64 => .pool.count
}

private impl RenderGraph
{
    mtd access(pass: GraphPass, resource: GraphResource, write: bool)
    {
        Swag.assert(pass.id == .passes.count, "declare the accesses of a pass right after the pass")
        Swag.assert(resource.isValid() and resource.id <= .resources.count, "the resource is not declared")
        if not write and not .resources[resource.id - 1].written and not .badRead
        {
            .badRead = resource.id
        }

        .accesses.add(GraphAccess{resource.id - 1, write})
        .passes.backPtr().accessCount += 1
    }

    // Keeps only the passes whose writes reach an imported target, walking back from the last.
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
                pass.live = pass.live or (access.write and .resources[access.resource].needed)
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

    // Gives each needed transient resource a pooled target, at its first use, and returns the
    // target to the pool after its last use, so that later resources can reuse it.
    mtd allocateTargets(device: IDevice) fail
    {
        for ref pooled in .pool
        {
            pooled.held = false
        }

        var holders: Array!{u32}     // Pool entry of each resource, while it holds one.
        holders.resize(.resources.count)
        for passEntry, passIndex in .passes where passEntry.live
        {
            for i in passEntry.firstAccess until passEntry.firstAccess + passEntry.accessCount
            {
                let access   = .accesses[i]
                let resource = ref .resources[access.resource]
                if resource.imported or resource.texture.isValid() or resource.physical.isValid()
                {
                    continue
                }

                let entry = try .acquire(device, resource.desc)
                holders[access.resource] = entry
                resource.physical        = .pool[entry].handle
            }

            for resource, index in .resources where not resource.imported and not resource.texture.isValid() and resource.physical.isValid() and resource.lastUse == passIndex
            {
                .pool[holders[index]].held = false
            }
        }
    }

    // Returns the index of a free pooled target matching `desc`, creating one when none is.
    mtd acquire(device: IDevice, desc: TargetDesc)->u32 fail
    {
        for ref pooled, index in .pool where not pooled.held
        {
            let have = pooled.desc
            if have.width == desc.width and have.height == desc.height and have.samples == desc.samples and have.format == desc.format and have.sampled == desc.sampled
            {
                pooled.held     = true
                pooled.lastUsed = .frame
                return cast(u32, index)
            }
        }

        let handle = try device.createTarget(desc)
        .pool.add(PooledTarget{desc: desc, handle: handle, held: true, lastUsed: .frame})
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
