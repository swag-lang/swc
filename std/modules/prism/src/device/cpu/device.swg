#global public

using Core

// Entries of the texture, buffer and storage texture tables of a [[Prism.CpuDevice]].
internal const CpuTableEntries = 16384_u32

// Entries of the sampler table of a [[Prism.CpuDevice]].
internal const CpuSamplerEntries = 1024_u32

// Bytes of the null buffer behind index zero of the buffer table.
internal const CpuNullBufferSize = 65536_u64

// Alignment of the resources placed in a heap of a [[Prism.CpuDevice]].
internal const CpuHeapAlignment = 256_u64

// First address of the fake device address range of the buffers.
internal const CpuAddressBase = 0x0000_0100_0000_0000_u64

// Nanoseconds a timestamp query of a [[Prism.CpuDevice]] advances its clock by.
internal const CpuTimestampStep = 1000_u64

// Options of [[Prism.CpuDevice.open]].
struct CpuDeviceOptions
{
    public
    {
        // Directory of the cooked shaders, in its `shaders` subdirectory, shared with the Vulkan
        // device. Empty selects the directory of [[Prism.VulkanDeviceOptions.cacheDirectory]].
        cacheDirectory: string = ""
        bakedShaders:   string = ""       // Shaders baked with the program, a read-only cook tier; empty for the `SWAG_PRISM_SHADERS` variable, else `prism-shaders` beside the executable.
        sharedShaders:  string = ""       // Shared tier of cooked shaders, read and written; empty for none.
        compileShaders: bool   = true     // Whether a shader that no tier holds is compiled; off, only the tiers answer.

        // Whether [[Prism.IDevice.submit]] fails with a [[Prism.ShaderFaultError]] when a shader it
        // ran did something undefined, which gives a result here and may give another on a GPU:
        // see [[Prism.SoftGpu.Spirv.FaultKind]]. Shaders run several times slower.
        checkShaders: bool = false

        // Whether the device has acceleration structures and ray queries
        // ([[Prism.DeviceFeatures.rayQuery]]). A renderer then traces its scene with them instead of
        // walking its own hierarchy in the shaders, which changes a few pixels, so it is off unless a
        // program asks for it.
        rayQuery: bool = false

        // Whether the device reports and runs mesh pipelines ([[Prism.DeviceFeatures.meshShaders]]),
        // through which a renderer may then draw its mesh clusters.
        meshShaders: bool = false

        shaderLanguage: ShaderLanguage     // Language of the shaders, while Prism has them in GLSL and in Swag.

        // Bytes of the one memory heap the device reports ([[Prism.IDevice.memoryStatus]]), which
        // sizes the streaming budgets of a renderer. Resources take the memory of the process
        // whatever this says.
        heapSize: u64 = 4 * 1024 * 1024 * 1024_u64
    }
}

// A shader that a [[Prism.CpuDevice]] ran did something undefined.
struct ShaderFaultError
{
    public using base: Swag.BaseError     // Error state; the message holds the pipeline and one line for each fault.
}

// Counters a [[Prism.CpuDevice]] keeps for tests and diagnostics.
struct CpuDeviceStats
{
    public
    {
        submissions:    u64     // Calls of `submit`.
        draws:          u64     // Draw commands run, an indirect draw counting once per record.
        dispatches:     u64     // Dispatch commands run.
        copies:         u64     // Buffer and texture copies run.
        passes:         u64     // Passes run.
        shaderCompiles: u64     // Shaders compiled.
        shadersFound:   u64     // Shader lookups a cook tier answered.
        loadMicros:     u64     // Microseconds spent finding or compiling the SPIR-V of stages.
        parseMicros:    u64     // Microseconds spent decoding SPIR-V into modules.
    }
}

// What a bindless table entry of a [[Prism.CpuDevice]] names.
enum CpuEntrySource
{
    Free                      // The entry is unused.
    Texture                   // A texture, whole.
    TargetColor               // A color image of a target, resolved.
    TargetDepth               // The depth image of a target.
    TargetSamples             // The multisampled color image zero of a target, for its custom resolve.
    Sampler                   // A sampler.
    Buffer                    // A range of a buffer.
    StorageTexture            // One level of a texture.
    AccelerationStructure     // A top level acceleration structure.
}

