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
        name:                 string = ""             // Backend and driver, for diagnostics.
        compute:              bool                    // Compute pipelines and dispatches.
        storageBuffers:       bool                    // Buffers that shaders read and write, and their descriptors.
        indirect:             bool                    // Indirect draws and dispatches.
        timestamps:           bool                    // Timestamp queries.
        deviceAddress:        bool                    // GPU addresses of buffers.
        asyncCompute:         bool                    // A compute queue that runs beside the graphics queue.
        transferQueue:        bool                    // A copy queue that runs beside the graphics queue.
        maxPushConstantBytes: u32                     // Largest push constant block of a pipeline.
        maxBindlessTextures:  u32                     // Entries of the texture table.
        maxBindlessSamplers:  u32                     // Entries of the sampler table.
        maxBindlessBuffers:   u32                     // Entries of the buffer table.
    }
}
