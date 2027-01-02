#global #[Swag.StrictSafety]
#global public

using Core

// Says what a [[Gpu.IDevice]] supports.
//
// Every device accepts every call of the contract. A feature it lacks makes the matching creation
// fail, and a command that needs it fail the submission; the portable layer reads these flags to
// choose its path before recording.
struct DeviceFeatures
{
    public
    {
        name:                              string = ""     // Backend and driver, for diagnostics.
        identity:                          string = ""     // Backend, adapter and driver version, the same in every run on one machine: keys what is cached from the results of the device.
        adapterLuid:                       u64             // Locally unique identifier of the adapter, for [[Core.Hardware.graphicsClock]]; zero when the system gives none.
        compute:                           bool            // Compute pipelines and dispatches.
        maxDispatchGroups:                 [3] u32 = [65535, 65535, 65535]  // Largest direct dispatch grid, in workgroups along each axis.
        float32Rte:                        bool            // Round-to-nearest-even execution mode for 32-bit shader floats.
        float32DenormPreserve:             bool            // Preservation of 32-bit shader subnormal values.
        float32SignedZeroInfNanPreserve:   bool            // Preservation of signed zero, infinities and NaNs in 32-bit shader floats.
        shaderInt64:                       bool            // 64-bit integer computations in shaders.
        bufferInt64Atomics:                bool            // 64-bit atomic operations on shader storage buffers.
        sharedInt64Atomics:                bool            // 64-bit atomic operations in workgroup memory.
        fragmentInt64Atomics:              bool            // 64-bit atomic operations on storage buffers in fragment shaders.
        fragmentStores:                    bool            // Writes and 32-bit atomic operations on storage buffers in fragment shaders.
        primitiveIds:                      bool            // Fragment shaders read the index of their triangle in its draw, `gl_PrimitiveID`.
        maxStorageBufferBytes:             u64             // Largest byte range a storage buffer descriptor can name.
        storageBuffers:                    bool            // Buffers that shaders read and write, and their descriptors.
        indirect:                          bool            // Indirect draws and dispatches.
        indirectFirstInstance:             bool            // Indirect arguments may name a nonzero first instance.
        indirectCount:                     bool            // Indirect draws of several records whose count a buffer holds, from any first instance.
        maxIndirectDrawCount:              u32 = Swag.U32.Max  // Largest record count in one indirect draw command.
        timestamps:                        bool            // Timestamp queries.
        calibratedTimestamps:              bool            // GPU timestamps convertible to the CPU's monotonic clock.
        pipelineStatistics:                bool            // Graphics and compute pipeline statistics queries.
        deviceAddress:                     bool            // GPU addresses of buffers.
        asyncCompute:                      bool            // A compute queue that runs beside the graphics queue.
        transferQueue:                     bool            // A copy queue that runs beside the graphics queue.
        maxPushConstantBytes:              u32             // Largest push constant block of a pipeline.
        maxBindlessTextures:               u32             // Entries of the texture table.
        maxBindlessSamplers:               u32             // Entries of the sampler table.
        maxBindlessBuffers:                u32             // Entries of the buffer table.
        storageTextures:                   bool            // Textures that shaders write as storage images, and their descriptors.
        rayQuery:                          bool            // Acceleration structures, their builds, and ray queries in shaders.
        volumeTextures:                    bool            // 3D textures.
        arrayTextures:                     bool            // 2D array textures.
        sampledDepth:                      bool            // Depth images of targets that shaders read.
        sampledDepthSamples:               u32             // Sample counts of targets whose depth image shaders read, one bit per count: one for single-sampled targets only, zero without `sampledDepth`.
        r16FloatBlend:                     bool            // Blendable single-channel float color images that shaders can sample.
        rgba32FloatBlend:                  bool            // Blendable [[Gpu.TextureFormat.Rgba32Float]] color images that shaders can sample.
        dynamicFrontFace:                  bool            // Material draws can select their winding when binding the pipeline.
        dynamicDepthBias:                  bool            // Shadow depth passes can set bias when recording.
        maxColorImages:                    u32    = 1      // Color images of one target or pass, at most [[Gpu.MaxColorImages]].
        maxBindlessStorageTextures:        u32             // Entries of the storage texture table.
        maxBindlessAccelerationStructures: u32             // Entries of the acceleration structure table.
        bcTextures:                        bool            // Sampled textures of BC1 to BC7 blocks.
        astcTextures:                      bool            // Sampled textures of ASTC 4x4 LDR blocks.
        etc2Textures:                      bool            // Sampled textures of ETC2 RGB and RGBA blocks.
        meshShaders:                       bool            // Graphics pipelines of task and mesh stages, and their draws ([[Gpu.CommandList.drawMeshTasks]]).
        maxMeshOutputVertices:             u32             // Vertices one mesh workgroup emits at most, with `meshShaders`.
        maxMeshOutputPrimitives:           u32             // Primitives one mesh workgroup emits at most, with `meshShaders`.
        maxMeshWorkGroupInvocations:       u32             // Invocations of one mesh workgroup at most, with `meshShaders`.
        maxTaskWorkGroupInvocations:       u32             // Invocations of one task workgroup at most, with `meshShaders`.
        maxTaskPayloadBytes:               u32             // Bytes of the payload a task workgroup hands to its mesh workgroups, with `meshShaders`.
        maxMeshTaskGroups:                 u32             // Workgroups one task draw, or one task workgroup, launches along X at most, with `meshShaders`.
        maxSamplerAnisotropy:              f32    = 1      // Largest ratio available to [[Gpu.SamplerDesc.maxAnisotropy]]. One selects isotropic sampling.
        maxPointSize:                      f32    = 1      // Largest side in pixels of the square that a vertex draws: see [[Gpu.PrimitiveTopology.Points]].
        independentColorWrites:            bool            // Color attachments may use different write masks in a graphics pipeline.
    }
}