// One entry of a bindless table. Resources are named by handle, and read when a shader runs: an
// entry whose resource is gone reads as the null entry.
struct CpuEntry
{
    source: CpuEntrySource
    id:     u32     // Id of the handle of the resource.
    index:  u32     // Color image of a target, or level of a storage texture.
    offset: u64     // First byte of a buffer range.
    size:   u64     // Bytes of a buffer range; zero reaches the end of the buffer.
}

// A buffer of a [[Prism.CpuDevice]]: plain memory.
struct CpuBuffer
{
    live:       bool
    generation: u32
    slot:       u32
    desc:       BufferDesc
    data:       Array!{u8}
    address:    u64     // First address of its fake device address range, zero without `deviceAddress`.
}

// A texture of a [[Prism.CpuDevice]].
struct CpuTexture
{
    live:       bool
    generation: u32
    slot:       u32
    desc:       TextureDesc
    levels:     u32
    images:     u32     // Images of each level: six faces, the layers of an array, or one; a 3D level has `depth >> level` slices.
    texture:    SoftGpu.Image.Texture
}

// A target of a [[Prism.CpuDevice]]: resolved color images, multisampled ones when it has several
// samples, and a depth image.
struct CpuTarget
{
    live:       bool
    generation: u32
    slot:       u32
    desc:       TargetDesc     // With the sample count the device chose.
    colors:     [MaxColorImages] SoftGpu.Image.Texture
    samples:    [MaxColorImages] SoftGpu.Image.Texture
    depth:      SoftGpu.Image.Texture
    entry:      u32     // Texture table entry of the multisampled color image zero, for a custom resolve.
}

// A sampler of a [[Prism.CpuDevice]].
struct CpuSampler
{
    live:       bool
    generation: u32
    slot:       u32
    desc:       SamplerDesc
    sampler:    SoftGpu.Image.Sampler
}

// A heap of a [[Prism.CpuDevice]]: a size and a kind, its placed resources being allocations of
// their own.
struct CpuHeap
{
    live:       bool
    generation: u32
    slot:       u32
    kind:       HeapKind
    size:       u64
}

// A pool of queries of a [[Prism.CpuDevice]].
struct CpuQueryPool
{
    live:       bool
    generation: u32
    slot:       u32
    statistics: bool
    values:     Array!{u64}
}

// The range of fake device addresses of one buffer.
struct CpuAddressRange
{
    first: u64
    size:  u64
    id:    u32     // Id of the handle of the buffer.
}

// The records of one kind of resource of a [[Prism.CpuDevice]].
//
// A handle id holds the slot of its record in its low 20 bits, plus one, and the generation of the
// slot in the 12 bits above: a handle that outlives its resource names a record with another
// generation, whoever reuses the slot. Slots are reused last released first, so ids do not depend
// on anything but the calls made.
struct CpuSlots!{T}
{
    items: Array!{*T}
    free:  Array!{u32}
}

internal impl CpuSlots
{
    // Takes a record, a new one or a released one, reset to its defaults and live.
    mtd take()->*T
    {
        var record: *T
        if .free.count
        {
            let slot = .free.popBack()
            record = .items[slot]
            let generation = record.generation
            deref record      = {}
            record.generation = generation
            record.slot       = slot
        }
        else
        {
            record      = Memory.new!{T}()
            record.slot = cast(u32, .items.count)
            .items.add(record)
        }

        record.live = true
        return record
    }

    // Returns the id of the handle that names `record`.
    mtd idOf(record: *const T)->u32 => ((record.generation & 0xFFF) << 20) | (record.slot + 1)

    // Returns the live record `id` names, or null.
    mtd find(id: u32)->maybe *T
    {
        let slot = id & 0xFFFFF
        if not slot or slot > .items.count
        {
            return null
        }

        let record = .items[slot - 1]
        if not record.live or (record.generation & 0xFFF) != (id >> 20)
        {
            return null
        }

        return record
    }

    // Releases a record: its content is dropped and its slot comes back with another generation.
    mtd release(record: *T)
    {
        let generation = record.generation + 1
        let slot       = record.slot
        deref record      = {}
        record.generation = generation
        record.slot       = slot
        .free.add(slot)
    }

