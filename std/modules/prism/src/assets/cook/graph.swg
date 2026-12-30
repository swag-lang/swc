#global public
#global namespace Cook

using Swag, Core

// Cooks the assets of one kind ([[Prism.Cook.Cooker]]) for a [[Prism.Cook.Graph]].
interface ICooker
{
    // Returns the kind of result and its version.
    mtd identity()->Cooker

    // Returns whether the cooker can run on this machine.
    //
    // A cooker absent here, such as a compiler that a shipped program does not include, is never
    // started: its results are still found in every tier, and an asset that no tier holds is
    // [[Prism.Cook.AssetState]] `Missing` rather than failed, so that its owner uses a fallback.
    mtd isAvailable()->bool

    // Cooks the asset of `context` into its pack ([[Prism.Cook.CookContext.pack]]).
    //
    // Runs on a worker, possibly at the same time as other cooks, and possibly more than once for
    // one asset: a cook that asks for a dependency not cooked yet fails, and runs again once that
    // dependency is cooked. A cook must therefore depend on nothing but its context.
    mtd cook(context: *CookContext) fail
        where ends any DebugDraw.Hud
        where ends any ProfileSnapshot.pipelineSpans
        where ends any ProfileSnapshot.streaming
        where ends context.discovered
        where ends context.pending
}

// Describes the assets of a [[Prism.Cook.Graph]] by name.
interface IAssetProvider
{
    // Describes asset `name` in `recipe` and returns its cooker.
    //
    // The recipe receives the inputs, parameters and declared dependencies of the asset. Fails
    // when there is no such asset.
    mtd describe(name: string, recipe: *Recipe)->ICooker fail
        where recipe.parameters keeps me
        where ends recipe.inputs
}

// What a cook reads and writes.
#[Swag.NoCopy]
struct CookContext
{
    public
    {
        pack: Streaming.Pack.Writer     // The result: the cooker adds its resources here.
    }

    public readonly
    {
        asset:     String     // Name of the asset cooked.
        sourceKey: Key        // Key of its recipe, before the dependencies it discovers.
    }

    graph:      *Graph
    unreadBytes: u64          // Maximum cumulative source bytes this attempt may hold.
    inputDigests: [..] const Hash.Md5.Digest
    unverifiedInput: u64 = Swag.U64.Max     // A source read that could not be verified against its key.
    node:       *GraphNode
    pending:    Array!{u32}     // Dependencies asked for and not cooked yet.
    missing:    bool            // Whether a dependency asked for is missing.
    discovered: Array!{u32}     // Dependencies discovered, in the order they were asked for.
}

