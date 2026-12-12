#global public

using Core

// Says what a [[Prism.IDevice]] supports.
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
        compute:                           bool            // Compute pipelines and dispatches.
        storageBuffers:                    bool            // Buffers that shaders read and write, and their descriptors.
        indirect:                          bool            // Indirect draws and dispatches.
        timestamps:                        bool            // Timestamp queries.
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
        maxColorImages:                    u32    = 1      // Color images of one target or pass, at most [[Prism.MaxColorImages]].
        maxBindlessStorageTextures:        u32             // Entries of the storage texture table.
        maxBindlessAccelerationStructures: u32             // Entries of the acceleration structure table.
    }
}
