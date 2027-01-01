#global public
#global #[Swag.StrictSafety]

using Core

// What the driver built for one pipeline: on another adapter, with another driver or for another pipeline, it is of no use.
struct PipelineCacheKey
{
    public vendor:   u32
    public device:   u32
    public driver:   u32
    public pipeline: u64     // Hash of its stages and of its state.
}

// Stores what the driver built for each pipeline. The device owns the optional store and releases it
// after its last read and save. Reads and saves run on several threads at once.
interface IPipelineStore
{
    // Returns the complete blob for the key, or an empty result when the store has none.
    mtd const load(key: PipelineCacheKey)->Array!{u8} fail

    // Publishes the blob of the key, in place of the one that it had.
    mtd const save(key: PipelineCacheKey, bytes: [..] const u8) fail

    // Releases the store and the storage that it owns.
    mtd release()
        where ends me
        where drops IPipelineStore
}