impl CookContext
{
    // Returns the bytes of input `index` of the recipe. Fails if they differ from the keyed input.
    // Once a source cannot be verified, the graph discards this attempt even if its cooker catches the error.
    mtd read(index: u64)->Array!{u8} fail
    {
        let input = .node.recipe.inputs[index]
        var verifyingSource = true
        defer #fail
        {
            if verifyingSource
            {
                .unverifiedInput = index
            }
        }

        var stream = try File.openRead(input.path)
        let length = try stream.size()
        if input.offset > length or (input.size != Swag.U64.Max and input.size > length - input.offset)
        {
            fail Errors.InvalidFormatError{"the input range lies outside its file"}
        }
        let size = input.size == Swag.U64.Max ? length - input.offset : input.size
        if size > .unreadBytes
        {
            verifyingSource = false
            fail Errors.BadParameterError{"asset input exceeds its CPU cook memory reservation"}
        }
        .unreadBytes -= size
        var result: #returntype
        result.resize(size)
        if not try stream.readExactAt(input.offset, result.toSlice())
        {
            fail Errors.InvalidFormatError{"the input file ended before its range"}
        }

        let digest = Hash.Md5.compute(result.toSlice())
        if Memory.compare(digest.buffer, .inputDigests[index].buffer, #sizeof(Hash.Md5.Digest)) != 0
        {
            fail Errors.InvalidFormatError{"the cook source changed after it was keyed"}
        }

        return result
    }

    // Returns the file of the cooked result of asset `name`, a dependency of this one.
    //
    // A name the recipe did not declare is discovered: it joins the dependencies of the result,
    // and its key enters the key of the result. When the dependency is not cooked yet, this fails
    // and the cook runs again once it is; when it failed, or depending on it would close a cycle,
    // the cook fails with it.
    mtd dependency(name: string)->String fail
        where ends .discovered
        where ends .pending
    {
        return try .graph.dependencyOf(me, name)
    }

    // Returns the recipe of the asset.
    mtd recipe()->*const Recipe => ref .node.recipe
}

// Where an asset of a [[Prism.Cook.Graph]] stands.
enum AssetState
{
    Unknown     // Not in the graph.
    Pending     // Not settled yet.
    Done        // Its result is in the cache.
    Failed      // It, or a dependency, could not be cooked.
    Missing     // No tier holds it and it was not cooked: its cooker is unavailable, the graph only looks up, or a dependency is missing.
}

// What a [[Prism.Cook.Graph]] made of one asset.
struct AssetResult
{
    public
    {
        state:  AssetState     // Where the asset stands.
        key:    Key            // Key of its result.
        path:   String         // File of its result.
        cooked: bool           // Whether it was cooked by this graph, rather than found.
        error:  String         // Why it failed: the chain of assets from it down to the first failure.
    }
}

// Counters of a [[Prism.Cook.Graph]].
struct GraphStats
{
    public
    {
        assets:   u64     // Assets in the graph.
        found:    u64     // Of them, those found in the cache.
        cooked:   u64     // Those cooked.
        failed:   u64     // Those that failed.
        missing:  u64     // Those found nowhere and not cooked.
        restarts: u64     // Cooks run again after they asked for a dependency not cooked yet.
        shared:   u64     // Cooks that waited for another asset of the same key instead of cooking.
    }
}

// How a [[Prism.Cook.Graph]] runs.
struct GraphOptions
{
    public
    {
        cook:       bool = true     // Whether an asset that no tier holds is cooked; otherwise it is missing, and the graph only looks up.
        concurrent: bool = true     // Whether assets run on the workers of the runtime; otherwise one at a time on the thread that runs the graph.
    }
}

#[Swag.NoDoc]
enum GraphNodeState
{
    Waiting
    WaitingMemory
    Running
    Done
    Failed
    Missing
}

#[Swag.NoDoc,
  Swag.NoCopy]
struct GraphNode
{
    name:         String
    recipe:       Recipe
    cooker:       maybe ICooker
    state:        GraphNodeState
    dependencies: Array!{u32}     // Declared, then discovered.
    declared:     u32             // Of them, the declared ones.
    discovered:   Array!{u32}     // Discovered, in the order the last cook asked for them.
    dependents:   Array!{u32}     // Nodes that wait for this one.
    waitingOn:    u32             // Nodes this one waits for.
    sourceKey:    Key
    key:          Key
    path:         String
    error:        String
    cooked:       bool
}

