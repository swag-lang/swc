#global public

using Core

// The adapter and driver that produced an opaque Vulkan pipeline cache.
struct PipelineCacheKey
{
    public vendor: u32
    public device: u32
    public driver: u32
}

// Holds any storage reservation until the cache bytes are consumed.
interface IPipelineCacheLease
{
    mtd release()
}

// Owns a cache blob and any associated storage reservation.
#[Swag.NoCopy]
struct PipelineCacheData
{
    public bytes: Array!{u8}
    public lease: maybe IPipelineCacheLease
}

impl PipelineCacheData
{
    mtd opDrop()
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

    // Releases the storage owned by this store.
    mtd release()
}
