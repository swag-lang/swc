#global public

using Core, Core.Math

// What a [[Prism.Renderer]] cooks, and where it keeps what it cooked (std.prism.024).
//
// The renderer cooks the images without levels into textures of levels, the streamed primitives
// into levels of detail, and the environments and the BRDF table it bakes. Each result lives in
// the tiers of a [[Prism.Cook.Cache]] under a key that hashes the content of its sources: a local
// directory first, then, when `shared` is given, a directory that several machines share, such as
// a network share, where a result one machine published is found by the others. A shared tier
// that does not answer within `sharedTimeout` milliseconds is left alone for a while: the
// renderer cooks instead of waiting.
struct CookOptions
{
    public
    {
        enabled:           bool                   = true           // Whether anything is cooked, or read cooked, at all.
        directory:         string                 = ""             // Local tier; empty for `cache` under Prism's default cache root. Tests use no implicit local tier.
        shared:            string                 = ""             // Shared tier, searched after the local one; empty for none.
        sharedAccess:      Cook.TierAccess        = .ReadWrite     // Whether the shared tier is read, written, or both.
        sharedCompression: Cook.SharedCompression = .None          // Format of packs published to the shared tier.
        adaptiveLocal:     bool     // Reclaims confirmed shared copies and compacts cold local packs under disk pressure.
        copyShared:        bool                   = true           // Whether a result found in the shared tier is copied to the local one, or read where it lies.
        cookMemoryBudget:  u64                    = Cook.DefaultMemoryBudget     // Estimated CPU workspace for cooks and streamed decodes. Concurrent work shares the smallest active configured budget.
        localBudget:       u64                    = 0              // Optional ceiling in bytes for packs and manifests. Zero uses the free-space policy alone.
        sharedTimeout:     u32                    = 2000           // Milliseconds a shared operation may wait without progress.
        racyWindow:        u32                    = 2000           // Milliseconds after its last change during which a file is hashed again at each run: file systems, network ones above all, keep coarse modification times.
        onDemand:          bool                   = true           // Whether a result found in no tier is cooked; otherwise the source is used as it is.
        textures:          bool                   = true           // Whether images without levels are cooked into textures of levels.
        meshes:            bool                   = true           // Whether streamed primitives are cooked into levels of detail.
        environments:      bool                   = true           // Whether baked environments and the BRDF table are kept.

        // Opts into the experimental Vulkan BC7 encoder for new texture base levels. Each texture goes
        // to the side that the durations measured during the run show to be faster; the device opens in
        // the background after enough CPU encoding. Existing CPU packs take priority. Unavailable or
        // failed Vulkan work uses the CPU encoder.
        vulkanBc7: bool

        // Stores cluster pages with 16-bit indices in uncompressed chunks.
        // Changes the recipe of paged meshes so both storage layouts can coexist.
        rawMeshPages: bool

        localFreeSpaceReserve: u64 = Cook.DefaultLocalFreeSpaceReserve     // Minimum free bytes to leave on the local cache volume. Zero reserves no space.
    }
}

// Selects the workload of a [[Prism.Renderer]] at creation.
enum RendererMode
{
    Standard      // General scene rendering with the configured preparation and cooking options.
    Thumbnail     // Single-frame studio previews with on-demand pipelines and no mesh or texture cooking.
}

// How a [[Prism.Renderer]] measures the time between its frames and bounds their work.
//
// A view can provide its own effect times through [[Prism.RenderViewTiming]].
enum FramePacing
{
    Automatic     // `Fixed` in a test run, started with the `swag.test` argument, `Clock` otherwise.
    Clock         // Time comes from the clock, and wall-clock limits cut the streaming work of a frame.

    // Every frame lasts `FramePacing.FrameSeconds` for exposure adaptation, fog wind and level
    // crossfades, dynamic resolution ignores the measured frame time, and only count and byte
    // limits bound the streaming work: what a frame does then depends on the frames before it,
    // never on the speed or the load of the machine.
    Fixed
}

impl FramePacing
{
    public const FrameSeconds = 1.0_f32 / 60     // Duration of a frame under `Fixed`.
}

// Settings of a [[Prism.Renderer]], fixed when it is created.
struct RendererOptions
{
    public
    {
        cook: CookOptions     // What the renderer cooks, and where it keeps it.

        // The level the renderer's [[Prism.Renderer.settings]] start from ([[Prism.RenderSettings.setQuality]]).
        // A thumbnail renderer always starts from `Reference`. Tests that compare frames ask for
        // `Reference` too: its frames depend on the scene and the camera alone.
        quality: RenderQuality = .High

        // Builds material shaders and graphics pipelines off the render thread on Gpu.Vulkan.
        //
        // A device with [[Gpu.IPipelineAdoption]] can also prepare optional effects in the background.
        //
        // With Vulkan shader fallbacks, a shared neutral pipeline keeps resident geometry
        // visible while its specialized material cooks. Without them, pending draws wait.
        deferMaterialPipelines: bool

        // Starts preparing common fixed pipelines when the renderer is created.
        //
        // A device that offers [[Gpu.IPipelinePreparation]] can prepare them for the first frame.
        preparePipelines: bool = true

        // Starts file-backed geometry and image streaming for each uploaded scene.
        //
        // Set to false when the engine selects the resources of active world cells with
        // [[Prism.Renderer.setMeshStreamingActive]] and [[Prism.Renderer.setImageStreamingActive]].
        streamOnUpload: bool = true

        // Selects the setup and initial render settings. Thumbnail mode disables pipeline
        // preparation, deferred material pipelines, and mesh and texture cooking.
        mode: RendererMode = .Standard

        // Selects whether frames follow the clock or advance by fixed steps.
        pacing: FramePacing

        // Side of the split-sum BRDF table in texels, and GGX samples integrated per texel; zero
        // keeps the defaults of [[Prism.EnvironmentBakerOptions]], or on [[Prism.CpuDevice]], which
        // integrates the table slowly, 64 texels and 128 samples.
        brdfTableSize:    u32
        brdfTableSamples: u32
    }
}