/*
Cooks a hierarchy of assets, the dependencies first, through a [[Prism.Cook.Cache]].

An asset is a name; an [[Prism.Cook.IAssetProvider]] gives its recipe and its cooker. Its
dependencies are other assets: those the recipe declares, and those the cooker discovers while it
cooks, such as the textures a material names once it is parsed. The key of an asset hashes the
keys of its dependencies, so a change deep in the hierarchy changes every key above it, and an
unchanged subtree is found in any tier instead of being cooked.

A dependency discovered while cooking cannot enter the key of the recipe, which is known before
the cook. The key is therefore computed in two steps: the source key hashes the cooker, the
parameters, the inputs and the declared dependencies; a manifest stored under the source key
([[Prism.Cook.Manifest]]) lists the dependencies the cook discovered; the final key hashes the
source key and the current keys of those dependencies. A later lookup reads the manifest, keys
the dependencies it lists, and finds the result without cooking. This is sound because what a
cook discovers is a function of what its source key covers: a parse of the same inputs names the
same dependencies, so the manifest of a source key stays true, while a change in a discovered
dependency changes the final key.

[[Prism.Cook.Graph.run]] schedules the assets on the workers of the runtime as their dependencies
settle, independent ones in parallel. An asset reached through several parents is one node,
cooked once; two assets of one key cook once. A cook that asks for a dependency not cooked yet
stops and runs again once it is. A cycle fails the asset that closes it, with the cycle in its
error; a failed asset fails every asset that depends on it, each error giving the chain of
assets down to the first failure.

The graph needs a cache with a writable tier, where it writes each result and its manifest. A
[[Prism.Cook.ReverseIndex]] built from the manifests tells which assets a changed source file
affects, without cooking.

Whether an asset can be cooked is a property of its cooker ([[Prism.Cook.ICooker.isAvailable]]),
apart from failure: an asset of an unavailable cooker that no tier holds is missing, not failed,
and so is every asset above it, so that the owner uses a fallback and can cook it later where the
cooker exists. [[Prism.Cook.GraphOptions]] `cook` off makes every cooker unavailable: the graph
then only looks up, which costs the stamps of the inputs and a few small reads. With `concurrent`
off, the graph runs on the thread that calls [[Prism.Cook.Graph.run]], one asset at a time, and
never runs other work of the process there: a frame thread looks up that way without picking a
long cook of another graph from the pool, and a cook thread of its own keeps its cooks away from
the pool.
*/
#[Swag.NoCopy]
struct Graph
{
    cache:     *Cache
    provider:  IAssetProvider
    mutex:     Mutex
    nodes:     Array!{*GraphNode}
    works:     Array!{*Work}     // One unit per start of a node: a node can start again from its own step.
    byName:    HashTable!{String, u32}
    inFlight:  HashTable!{String, u32}     // Node cooking each final key, by key text.
    targets:   Array!{u32}
    ready:     Array!{u32}     // Nodes whose dependencies settled, to start.
    memoryWait: Array!{struct {node: u32, revision: u64}}
    remaining: u32             // Nodes not settled.
    counters:  GraphStats
    options:   GraphOptions
}

impl Graph
{
    // Creates a graph on `cache` and `provider`, which must outlive it.
    func create(cache: *Cache, provider: IAssetProvider, options: GraphOptions = {})->Graph
        where result from cache or provider =>
    {cache: cache, provider: provider, options: options}

    // Waits for the cooks in flight.
    mtd opDrop()
    {
        for work in .works
        {
            Memory.delete(work)
        }

        for node in .nodes
        {
            Memory.delete(node)
        }
    }

    // Adds asset `name` and every asset it declares, so that [[Prism.Cook.Graph.run]] cooks them.
    mtd add(name: string)
        where ends .targets
    {
        .mutex.lock()
        defer .mutex.unlock()
        .targets.add(.ensure(name))
    }

    // Cooks or finds every asset added and what it depends on, and waits until each has settled.
    mtd run()
        where ends .ready
        where ends .works
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for node, index in .nodes where node.state == .Waiting and node.waitingOn == 0
            {
                .ready.add(cast(u32, index))
            }
        }

        if not .options.concurrent
        {
            // Each step queues what it settles; nothing else runs on this thread.
            for
            {
                let revision = .cache.cookMemoryVersion()
                .resumeMemory(revision)
                let ready = .takeReady()
                if ready.isEmpty()
                {
                    if .memoryWait.isEmpty()
                    {
                        break
                    }
                    .cache.waitCookMemoryChange(revision)
                    continue
                }

                for index in ready
                {
                    .step(index)
                }
            }

            return
        }

        let graph = me
        for
        {
            .resumeMemory(.cache.cookMemoryVersion())
            .startReady()
            var done = false
            helpUntil(func|graph, ref done|()->bool
            {
                Sync.scopedLock(ref graph.mutex)
                done = graph.remaining == 0
                return done or graph.memoryReady(graph.cache.cookMemoryVersion())
            })
            if done
            {
                return
            }
        }
    }

    // Returns what the graph made of asset `name`.
    mtd result(name: string)->AssetResult
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result: #returntype
        let found = .byName.tryFind(name)
        if not found
        {
            return result
        }

        let node = .nodes[found.value]
        switch node.state
        {
        case .Done:    result.state = .Done
        case .Failed:  result.state = .Failed
        case .Missing: result.state = .Missing
        default:       result.state = .Pending
        }

        result.key    = node.key
        result.path   = node.path
        result.cooked = node.cooked
        result.error  = node.error
        return result
    }

    // Returns the counters of the graph.
    mtd stats()->GraphStats
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result = .counters
        result.assets = .nodes.count
        return result
    }
}