    // Returns the live records, in slot order.
    mtd live()->Array!{*T}
    {
        var result: #returntype
        for item in .items where item.live
        {
            result.add(item)
        }

        return result
    }

    mtd opDrop()
    {
        for item in .items
        {
            Memory.delete(item)
        }
    }
}

// The implementation of [[Prism.IDevice]] that runs on the processor, on top of SoftGpu.
//
// Every operation is synchronous and deterministic: [[Prism.IDevice.submit]] runs its command lists
// on the calling thread and returns a ticket that is complete, barriers do nothing, a texture
// is bytes, and a draw is the work of a SPIR-V interpreter and a software rasterizer that follow
// the rules of SoftGpu, so the pixels of a frame are the same on every host. The renderer runs
// on it unchanged: it draws the shaders of the Vulkan device, compiled with the same prelude, and
// reads the same bindless tables.
//
// The device has ray queries and mesh shaders only when its options ask for them. It runs one queue: the three queue kinds
// execute in submission order. [[Prism.IDevice.features]] says what it supports. Its timestamps
// count `1000` nanoseconds per write, and its pipeline statistics read zero.
#[Swag.ReflectPublic]
struct CpuDevice
{
    internal
    {
        caps:     DeviceFeatures
        counters: CpuDeviceStats
        heapSize: u64     // Bytes of the memory heap it reports.

        buffers:    CpuSlots!{CpuBuffer}
        textures:   CpuSlots!{CpuTexture}
        targets:    CpuSlots!{CpuTarget}
        pipelines:  CpuSlots!{CpuPipeline}
        samplers:   CpuSlots!{CpuSampler}
        heaps:      CpuSlots!{CpuHeap}
        queryPools: CpuSlots!{CpuQueryPool}
        structures: CpuSlots!{CpuStructure}

        // The bindless tables, by descriptor kind. Entry zero of the texture, sampler and buffer
        // tables is the null entry, which the null resources below stand behind.
        tables:     [DescriptorTableCount] Array!{CpuEntry}
        tableFree:  [DescriptorTableCount] Array!{u32}
        tableSizes: [DescriptorTableCount] u32

        nullTexture: SoftGpu.Image.Texture
        nullSampler: SoftGpu.Image.Sampler
        nullBuffer:  Array!{u8}

        addresses:   Array!{CpuAddressRange}     // Fake device address ranges, by increasing address.
        nextAddress: u64
        queueValues: [3] u64     // Last ticket value given on each queue.
        clock:       u64         // Nanoseconds of the timestamp clock.

        shaderCache:    ShaderCache
        identity:       String     // Identity the features report.
        shaderPath:     String
        shaderLanguage: ShaderLanguage
        shaderFeatures: String          // Device features in every shader key.
        threads:        bool = true     // Whether draws and dispatches share their work between the threads of the pool; the pixels are the same either way.
        prelude:        String          // Version line and prelude inserted in every stage.
        checkShaders:   bool            // Whether the modules of the pipelines report what is undefined.
    }
}

impl CpuDevice
{
    // Creates a CPU device.
    //
    // Fails when a creation of its null resources does. With `compileShaders` off, the device runs
    // from the shaders its cook tiers hold, and creating a pipeline whose shaders are in no tier
    // fails.
    func open(options: CpuDeviceOptions = {})->*CpuDevice fail
    {
        let result = Memory.new!{CpuDevice}()
        defer #fail CpuDevice.close(result)
        result.heapSize      = options.heapSize
        result.checkShaders  = options.checkShaders
        result.caps.rayQuery = options.rayQuery
        try result.createCaches(options)
        try result.createDefaults()
        result.describe()
        if options.meshShaders
        {
            result.describeMesh()
        }

        return result
    }

    // Creates a CPU device that checks its shaders, as the tests of the repository open it.
    func openTest()->*CpuDevice fail => try CpuDevice.open({checkShaders: true})

    // Releases a device and every resource it owns.
    func close(device: *CpuDevice)
        where ends device
    {
        Memory.delete(device)
    }

    // Returns the counters of the device.
    mtd stats()->CpuDeviceStats
    {
        var result  = .counters
        let shaders = .shaderCache.stats()
        result.shaderCompiles = shaders.compiled
        result.shadersFound   = shaders.found
        return result
    }

    // Returns the cache of the cooked shaders of the device.
    mtd shaders()->*ShaderCache => ref .shaderCache