// Block format that universal textures, such as KTX2 BasisLZ and UASTC, are transcoded to for
// the GPU, or `None` to keep them decoded.
enum TextureCompression
{
    None        // Decoded RGBA8 texels.
    Bc7         // BC7 blocks, for desktop GPUs.
    Astc4x4     // ASTC 4x4 LDR blocks, for most mobile GPUs.
    Etc2        // ETC2 RGB or RGBA blocks, for older mobile GPUs.
}

impl DeviceFeatures
{
    // Reports whether a shader can require all execution modes in [[Swag.Shader.StrictFloat32]].
    //
    // These are round-to-nearest-even, subnormal preservation, and preservation of signed
    // zero, infinities and NaNs. Individual flags remain available for other shader contracts.
    mtd const supportsStrictFloat32()->bool
        => .float32Rte and .float32DenormPreserve and .float32SignedZeroInfNanPreserve

    // Reports whether the device samples textures of `format`: always for texel formats, and for
    // a block-compressed format with its feature.
    mtd const samplesFormat(format: TextureFormat)->bool
    {
        switch format
        {
        case .Bc1, .Bc1Srgb, .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb,
             .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat, .Bc7, .Bc7Srgb:
            return .bcTextures

        case .Astc4x4, .Astc4x4Srgb: return .astcTextures
        case .Etc2Rgb, .Etc2RgbSrgb, .Etc2Rgba, .Etc2RgbaSrgb: return .etc2Textures
        default: return true
        }
    }

    // Returns the block format to transcode universal textures to: BC7, then ASTC 4x4, then ETC2,
    // whichever the device samples first, or `None` when it samples none of them.
    mtd const preferredTextureCompression()->TextureCompression
    {
        if .bcTextures
        {
            return .Bc7
        }

        if .astcTextures
        {
            return .Astc4x4
        }

        return .etc2Textures ? .Etc2 : .None
    }
}