internal impl Graph
{
    // Returns the node of asset `name`, created with its declared dependencies when it is new.
    // The lock is held.
    mtd ensure(name: string)->u32
    {
        if let found = .byName.tryFind(name)
        {
            return found.value
        }

        let index = cast(u32, .nodes.count)
        let node  = Memory.new!{GraphNode}()
        node.name = name
        .nodes.add(node)
        .byName.add(name, index)
        .remaining += 1

        let cooker = catch .provider.describe(name, ref node.recipe) as failure
        {
            .settle(node, .Failed, Format.toString("%: %", name, Errors.message(failure)))
            return index
        }

        node.cooker        = cooker
        node.recipe.cooker = cooker.identity()
        .cache.register(node.recipe.cooker)
        for dependency in node.recipe.dependencies
        {
            let target = .ensure(deref dependency)
            let cycle  = .pathBetween(target, index)
            if cycle.count
            {
                .settle(node, .Failed, Format.toString("%: a cycle of dependencies: %", name, .describePath(index, cycle.toSlice())))
                return index
            }

            node.dependencies.add(target)
            .nodes[target].dependents.add(index)
            if not isSettled(.nodes[target].state)
            {
                node.waitingOn += 1
            }
        }

        node.declared = cast(u32, node.dependencies.count)

        // A new node is started by the next call to `startReady`, wherever it was created.
        if node.waitingOn == 0
        {
            .ready.add(index)
        }

        return index
    }

    // Returns the nodes on a path of dependencies from `source` to `target`, `source` first, empty when
    // there is none. The lock is held.
    mtd pathBetween(source, target: u32)->Array!{u32}
    {
        var result:  #returntype
        var visited: HashTable!{u32, bool}
        discard .search(source, target, ref visited, ref result)
        return result
    }

    mtd search(current, target: u32, visited: *HashTable!{u32, bool}, path: *Array!{u32})->bool
        where ends path
    {
        path.add(current)
        if current == target
        {
            return true
        }

        if not visited.contains(current)
        {
            visited.add(current, true)
            for next in .nodes[current].dependencies
            {
                if .search(next, target, visited, path)
                {
                    return true
                }
            }
        }

        path.removeBack()
        return false
    }

    // Returns the names of `first`, then of `path`, joined by arrows.
    mtd describePath(first: u32, path: [..] const u32)->String
    {
        var result: String = .nodes[first].name
        for index in path
        {
            result += " -> "
            result += .nodes[index].name
        }

        return result
    }

    // Returns whether a node in `state` has settled.
    func isSettled(state: GraphNodeState)->bool => state == .Done or state == .Failed or state == .Missing

    // Marks a node settled, done, failed or missing, and queues the dependents it was the last
    // wait of. The lock is held.
    mtd settle(node: *GraphNode, state: GraphNodeState, error: string = "")
        where ends .ready
    {
        node.state = state
        node.error = error
        .remaining -= 1
        switch state
        {
        case .Done:
            if node.cooked
            {
                .counters.cooked += 1
            }
            else
            {
                .counters.found += 1
            }

        case .Missing:
            .counters.missing += 1

        default:
            .counters.failed += 1
        }

        for dependent in node.dependents
        {
            let waiter = .nodes[dependent]
            if waiter.state == .Waiting and waiter.waitingOn
            {
                waiter.waitingOn -= 1
                if waiter.waitingOn == 0
                {
                    .ready.add(dependent)
                }
            }
        }

        node.dependents.clear()
    }