    // Returns the bytes behind a fake device address, from the address to the end of its buffer, or
    // an empty slice when no buffer holds it.
    mtd resolveAddress(address: u64)->[..] u8
    {
        var first = 0_u64
        let bytes = .addressedBuffer(address, ref first)
        if bytes.count == 0
        {
            return []
        }

        let offset = address - first
        return Swag.makeSlice(cast #unconst([*] u8, bytes.buffer) + offset, bytes.count - offset)
    }

    // Returns the bytes of the buffer that holds a fake device address, and writes its first address to `first`. The
    // slice is empty when no buffer holds the address.
    mtd addressedBuffer(address: u64, first: *u64)->[..] u8
    {
        var low  = 0_u64
        var high = .addresses.count
        while low < high
        {
            let middle = (low + high) / 2
            if .addresses[middle].first + .addresses[middle].size <= address
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low >= .addresses.count or address < .addresses[low].first
        {
            return []
        }

        let range  = .addresses[low]
        let buffer = .buffers.find(range.id)
        if not buffer
        {
            return []
        }

        deref first = range.first
        return Swag.makeSlice(buffer.data.storage(), buffer.desc.size)
    }
}

internal impl CpuDevice
{
    // Opens the tiers of the cooked shaders, which the Vulkan device shares.
    mtd createCaches(options: CpuDeviceOptions) fail
    {
        var directory = String.from(options.cacheDirectory)
        if directory.isEmpty()
        {
            directory = defaultCacheDirectory()
        }

        catch Directory.create(directory, true)
        var baked = String.from(options.bakedShaders)
        if baked.isEmpty()
        {
            baked = Env.variable("SWAG_PRISM_SHADERS")
        }

        if baked.isEmpty()
        {
            let executable = Env.executablePath()
            if let location = Path.directoryName(executable)
            {
                baked = Path.combine(location, "prism-shaders")
            }
        }

        var tiers: Array!{Cook.Tier}
        .shaderPath = Path.combine(directory, "shaders")
        tiers.add(Cook.Tier{path: .shaderPath})
        if Directory.exists(baked)
        {
            tiers.add(Cook.Tier{path: baked, access: .Read})
        }

        if options.sharedShaders.count
        {
            tiers.add(Cook.Tier{path: options.sharedShaders, shared: true})
        }

        .shaderLanguage = ShaderLanguage.chosen(options.shaderLanguage)
        .shaderCache.open({cook: {tiers: tiers.toSlice()}, compile: options.compileShaders})
        try .createPrelude()
    }

    // Derives the version line and the prelude of the stages from the features of the device,
    // which are those of a Vulkan device with storage images, and with or without ray queries.
    mtd createPrelude() fail
    {
        .prelude        = String.from(.caps.rayQuery ? "#version 460\n" : "#version 450\n")
        .prelude        += .shaderLanguage.defines()
        .prelude        += VulkanPrelude
        .prelude        += VulkanImagePrelude
        .shaderFeatures = Format.toString("storageImages=true rayQuery=%", .caps.rayQuery)
        if .caps.rayQuery
        {
            .prelude += VulkanRayQueryPrelude
        }
    }

    // Creates the null resources behind index zero of the tables.
    mtd createDefaults() fail
    {
        .tableSizes[cast(u32, DescriptorKind.Texture)]               = CpuTableEntries
        .tableSizes[cast(u32, DescriptorKind.Sampler)]               = CpuSamplerEntries
        .tableSizes[cast(u32, DescriptorKind.Buffer)]                = CpuTableEntries
        .tableSizes[cast(u32, DescriptorKind.StorageTexture)]        = CpuTableEntries
        .tableSizes[cast(u32, DescriptorKind.AccelerationStructure)] = .caps.rayQuery ? CpuStructureEntries : 0
        for table in DescriptorTableCount
        {
            .tables[table].add(CpuEntry{})
        }

        // The null texture reads opaque black.
        let black: [4] u8 = [0, 0, 0, 255]
        .nullTexture = try SoftGpu.Image.Texture.create({format: .Rgba8, width: 1, height: 1})
        try .nullTexture.upload(0, 0, black)

        .nullSampler = makeSampler({})
        .nullBuffer.resize(CpuNullBufferSize)
        .nextAddress = CpuAddressBase
    }

    // Fills the features the device reports.
    mtd describe()
    {
        .identity = Format.toString("SoftGpu CPU contract %", SoftGpu.ContractVersion)
        with ref .caps
        {
            .name                              = "SoftGpu CPU"
            .identity                          = me.identity
            .compute                           = true
            .fragmentInt64Atomics              = true
            .fragmentStores                    = true
            .primitiveIds                      = true
            .storageBuffers                    = true
            .maxStorageBufferBytes             = cast(u64, Swag.U32.Max)
            .indirect                          = true
            .indirectCount                     = true
            .timestamps                        = true
            .calibratedTimestamps              = true
            .pipelineStatistics                = true
            .deviceAddress                     = true
            .maxPushConstantBytes              = MaxPushConstantBytes
            .maxBindlessTextures               = CpuTableEntries
            .maxBindlessSamplers               = CpuSamplerEntries
            .maxBindlessBuffers                = CpuTableEntries
            .maxBindlessStorageTextures        = CpuTableEntries
            .storageTextures                   = true
            .volumeTextures                    = true
            .arrayTextures                     = true
            .sampledDepth                      = true
            .sampledDepthSamples               = 1 | 4
            .r16FloatBlend                     = true
            .rgba32FloatBlend                  = true
            .maxColorImages                    = MaxColorImages
            .bcTextures                        = true
            .astcTextures                      = true
            .etc2Textures                      = true
            .maxBindlessAccelerationStructures = me.tableSizes[cast(u32, DescriptorKind.AccelerationStructure)]
        }
    }

    // Returns the buffer `handle` names.
    mtd buffer(handle: BufferHandle)->*CpuBuffer fail
    {
        let result = .buffers.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the buffer handle names no buffer of this device"}
        }

        return result
    }

    // Returns the texture `handle` names.
    mtd texture(handle: TextureHandle)->*CpuTexture fail
    {
        let result = .textures.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the texture handle names no texture of this device"}
        }

        return result
    }

