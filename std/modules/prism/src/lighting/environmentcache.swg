using Core

// What a file of an [[EnvironmentCache]] holds.
enum BakeKind: u32
{
    Environment = 1     // The cubes and harmonics of one environment.
    BrdfTable   = 2     // The split-sum BRDF table of a baker.
}

// Counts of what an [[EnvironmentCache]] did, for the tests and for diagnostics.
struct EnvironmentCacheStats
{
    reads:  u32     // Files read back and accepted.
    writes: u32     // Files handed to a worker to write.
}

// Results of an [[Prism.EnvironmentBaker]] kept in the cook cache of the renderer
// ([[Prism.Cook.Cache]], std.assets.001), so that a later process reads them back instead of
// computing them again (std.prism.019).
//
// A result is a pack of one resource, in the environment or BRDF table section, whose payload the
// baker lays out, published by the cooker `prism-environment` or `prism-brdf`. Its key hashes
// everything the result depends on, the device and the filter shaders included, so a result
// computed by another driver or shader is never read. A pack the cache finds but that does not
// hold the resource is removed and computed again.
//
// A write packs, compresses and publishes the payload on a worker of the shared pool, so the
// thread that baked it does not wait for the disk. The cook cache writes each file to a temporary
// name renamed over the final one, so a reader never sees a file partly written, and bounds its
// local tier by [[Prism.Cook.CacheOptions.localBudget]], evicting the least recently written or
// read files first, those of keys no longer computed included; the first write also removes the
// files of the format before the cook cache, which nothing reads. A read of a result still being
// written waits for its write; [[Prism.EnvironmentCache.wait]] and dropping the cache wait for
// every write.
#[Swag.NoCopy]
struct EnvironmentCache
{
    cook:    maybe *Cook.Cache     // Null for a cache that keeps nothing. Borrowed from the renderer.
    stats:   EnvironmentCacheStats
    pending: Array!{*EnvironmentWrite}     // Writes handed to workers, finished or not.
    swept:   bool     // Whether a write has removed the files of the earlier format.
}

// One write of an [[EnvironmentCache]], owned by the cache, run on a worker.
#[Swag.NoCopy]
struct EnvironmentWrite
{
    kind:    BakeKind
    key:     Cook.Key
    payload: Array!{u8}
    memory:  Shared!{Cook.MemoryCharge}
    legacy:  String     // Directory to remove the files of the earlier format from; empty for none.
    work:    Swag.Work
}

impl EnvironmentWrite
{
    // Packs the payload and publishes it to `cook`.
    mtd run(cook: *Cook.Cache)
    {
        let cooker = EnvironmentCache.cookerFor(.kind)
        var writer = Streaming.Pack.Writer.create(cooker.producer(), .key.value64())
        let parts: [1] [..] const u8 = [.payload.toSlice()]
        writer.add(cast(u32, EnvironmentCache.sectionOf(.kind)), EnvironmentCache.resourceOf(.kind), parts)
        let bytes = writer.finish()
        cook.publish(cooker, .key, bytes.toSlice())
        .payload.free()
        .memory = {}
        if .legacy.count
        {
            removeLegacyFiles(.legacy)
        }
    }

    // Removes the files the cache wrote before it used the cook cache, `.prismibl` files named by
    // kind and key, from `directory`: no key finds them, and the cook cache evicts only its own.
    func removeLegacyFiles(directory: string)
    {
        let files = catch Directory.enumerateFiles(directory) orelse Array!{File.FileInfo}{}
        for file in files where (Path.extension(file.fullName) orelse "") == ".prismibl"
        {
            catch File.delete(file.fullName)
        }
    }
}

impl EnvironmentCache
{
    // Waits for the writes in flight before the cook cache they borrow can go.
    mtd opDrop()
    {
        .wait()
    }

    // Returns whether the cache keeps anything.
    mtd const enabled()->bool => .cook != null

    // Returns the cooker of the results of `kind`.
    func cookerFor(kind: BakeKind)->Cook.Cooker => cookerOf(kind == .Environment ? "prism-environment" : "prism-brdf")

    // Returns the file the result of `kind` and `key` has in the local tier, whether it is there or
    // not; empty for a cache that keeps nothing.
    mtd const path(kind: BakeKind, key: Cook.Key)->String
    {
        if let cook = .cook
        {
            return cook.localPath(cookerFor(kind), key)
        }

        return {}
    }

    // Returns the payload of the result of `kind` and `key`, empty when the cache holds none or
    // holds one without the resource.
    //
    // Waits for a write of that result still in flight.
    mtd read(kind: BakeKind, key: Cook.Key)->Array!{u8}
    {
        let cook = .cook
        if not cook
        {
            return {}
        }

        for job in .pending where job.kind == kind and job.key == key
        {
            job.work.wait()
        }

        let cooker = cookerFor(kind)
        let found  = cook.lookup(cooker, key)
        if not found.isHit()
        {
            return {}
        }

        var result = readCookedResource(found.path, cooker, key, sectionOf(kind), resourceOf(kind))
        if result.count
        {
            .stats.reads += 1
        }
        else
        {
            cook.remove(cooker, key)
        }

        return result
    }

    // Publishes `payload` as the result of `kind` and `key`, on a worker.
    //
    // It returns at once. A declined write leaves the live environment usable and the next load can bake again.
    mtd write(kind: BakeKind, key: Cook.Key, payload: #move Array!{u8})
        where ends .pending
    {
        let cook = .cook
        if not cook
        {
            return
        }

        .reap()
        if payload.count > cook.cookMemoryLimit() / 4
        {
            cook.noteLimitedCook()
            return
        }
        let memory = cook.reserveCookMemory(payload.count * 4)
        if not memory.hasValue()
        {
            cook.noteLimitedCook()
            return
        }

        let job = Memory.new!{EnvironmentWrite}()
        job.memory  = memory
        job.kind    = kind
        job.key     = key
        job.payload = #move payload
        if not .swept
        {
            job.legacy = Path.directoryName(cook.localPath(cookerFor(kind), key)) orelse ""
            .swept     = true
        }

        .pending.add(job)
        .stats.writes += 1

        // A capture keeps the declared type of what it captures, not the narrowed one.
        job.work.submit(func|job, cook|() { job.run(unwrap cook) }, .Background)
    }

    // Waits until every write handed to a worker is on disk, or has failed.
    mtd wait()
    {
        for job in .pending
        {
            job.work.wait()
            Memory.delete(job)
        }

        .pending.clear()
    }

    // Releases the writes that have finished.
    mtd reap()
    {
        var index = 0_u64
        while index < .pending.count
        {
            let job = .pending[index]
            if job.work.isPending()
            {
                index += 1
                continue
            }

            Memory.delete(job)
            .pending.removeAt(index)
        }
    }

    // Returns the section of the pack of `kind`.
    func sectionOf(kind: BakeKind)->CookedSection => kind == .Environment ? .Environment : .BrdfTable

    // Returns the name of the resource of the pack of `kind`.
    func resourceOf(kind: BakeKind)->string => kind == .Environment ? "environment" : "brdf"
}

// Appends the bytes of `value` to `bytes`.
func appendValue!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}