    // Returns node `index`, taking the lock: the array of nodes grows while cooks run.
    mtd nodeAt(index: u32)->*GraphNode
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .nodes[index]
    }

    // Checked under the graph lock. Workers never wait for memory while
    // holding a scheduler slot needed by an admitted cook.
    mtd const memoryReady(revision: u64)->bool
    {
        for waiting in .memoryWait where waiting.revision != revision
        {
            return true
        }
        return false
    }

    mtd resumeMemory(revision: u64)
    {
        Sync.scopedLock(ref .mutex)
        for index in reversed(.memoryWait.count) where .memoryWait[index].revision != revision
        {
            let node = .memoryWait[index].node
            .nodes[node].state = .Waiting
            .ready.add(node)
            .memoryWait.removeAtOrdered(index)
        }
    }

    // Takes the queued nodes, marked running.
    mtd takeReady()->Array!{u32}
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result: #returntype
        for index in .ready where .nodes[index].state == .Waiting
        {
            .nodes[index].state = .Running
            result.add(index)
        }

        .ready.clear()
        return result
    }

    // Starts the queued nodes on workers; a graph that runs on its caller's thread takes them there.
    mtd startReady()
        where ends .works
    {
        if not .options.concurrent
        {
            return
        }

        let ready = .takeReady()
        var works: Array!{*Work}
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for _ in ready.count
            {
                let work = Memory.new!{Work}()
                .works.add(work)
                works.add(work)
            }
        }

        let graph = me
        for index, position in ready
        {
            works[position].submit(func|graph, index|() { graph.step(index) })
        }
    }

    // Makes the node wait for `others`, those not settled; returns false when all are settled.
    // The lock is held.
    mtd waitFor(index: u32, others: [..] const u32)->bool
    {
        let node = .nodes[index]
        node.waitingOn = 0
        for other in others
        {
            let target = .nodes[other]
            if isSettled(target.state)
            {
                continue
            }

            target.dependents.add(index)
            node.waitingOn += 1
        }

        if node.waitingOn == 0
        {
            return false
        }

        node.state = .Waiting
        return true
    }

    // Finds or cooks one node whose dependencies have settled.
    mtd step(index: u32)
        where ends .ready
        where ends .works
    {
        let node = .nodeAt(index)
        defer .startReady()

        // A failed dependency fails the node; a missing one makes it missing.
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for dependency in node.dependencies where .nodes[dependency].state == .Failed or .nodes[dependency].state == .Missing
            {
                .settle(node, .nodes[dependency].state, Format.toString("% -> %", node.name, .nodes[dependency].error))
                return
            }
        }

        var failure: Swag.Error
        catch .findOrCook(index) into failure
        if not failure.isEmpty()
        {
            let message = String.from(Errors.message(failure.value()))
            .mutex.lock()
            defer .mutex.unlock()
            .failNode(node, message)
        }
    }

    // Settles a node failed by `message`; a failed dependency already names the chain below it.
    // The lock is held.
    mtd failNode(node: *GraphNode, message: string, state = GraphNodeState.Failed)
        where ends .ready
    {
        .settle(node, state, Format.toString(Utf8.startsWith(message, "->") ? "% %" : "%: %", node.name, message))
    }

    // The source key, the manifest, the final key, the lookup, then the cook.
    mtd findOrCook(index: u32) fail
    {
        let node = .nodeAt(index)
        var digests: Array!{Hash.Md5.Digest}
        for input in node.recipe.inputs
        {
            digests.add(try .cache.sources.digestOf(deref input, .cache.options.verifySources))
        }

        var declaredKeys: Array!{Key}
        for position in node.declared
        {
            declaredKeys.add(.nodeAt(node.dependencies[position]).key)
        }

        node.sourceKey = node.recipe.sourceKey(digests.toSlice(), declaredKeys.toSlice())

        // The dependencies the last cook of this recipe discovered, from its manifest.
        let manifestName = Cache.graphManifestName(node.name, ref node.recipe, node.sourceKey)
        let manifest = .cache.readGraphManifest(node.name, ref node.recipe, node.sourceKey, manifestName)
        var known    = manifest.found
        if known
        {
            var listed: Array!{u32}
            .mutex.lock()
            for dependency in manifest.manifest.dependencies where dependency.discovered
            {
                let target = .ensure(dependency.name)
                if .pathBetween(target, index).count
                {
                    known = false
                    break
                }

                .link(index, target)
                listed.add(target)
            }

            if known and .waitFor(index, listed.toSlice())
            {
                .counters.restarts += 1
                .mutex.unlock()
                return
            }

            .mutex.unlock()
            var keys: Array!{Key}
            for target in listed
            {
                let state = .nodeAt(target).state
                if state == .Failed or state == .Missing
                {
                    known = false
                    break
                }

                keys.add(.nodeAt(target).key)
            }

            if known
            {
                node.key = node.recipe.finalKey(node.sourceKey, keys.toSlice())
                let found = .cache.lookup(node.recipe.cooker, node.key)
                if found.isHit()
                {
                    node.path = found.path
                    .mutex.lock()
                    defer .mutex.unlock()
                    .settle(node, .Done)
                    return
                }
            }
        }
        else if not manifest.foreign
        {
            // A result that discovered nothing has its source key. Without a competing
            // provenance record, this also serves packs published outside the graph.
            let found = .cache.lookup(node.recipe.cooker, node.sourceKey)
            if found.isHit()
            {
                node.key  = node.sourceKey
                node.path = found.path
                .mutex.lock()
                defer .mutex.unlock()
                .settle(node, .Done)
                return
            }
        }

        // Availability is not failure: what cannot be cooked here stays missing.
        if not .options.cook or not (unwrap node.cooker).isAvailable()
        {
            .mutex.lock()
            defer .mutex.unlock()
            .settle(node, .Missing, Format.toString(.options.cook ? "%: no tier holds it and its cooker is unavailable" : "%: no tier holds it", node.name))
            return
        }

        try .cook(index, digests.toSlice(), manifestName, manifest.foreign)
    }

    // Records that node `index` depends on `target`, discovered while cooking. The lock is held.
    mtd link(index, target: u32)
    {
        let node = .nodes[index]
        for dependency in node.dependencies where dependency == target
        {
            return
        }

        node.dependencies.add(target)
    }

    // Cooks a node, publishes its result and its manifest; or waits for the dependencies the cook
    // asked for, or for another node cooking the same key.
    mtd cook(index: u32, digests: [..] const Hash.Md5.Digest, manifestName: string, foreign: bool) fail
    {
        let node    = .nodeAt(index)
        let keyName = node.sourceKey.toString()
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            if let other = .inFlight.tryFind(keyName) where other.value != index
            {
                let others: [1] u32 = [other.value]
                if .waitFor(index, others)
                {
                    .counters.shared += 1
                    return
                }
            }

            .inFlight.add(keyName, index)
        }

        defer
        {
            .mutex.lock()
            .inFlight.remove(keyName)
            .mutex.unlock()
        }

        let limit = .cache.cookMemoryLimit()
        var working = node.recipe.workingBytes ? node.recipe.workingBytes : limit
        // Device prerequisites can still run one at a time under a smaller budget.
        if .cache.options.devicePrerequisite
        {
            working = Math.min(working, limit)
        }

        if not limit or working > limit
        {
            .cache.noteLimitedCook()
            fail Errors.BadParameterError{"asset cooking exceeds the CPU memory budget"}
        }
        let revision = .cache.cookMemoryVersion()
        var memory   = .cache.reserveCookMemory(working)
        if not memory.hasValue()
        {
            Sync.scopedLock(ref .mutex)
            node.state = .WaitingMemory
            .memoryWait.add({node: index, revision: revision})
            return
        }

        var context = CookContext{graph: me, node: node, asset: node.name, sourceKey: node.sourceKey,
                                  unreadBytes: working, inputDigests: digests}
        context.pack = Streaming.Pack.Writer.create(node.recipe.cooker.producer(), 0)
        var failure: Swag.Error
        catch (unwrap node.cooker).cook(ref context) into failure
        if not failure.isEmpty()
        {
            // The text of an error lives until the next one: it is kept at once.
            let message = String.from(Errors.message(failure.value()))
            .mutex.lock()
            defer .mutex.unlock()
            if context.pending.count and .waitFor(index, context.pending.toSlice())
            {
                .counters.restarts += 1
                return
            }

            if context.pending.count
            {
                // Settled since it was asked for: cook again at once.
                node.state = .Waiting
                .ready.add(index)
                return
            }

            .failNode(node, message, context.missing ? .Missing : .Failed)
            return
        }

        if context.unverifiedInput != Swag.U64.Max
        {
            let input = ref node.recipe.inputs[context.unverifiedInput]
            fail Errors.InvalidFormatError{Errors.mkString(Format.toString("the cook source '%' could not be verified against its key", input.path))}
        }

        // The final key hashes the keys of the dependencies discovered.
        var keys: Array!{Key}
        var manifest = Manifest{asset: node.name, cooker: node.recipe.cooker.name, version: node.recipe.cooker.version, sourceKey: node.sourceKey}
        manifest.inputs = node.recipe.inputs
        for position in node.declared
        {
            let dependency = .nodeAt(node.dependencies[position])
            manifest.dependencies.add(ManifestDependency{dependency.name, dependency.key, false})
        }

        for target in context.discovered
        {
            let dependency = .nodeAt(target)
            keys.add(dependency.key)
            manifest.dependencies.add(ManifestDependency{dependency.name, dependency.key, true})
        }

        node.key         = node.recipe.finalKey(node.sourceKey, keys.toSlice())
        manifest.key     = node.key
        context.pack.key = node.key.value64()
        let legacyName   = .cache.legacyGraphManifestName(node.name, ref node.recipe, node.sourceKey)
        var found: Lookup
        if foreign
        {
            found = .cache.lookup(node.recipe.cooker, node.key)
        }

        if found.isHit()
        {
            // Discovery is specific to the reader. Its pack may still be shared.
            context.pack = {}
            memory = {}
            .cache.writeGraphManifest(manifest, manifestName, legacyName)
        }
        else
        {
            .cache.publishGraph(node.recipe.cooker, node.key, ref context.pack, manifest, manifestName, legacyName, memory)
            found = .cache.lookup(node.recipe.cooker, node.key)
        }

        if not found.isHit()
        {
            fail Errors.InvalidFormatError{"the cooked asset could not be published to its cache"}
        }
        node.path   = found.path
        node.cooked = true

        .mutex.lock()
        defer .mutex.unlock()
        node.discovered = #move context.discovered
        .settle(node, .Done)
    }

    // Answers a cook's request for asset `name`.
    mtd dependencyOf(context: *CookContext, name: string)->String fail
        where ends context.discovered
        where ends context.pending
    {
        .mutex.lock()
        defer .mutex.unlock()
        let node   = context.node
        let self   = .byName.find(node.name).value
        let target = .ensure(name)

        var declared = false
        for position in node.declared where node.dependencies[position] == target
        {
            declared = true
        }

        if not declared
        {
            let cycle = .pathBetween(target, self)
            if cycle.count
            {
                fail Errors.InvalidFormatError{Errors.mkString(Format.toString("a cycle of dependencies: %", .describePath(self, cycle.toSlice())))}
            }

            .link(self, target)
            var listed = false
            for other in context.discovered where other == target
            {
                listed = true
            }

            if not listed
            {
                context.discovered.add(target)
            }
        }

        let dependency = .nodes[target]
        switch dependency.state
        {
        case .Done:
            return dependency.path

        case .Failed:
            fail Errors.InvalidFormatError{Errors.mkString(Format.toString("-> %", dependency.error))}

        case .Missing:
            context.missing = true
            fail Errors.InvalidFormatError{Errors.mkString(Format.toString("-> %", dependency.error))}

        default:
            context.pending.add(target)
            fail Errors.InvalidFormatError{Errors.mkString(Format.toString("the dependency '%' is not cooked yet", name))}
        }
    }
}