    // Returns the target `handle` names.
    mtd target(handle: TargetHandle)->*CpuTarget fail
    {
        let result = .targets.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the target handle names no target of this device"}
        }

        return result
    }

    // Returns the pipeline `handle` names.
    mtd pipeline(handle: PipelineHandle)->*CpuPipeline fail
    {
        let result = .pipelines.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the pipeline handle names no pipeline of this device"}
        }

        return result
    }

    // Returns the sampler `handle` names.
    mtd sampler(handle: SamplerHandle)->*CpuSampler fail
    {
        let result = .samplers.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the sampler handle names no sampler of this device"}
        }

        return result
    }

    // Returns the heap `handle` names, of `kind`.
    mtd heap(handle: HeapHandle, kind: HeapKind)->*CpuHeap fail
    {
        let result = .heaps.find(handle.id)
        if not result or result.kind != kind
        {
            fail Errors.BadParameterError{"the heap handle names no heap of this kind on this device"}
        }

        return result
    }

    // Returns the query pool `handle` names.
    mtd queryPool(handle: QueryPoolHandle)->*CpuQueryPool fail
    {
        let result = .queryPools.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the query pool handle names no pool of this device"}
        }

        return result
    }

    // Takes a free index of a table, or fails when it is full.
    mtd takeIndex(kind: DescriptorKind, entry: CpuEntry)->u32 fail
    {
        let table = cast(u32, kind)
        if .tableFree[table].count
        {
            let index = .tableFree[table].popBack()
            .tables[table][index] = entry
            return index
        }

        if .tables[table].count >= .tableSizes[table]
        {
            fail Swag.SystemError{Errors.mkString(Format.toString("the bindless table % is full (% entries)", kind, .tables[table].count))}
        }

        .tables[table].add(entry)
        return cast(u32, .tables[table].count - 1)
    }

    // Gives a range of fake device addresses to `buffer`, which keeps it as long as it lives.
    mtd addAddress(buffer: *CpuBuffer)
        where ends .addresses
    {
        let size = (buffer.desc.size + 255) & ~255_u64
        buffer.address = .nextAddress
        .addresses.add(CpuAddressRange{.nextAddress, buffer.desc.size, .buffers.idOf(buffer)})
        .nextAddress += size
    }
}
