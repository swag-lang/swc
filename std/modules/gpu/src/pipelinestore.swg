#global public
#global #[Swag.StrictSafety]

using Core

// The adapter and driver that produced an opaque Vulkan pipeline cache.
struct PipelineCacheKey
{
    public vendor: u32
    public device: u32
    public driver: u32
}

// Holds a storage reservation independently of the cache bytes.
interface IPipelineCacheLease
{
    // Releases the storage reservation and consumes the lease.
    mtd release()
        where ends me
        where drops IPipelineCacheLease
}

// Owns a cache blob and releases its optional reservation after freeing the blob.
#[Swag.NoCopy]
struct PipelineCacheData
{
    public bytes: Array!{u8}
    #[Swag.Owns]
    public lease: maybe IPipelineCacheLease     // Optional reservation held until the blob is dropped.
}

impl PipelineCacheData
{
    mtd opDrop()
        where ends .bytes
        where ends .lease
        where drops IPipelineCacheLease
    {
        .bytes.free()
        .lease?.release()
    }
}

// Stores opaque native pipeline cache blobs. The device owns the optional store and releases it
// after its last read and save. Reads and idle saves can run on worker threads.
interface IPipelineStore
{
    // Returns the complete blob for the key, or an empty result when the cache is unavailable.
    mtd const load(key: PipelineCacheKey)->PipelineCacheData fail

    // Supplies `capacity` bytes to `fill` and publishes the bytes it wrote when it succeeds.
    //
    // A store may skip the write without calling `fill`. The store must call it synchronously
    // and may borrow its captures only for the duration of this call.
    mtd const save(key: PipelineCacheKey, capacity: u64, fill: func||([..] u8)->u64 fail) fail

    // Releases the store and the storage that it owns.
    mtd release()
        where ends me
        where drops IPipelineStore
}