// Which assets a change of a source file or of an asset affects, from the manifests of a cache.
//
// Each manifest records the source files a result read and the assets it depended on, declared
// or discovered; the index reverses them, so that the assets to cook again after a change are
// known without cooking: the readers of the file, then every asset above them.
struct ReverseIndex
{
    names:   Array!{String}                     // Asset names, held once for both kinds of edge.
    readers: HashTable!{String, Array!{u64}}     // Asset IDs that read each source file.
    parents: HashTable!{String, Array!{u64}}     // Asset IDs that depend on each asset.
}

impl ReverseIndex
{
    // Builds the index of `manifests`, normally [[Prism.Cook.Cache.manifests]].
    func build(manifests: [..] const Manifest)->ReverseIndex
    {
        var result: #returntype
        var assetIds:          HashTable!{string, u64}
        var readerMembership: HashTable!{string, HashSet!{u64}}
        var parentMembership: HashTable!{string, HashSet!{u64}}
        for ref manifest in manifests
        {
            if manifest.inputs.isEmpty() and manifest.dependencies.isEmpty()
            {
                continue
            }

            let entry = assetIds.findOrAdd(manifest.asset.toString())
            if not entry.value
            {
                result.names.add(manifest.asset)
                entry.value = result.names.count
            }

            let asset = entry.value - 1
            for ref input in manifest.inputs
            {
                let readers = result.readers.findOrAdd(input.path)
                addUnique(ref readers.value, input.path, asset, ref readerMembership)
            }

            for ref dependency in manifest.dependencies
            {
                let parents = result.parents.findOrAdd(dependency.name)
                addUnique(ref parents.value, dependency.name, asset, ref parentMembership)
            }
        }

        return result
    }

