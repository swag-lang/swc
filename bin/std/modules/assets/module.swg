/*
Assets is the asset pipeline shared by Swag engines and tools: it reads resources by priority in
batched I/O, stores cooked resources in packs read by byte range, and cooks each asset once, by
content, into tiers of results shared between machines. It depends only on Core and talks to no
graphics, audio or other device: a renderer, an audio engine, a physics or gameplay data loader,
a tool or a server without a GPU each plug their own resource kinds in.

- [[Assets.Streaming]] schedules reads. [[Assets.Streaming.Loader]] takes requests for byte
  ranges of named resources, each with a priority, dependencies, a coalescing key and an optional
  decode function, reads them in batches through an [[Assets.Streaming.ISource]]
  ([[Assets.Streaming.FileSource]] on `io_uring` or I/O threads,
  [[Assets.Streaming.MemorySource]]), decodes them on worker threads and delivers them through
  [[Assets.Streaming.Loader.pump]] on the thread the owner chooses.
- [[Assets.Streaming.Pack]] is the cooked container, the storage counterpart of a source: one
  versioned file of named resources cut in chunks that are each compressed and checked alone, so
  that any range is read and decompressed chunk by chunk.
  [[Assets.Streaming.Pack.Writer]] writes one, [[Assets.Streaming.Pack.Index]] reads its tables
  and [[Assets.Streaming.Pack.Source]] serves it to a loader. The guide below describes the
  format.
- [[Assets.Cook]] derives packs from sources. [[Assets.Cook.Cache]] finds a result by a key
  that hashes the content of its inputs in local, baked and shared tiers, and
  [[Assets.Cook.Graph]] cooks a hierarchy of assets, dependencies first, each key once.

```swag
var memory: Streaming.MemorySource
memory.add("greeting", "hello")
var loader = Streaming.Loader.create({manual: true})
let request = loader.request({source: ref memory, resource: "greeting", size: 5})
var delivered: Array!{Streaming.Request}
loader.pump(ref delivered)
Swag.assert(loader.state(request) == .Ready and cast(string, loader.data(request)) == "hello")
loader.release(request)
```

A loader, a pack source and a cook cache must not move once they are in use. Reads and cooks
report missing files, damaged packs and failed decodes through `fail` or through the failed state
of their request; a damaged or foreign cooked result is a miss, never an error.
*/

#import("core")

#static if #os == Swag.TargetOs.Linux
{
    #import("linux")
}

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Assets"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/assets"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.assets"
    cfg.genDoc.titleContent = "Assets"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