    // Returns the assets whose key changes when the file `path` changes.
    //
    // Each asset is returned once in depth-first order, following the first appearance of the
    // file readers and dependency edges in the input manifests.
    mtd const affectedBy(path: string)->Array!{String}
    {
        if let found = .readers.tryFind(path)
        {
            return .collect(found.value.toSlice())
        }

        return {}
    }

    // Returns the assets whose key changes when asset `name` changes, itself excluded.
    // The order follows [[Prism.Cook.ReverseIndex.affectedBy]].
    mtd const ancestorsOf(name: string)->Array!{String}
    {
        if let found = .parents.tryFind(name)
        {
            return .collect(found.value.toSlice(), name)
        }

        return {}
    }
}

private impl ReverseIndex
{
    // Keep insertion order in the adjacency arrays. A bounded scan handles the usual short
    // list of readers or parents; large lists get a temporary set while building.
    func addUnique(assets: *Array!{u64}, key: string, asset: u64, membership: *HashTable!{string, HashSet!{u64}})
    {
        const ScanLimit = 8_u64
        if assets.count < ScanLimit
        {
            for other in deref assets where other == asset
            {
                return
            }
        }
        else
        {
            let set = ref membership.findOrAdd(key).value
            if not set.count
            {
                for other in deref assets
                {
                    set.add(other)
                }
            }

            let before = set.count
            set.add(asset)
            if set.count == before
            {
                return
            }
        }

        assets.add(asset)
    }

    // The worklist holds the rest of each active adjacency list, so traversing one child
    // before its siblings preserves the recursive preorder without consuming the call stack.
    mtd const collect(roots: [..] const u64, excluded: maybe string = null)->Array!{String}
    {
        var result: #returntype
        var visited: HashSet!{u64}
        var pending: Array!{#type [..] const u64}
        pending.add(roots)
        while not pending.isEmpty()
        {
            let next = pending.backPtr()
            let siblings = deref next
            let asset = siblings[0]
            if siblings.count == 1
            {
                pending.removeBack()
            }
            else
            {
                deref next = siblings[1 until siblings.count]
            }
            let before = visited.count
            visited.add(asset)
            if visited.count == before
            {
                continue
            }

            let name = ref .names[asset]
            if excluded and deref name == excluded
            {
                continue
            }

            result.add(deref name)
            if let found = .parents.tryFind(deref name)
            {
                pending.add(found.value.toSlice())
            }
        }

        return result
    }
}
