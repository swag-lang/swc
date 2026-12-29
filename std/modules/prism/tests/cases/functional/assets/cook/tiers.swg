#global private

using Swag, Core

const Baker = Cook.Cooker{name: "baker", version: 1}

func bakerKey(seed: u64)->Cook.Key
{
    var builder = Cook.KeyBuilder.create(Baker)
    builder.addNumber("seed", seed)
    return builder.finish()
}

func uncompressedCookPack(key: Cook.Key, payload: [..] const u8)->Array!{u8}
{
    var writer = Streaming.Pack.Writer.create(Baker.producer(), key.value64())
    let parts: [1] [..] const u8 = [payload]
    writer.addRaw(1, "data", parts, [], prefixParts: 1)
    return writer.finish()
}

// A pack larger than the transfer window survives repeated handoffs in both directions.
// Another machine with an empty local tier finds it on the share, then finds it locally.
#test
{
    let directory = CookDirectory.create("cookshared")
    let key       = bakerKey(1)
    let pack      = cookPack(Baker, key, testNoiseBytes(5 * 1024 * 1024, 1).toSlice())
    let name      = Cook.Cache.fileName(Baker, key)
    Swag.require(pack.count > 4 * 1024 * 1024)

    scope
    {
        let aPath   = directory.file("a")
        let nasPath = directory.file("nas")
        let tiers:    [2] Cook.Tier = [{path: aPath}, {path: nasPath, shared: true}]
        var machineA: Cook.Cache
        machineA.open({tiers: tiers, sharedTimeout: PatientTimeout})
        Swag.require(not machineA.lookup(Baker, key).isHit())
        machineA.publish(Baker, key, pack.toSlice())
        Swag.require(machineA.lookup(Baker, key).tier == 0)
        machineA.tiers[1].work.wait()
    }

    Swag.require(File.exists(Path.combine(directory.file("nas"), name)))

    let bPath   = directory.file("b")
    let nasPath = directory.file("nas")
    let tiers:    [2] Cook.Tier = [{path: bPath}, {path: nasPath, shared: true}]
    var machineB: Cook.Cache
    machineB.open({tiers: tiers, sharedTimeout: PatientTimeout})
    let found = machineB.lookup(Baker, key)
    Swag.require(found.isHit() and found.tier == 1)
    Swag.require(found.path == Path.combine(directory.file("b"), name))
    Swag.require(machineB.lookupUsesLocalFile(ref found))
    Swag.require(machineB.lookup(Baker, key).tier == 0)
    Swag.require(machineB.stats().sharedHits == 1 and machineB.stats().localHits == 1)
    let bytes = expect File.readAllBytes(found.path)
    Swag.require(bytes.count == pack.count and Memory.compare(unwrap bytes.buffer, unwrap pack.buffer, pack.count) == 0)

    // Without copies, a shared result is read where it is.
    let cPath = directory.file("c")
    let readTiers: [2] Cook.Tier = [{path: cPath}, {path: nasPath, shared: true}]
    var reader:    Cook.Cache
    reader.open({tiers: readTiers, sharedTimeout: PatientTimeout, copyShared: false})
    let shared = reader.lookup(Baker, key)
    Swag.require(shared.tier == 1 and shared.path == Path.combine(directory.file("nas"), name))
    Swag.require(not reader.lookupUsesLocalFile(ref shared))
    Swag.require(not File.exists(Path.combine(directory.file("c"), name)))
}

// Changing the writer codec replaces the same result. Readers use the on-disk codec,
// and the installed file stays a standard pack, including across block boundaries.
#test
{
    let directory = CookDirectory.create("shared-compression")
    let nas = directory.file("nas")
    let key = bakerKey(13)
    let name = Cook.Cache.fileName(Baker, key)
    let path = Path.combine(nas, name)
    var payload: Array!{u8}
    payload.resize(Cook.SharedBlockBytes)
    payload.add(testNoiseBytes(20_000, 13).toSlice())
    let pack = uncompressedCookPack(key, payload.toSlice())
    Swag.require(pack.count > Cook.SharedBlockBytes)

    for codec, index in [Cook.SharedCompression.Lz4, .None, .Zstd]
    {
        var writer: Cook.Cache
        writer.open({tiers: [{path: nas, access: .Write, shared: true, compression: codec}]})
        writer.publish(Baker, key, pack.toSlice())
        writer.tiers[0].work.wait()
        Swag.require(writer.stats().sharedPublished == 1)
        let stored = expect File.info(path)
        Swag.check(codec == .None ? stored.size == pack.count : stored.size < pack.count / 2)
        Swag.check(countCookFiles(nas, Cook.Cache.PackExtension) == 1 and countCookFiles(nas, ".tmp") == 0)

        let local = directory.file(Format.toString("reader-%", index))
        let tiers: [2] Cook.Tier = [{path: local}, {path: nas, access: .Read, shared: true}]
        var reader: Cook.Cache
        reader.open({tiers: tiers, sharedTimeout: PatientTimeout})
        let hit = reader.lookup(Baker, key)
        Swag.require(hit.tier == 1 and reader.lookupUsesLocalFile(ref hit))
        let bytes = expect File.readAllBytes(hit.path)
        Swag.check(bytes.toSlice() == pack.toSlice())
        Swag.check(reader.stats().cookMemoryReserved == 0)

        var inPlace: Cook.Cache
        inPlace.open({tiers: tiers[1 to], sharedTimeout: PatientTimeout, copyShared: false})
        Swag.check(inPlace.lookup(Baker, key).isHit() == (codec == .None))
        let remote = inPlace.lookup(Baker, key, null, allowEncodedShared: true)
        Swag.require(remote.isHit() and not inPlace.lookupUsesLocalFile(ref remote))
        // A single request can span two compression blocks and can start anywhere.
        let first = Cook.SharedBlockBytes - 17
        var sample: [64] u8
        var localFiles = Streaming.FileSource.create({threads: 1})
        let files = inPlace.packFiles(remote.path, ref localFiles)
        expect Cook.readPackRange(files, remote.path, first, sample)
        Swag.check(sample == pack.toSlice()[first until first + sample.count])
    }

    let limited = directory.file("limited")
    let tiers: [2] Cook.Tier = [{path: limited}, {path: nas, access: .Read, shared: true}]
    var reader: Cook.Cache
    reader.open({tiers: tiers, sharedTimeout: PatientTimeout, localBudget: pack.count - 1})
    let oversized = reader.lookup(Baker, key, null, allowEncodedShared: true)
    Swag.check(oversized.isHit() and not reader.lookupUsesLocalFile(ref oversized))
    Swag.check(reader.stats().localCacheFull == 1 and not File.exists(Path.combine(limited, name)))

    var full: Cook.Cache
    full.open({tiers: tiers, sharedTimeout: PatientTimeout, localFreeSpaceReserve: Swag.U64.Max})
    let uninstalled = full.lookup(Baker, key, null, allowEncodedShared: true)
    Swag.check(uninstalled.isHit() and not full.lookupUsesLocalFile(ref uninstalled))
    Swag.check(full.stats().localCacheFull == 1 and not File.exists(Path.combine(limited, name)))
}

// Evicted optional mips still stream in place with compression enabled on the share.
#test
{
    let directory = CookDirectory.create("shared-compression-mip0")
    let nas = directory.file("nas")
    let cooker = TextureCook.mip0Cooker()
    let key = bakerKey(15)
    let pack = cookPack(cooker, key, "optional mip")
    var writer, reader: Cook.Cache
    writer.open({tiers: [{path: nas, access: .Write, shared: true, compression: .Zstd}]})
    reader.open({tiers: [{path: nas, access: .Read, shared: true}], sharedTimeout: PatientTimeout, copyShared: false})
    writer.publish(cooker, key, pack.toSlice())
    writer.tiers[0].work.wait()

    let hit = reader.lookup(cooker, key, null, allowEncodedShared: true)
    Swag.require(hit.tier == 0 and not reader.lookupUsesLocalFile(ref hit))
    var bytes: Array!{u8}
    bytes.resize(pack.count)
    var localFiles = Streaming.FileSource.create({threads: 1})
    expect Cook.readPackRange(reader.packFiles(hit.path, ref localFiles), hit.path, 0, bytes.toSlice())
    Swag.check(bytes.toSlice() == pack.toSlice())
}

// Damaged compressed files are misses even when a block was received before the error.
#test
{
    let directory = CookDirectory.create("shared-compression-damaged")
    let nas = directory.file("nas")
    let local = directory.file("local")
    let key = bakerKey(14)
    let name = Cook.Cache.fileName(Baker, key)
    let path = Path.combine(nas, name)
    var payload: Array!{u8}
    payload.resize(Cook.SharedBlockBytes + 1024)
    let pack = uncompressedCookPack(key, payload.toSlice())
    var writer, reader: Cook.Cache
    writer.open({tiers: [{path: nas, access: .Write, shared: true, compression: .Lz4}]})
    reader.open({tiers: [{path: local}, {path: nas, access: .Read, shared: true}], sharedTimeout: PatientTimeout})
    writer.publish(Baker, key, pack.toSlice())
    writer.tiers[0].work.wait()
    let original = expect File.readAllBytes(path)

    for variant in 5
    {
        var damaged = original
        switch variant
        {
        case 0: Math.writeLittleEndian(damaged.toSlice(), 8, 255_u32)
        case 1: Math.writeLittleEndian(damaged.toSlice(), 12, Swag.U64.Max)
        case 2: damaged.resize(damaged.count - 1)
        case 3: damaged.add(0xB7_u8)
        case 4: damaged.resize(8)
        }
        discard expect File.writeAllBytes(path, damaged.toSlice())
        Swag.check(not reader.lookup(Baker, key).isHit())
        Swag.check(not File.exists(Path.combine(local, name)))
        Swag.check(reader.stats().cookMemoryReserved == 0)
    }

    discard expect File.writeAllBytes(path, original.toSlice())
    var limited: Cook.Cache
    limited.open({tiers: [{path: local}, {path: nas, access: .Read, shared: true}],
                  sharedTimeout: PatientTimeout, cookMemoryBudget: pack.count - 1})
    let remote = limited.lookup(Baker, key, null, allowEncodedShared: true)
    Swag.check(remote.isHit() and not limited.lookupUsesLocalFile(ref remote))
    Swag.check(limited.stats().cookMemoryPeak == 0)
    Swag.check(not File.exists(Path.combine(local, name)))
    let hit = reader.lookup(Baker, key)
    Swag.require(hit.tier == 1 and reader.lookupUsesLocalFile(ref hit))
    let restored = expect File.readAllBytes(hit.path)
    Swag.check(restored.toSlice() == pack.toSlice())
}

// A damaged or cut pack in the shared tier is a miss and is not copied; a read-only shared tier
// is never written.
#test
{
    let directory = CookDirectory.create("cookdamaged")
    let nas       = directory.file("nas")
    expect Directory.create(nas, true)

    let damagedKey = bakerKey(2)
    var damaged    = cookPack(Baker, damagedKey, testNoiseBytes(10_000, 2).toSlice())
    damaged[damaged.count - 100] ^= 0x40
    discard expect File.writeAllBytes(Path.combine(nas, Cook.Cache.fileName(Baker, damagedKey)), damaged.toSlice())

    let cutKey = bakerKey(3)
    let cut    = cookPack(Baker, cutKey, testNoiseBytes(10_000, 3).toSlice())
    discard expect File.writeAllBytes(Path.combine(nas, Cook.Cache.fileName(Baker, cutKey)), cut.toSlice()[0 until cut.count - 10])

    // A pack of another key under this name.
    let foreignKey = bakerKey(4)
    let foreign    = cookPack(Baker, bakerKey(5), "foreign")
    discard expect File.writeAllBytes(Path.combine(nas, Cook.Cache.fileName(Baker, foreignKey)), foreign.toSlice())

    let localPath = directory.file("local")
    let tiers: [2] Cook.Tier = [{path: localPath}, {path: nas, access: .Read, shared: true}]
    scope
    {
        var cache: Cook.Cache
        cache.open({tiers: tiers, sharedTimeout: PatientTimeout})
        Swag.require(not cache.lookup(Baker, damagedKey).isHit())
        Swag.require(not cache.lookup(Baker, cutKey).isHit())
        Swag.require(not cache.lookup(Baker, foreignKey).isHit())
        Swag.require(countCookFiles(directory.file("local"), Cook.Cache.PackExtension) == 0)

        let key = bakerKey(6)
        cache.publish(Baker, key, cookPack(Baker, key, "local only").toSlice())
        Swag.require(cache.lookup(Baker, key).tier == 0)
    }

    Swag.require(countCookFiles(nas, Cook.Cache.PackExtension) == 3)

    // A damaged local pack is a miss too.
    let localKey  = bakerKey(7)
    var localPack = cookPack(Baker, localKey, "x")
    localPack[10] ^= 1
    discard expect File.writeAllBytes(Path.combine(directory.file("local"), Cook.Cache.fileName(Baker, localKey)), localPack.toSlice())
    var cache: Cook.Cache
    cache.open({tiers: tiers, sharedTimeout: PatientTimeout})
    Swag.require(not cache.lookup(Baker, localKey).isHit())
    Swag.require(cache.stats().damaged == 1)
}

// Recomputing a shared miss repairs an existing corrupt payload under the same key.
#test
{
    let directory = CookDirectory.create("shared-repair")
    let nas = directory.file("nas")
    let key = bakerKey(9)
    let name = Cook.Cache.fileName(Baker, key)
    let path = Path.combine(nas, name)
    let pack = cookPack(Baker, key, testNoiseBytes(20_000, 9).toSlice())
    var damaged = pack
    damaged[damaged.count - 2] ^= 1
    expect Directory.create(nas, true)
    discard expect File.writeAllBytes(path, damaged.toSlice())

    var publisher, reader: Cook.Cache
    publisher.open({tiers: [{path: directory.file("a")}, {path: nas, shared: true}], sharedTimeout: PatientTimeout})
    reader.open({tiers: [{path: directory.file("b")}, {path: nas, access: .Read, shared: true}], sharedTimeout: PatientTimeout})
    Swag.require(not publisher.lookup(Baker, key).isHit())

    publisher.publish(Baker, key, pack.toSlice())
    publisher.tiers[1].work.wait()
    Swag.require(publisher.stats().sharedPublished == 1 and publisher.stats().sharedWriteFailures == 0)
    let hit = reader.lookup(Baker, key)
    Swag.require(hit.tier == 1 and reader.lookupUsesLocalFile(ref hit))
    let repaired = expect File.readAllBytes(hit.path)
    Swag.check(repaired.toSlice() == pack.toSlice())
    Swag.check(countCookFiles(nas, ".tmp") == 0)
}

// An unavailable share cannot turn a durable local result into a failed cook.
#test
{
    let directory = CookDirectory.create("shared-write-failure")
    let unavailable = directory.file("file-in-place-of-share")
    discard expect File.writeAllBytes(unavailable, "not a directory")
    let key = bakerKey(10)
    let pack = cookPack(Baker, key, "local result")
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory.file("a")}, {path: unavailable, shared: true}], sharedTimeout: PatientTimeout})
    cache.publish(Baker, key, pack.toSlice())
    cache.tiers[1].work.wait()

    let stats = cache.stats()
    Swag.check(stats.published == 1 and stats.sharedPublished == 0 and stats.sharedWriteFailures == 1)
    Swag.check(cache.lookup(Baker, key).tier == 0)

    cache.tiers[1].setOffline(PatientTimeout)
    cache.publish(Baker, key, pack.toSlice())
    Swag.check(cache.stats().sharedWriteSkipped == 1)
}

// Losing a mount can expose a writable directory underneath it. An established remote tier
// ignores files in that directory and rejects publications until a share is mounted there again.
#test
{
    let directory = CookDirectory.create("shared-unmounted")
    let exposed = directory.file("mount-point")
    let key = bakerKey(11)
    let readKey = bakerKey(12)
    let pack = cookPack(Baker, key, "local result")
    let unrelated = cookPack(Baker, readKey, "file under the mount")
    expect Directory.create(exposed, true)
    discard expect File.writeAllBytes(Path.combine(exposed, Cook.Cache.fileName(Baker, readKey)), unrelated.toSlice())

    var cache: Cook.Cache
    cache.open({tiers: [{path: directory.file("local")}, {path: exposed, shared: true}], sharedTimeout: PatientTimeout})
    cache.tiers[1].wasRemote = true
    Swag.check(not cache.lookup(Baker, readKey).isHit())
    cache.publish(Baker, key, pack.toSlice())
    cache.tiers[1].work.wait()
    let stats = cache.stats()
    Swag.check(stats.published == 1 and stats.sharedPublished == 0 and stats.sharedWriteFailures == 1)
    Swag.check(not File.exists(Path.combine(exposed, Cook.Cache.fileName(Baker, key))))
}

// Recovery may remove one interrupted upload while another publisher still owns its stage.
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = CookDirectory.create("shared-stages")
    let nas = directory.file("nas")
    let local = directory.file("local")
    let journal = Path.combine(local, Format.toString(".prism-shared-%", Hash.xxHash64(nas)))
    expect Directory.create(nas, true)
    expect Directory.create(journal, true)
    let path = Path.combine(nas, "result.swagpack")
    var orphan = File.stage(path)
    var active = File.stage(path)
    var unrelated = File.stage(path)
    for stage in [orphan.path.toString(), active.path.toString(), unrelated.path.toString()]
    {
        discard expect File.writeAllBytes(stage, "unfinished")
    }

    let orphanRecord = Path.combine(journal, Path.fileName(orphan.path) orelse "")
    let activeRecord = Path.combine(journal, Path.fileName(active.path) orelse "")
    discard expect File.writeAllBytes(orphanRecord, "")
    var lease = expect Cook.tryLockLocalWriter(activeRecord)
    Swag.require(lease.isOpen())
    let pending = Cook.cleanSharedStages(nas, journal, requireRemote: false)
    Swag.check(pending)
    Swag.check(not File.exists(orphan.path) and not File.exists(orphanRecord))
    Swag.check(File.exists(active.path) and File.exists(unrelated.path))

    lease.close()
    var cache: Cook.Cache
    cache.open({tiers: [{path: local}, {path: nas, shared: true}], sharedTimeout: PatientTimeout})
    cache.tiers[1].work.wait()
    Swag.check(not File.exists(active.path) and countCookFiles(journal, ".tmp") == 0)
    Swag.check(File.exists(unrelated.path))
}

// Publishers of one key at once, as two machines or threads cooking the same inputs, leave one
// valid file and no temporary one.
#test
{
    let directory = CookDirectory.create("cookconcurrent")
    let key       = bakerKey(8)
    let pack      = cookPack(Baker, key, testNoiseBytes(200_000, 8).toSlice())
    let localPath = directory.file("local")
    let nasPath   = directory.file("nas")
    let tiers: [2] Cook.Tier = [{path: localPath}, {path: nasPath, shared: true}]

    const Publishers = 8
    var caches: [Publishers] Cook.Cache
    for i in Publishers
    {
        caches[i].open({tiers: tiers, sharedTimeout: PatientTimeout})
    }

    var works: [Publishers] Work
    for i in Publishers
    {
        let cache = ref caches[i]
        let bytes = pack.toSlice()
        works[i].submit(func|cache, bytes, key|() { cache.publish(Baker, key, bytes) })
    }

    for i in Publishers
    {
        works[i].wait()
    }

    for i in Publishers
    {
        Swag.drop(ref caches[i], 1)
        Swag.init(ref caches[i], 1)
    }

    for tier in ["local", "nas"]
    {
        let path = directory.file(tier)
        Swag.require(countCookFiles(path, Cook.Cache.PackExtension) == 1)
        Swag.require(countCookFiles(path, ".tmp") == 0)
        let bytes = expect File.readAllBytes(Path.combine(path, Cook.Cache.fileName(Baker, key)))
        let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
        expect index.verify(bytes.toSlice())
    }
}

// A local tier keeps its budget by evicting the least recently used results; a shared tier is
// never evicted.
#test
{
    let directory = CookDirectory.create("cookevict")
    var keys:  [5] Cook.Key
    var packs: Array!{Array!{u8}}
    for i in 5
    {
        keys[i] = bakerKey(100 + i)
        packs.add(cookPack(Baker, keys[i], testNoiseBytes(1000, cast(u32, i)).toSlice()))
    }

    let size      = packs[0].count
    let localPath = directory.file("local")
    let nasPath   = directory.file("nas")
    let tiers: [2] Cook.Tier = [{path: localPath}, {path: nasPath, shared: true}]
    let budget = size * 7 / 2
    var cache, reader: Cook.Cache
    cache.open({tiers: tiers, sharedTimeout: PatientTimeout, localBudget: budget})
    reader.open({tiers: [{path: localPath}], localBudget: budget})
    for i in 3
    {
        cache.publish(Baker, keys[i], packs[i].toSlice())
        waitForFileClock()
    }

    // Another cache reads the first result without writing its timestamp. That read still
    // makes the second result the least recently used for the writer.
    let firstPath = Path.combine(localPath, Cook.Cache.fileName(Baker, keys[0]))
    let before    = expect File.info(firstPath)
    Swag.require(reader.lookup(Baker, keys[0], null, coalesceTouch: true).tier == 0)
    let after = expect File.info(firstPath)
    Swag.require(before.lastWriteTime == after.lastWriteTime)
    waitForFileClock()
    cache.publish(Baker, keys[3], packs[3].toSlice())
    let entries = expect cache.entries(0)
    Swag.require(entries.count == 3)
    Swag.require(cache.stats().evicted == 1)
    for entry in entries
    {
        Swag.require(entry.key != keys[1] and entry.cooker == "baker" and entry.size == size)
    }

    // The shared tier is written in the background: a result may still be on its way.
    Threading.waitUntil("the shared tier holds the four results", func|path = ref nasPath|()->bool
    {
        return countCookFiles(deref path, Cook.Cache.PackExtension) == 4
    })

    let missing = cache.lookup(Baker, keys[1])
    let state   = cache.stats()
    Swag.require(missing.tier == 1, Format.toString("tier % timeouts % damaged % published % evicted % shared files % local files %", missing.tier, state.sharedTimeouts, state.damaged, state.sharedPublished, state.evicted, countCookFiles(directory.file("nas"), Cook.Cache.PackExtension), countCookFiles(localPath, Cook.Cache.PackExtension)))
    cache.evict()

}

// An oversized new revision leaves the old pack available. A succeeding
// revision can use the space of the older result without exceeding the budget.
#test
{
    let directory = CookDirectory.create("limited-revisions")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    let oldKey   = bakerKey(80)
    let newKey   = bakerKey(81)
    let hugeKey  = bakerKey(82)
    let old      = cookPack(Baker, oldKey, testNoiseBytes(20_000, 80).toSlice())
    let changed  = cookPack(Baker, newKey, testNoiseBytes(20_000, 81).toSlice())
    let huge     = cookPack(Baker, hugeKey, testNoiseBytes(80_000, 82).toSlice())
    let limit    = Math.max(old.count, changed.count)
    var cache: Cook.Cache
    cache.open({tiers: tiers, localBudget: limit})
    Swag.require(cache.putLocal(Cook.Cache.fileName(Baker, oldKey), old.toSlice()) == .Committed)
    Swag.require(cache.putLocal(Cook.Cache.fileName(Baker, hugeKey), huge.toSlice()) == .CacheFull)
    Swag.require(cache.lookup(Baker, oldKey).isHit() and not cache.lookup(Baker, hugeKey).isHit())
    Swag.require(cache.putLocal(Cook.Cache.fileName(Baker, newKey), changed.toSlice()) == .Committed)
    let entries = expect cache.entries(0)
    Swag.require(entries.count == 1 and entries[0].key == newKey and entries[0].size <= limit)
    let stats = cache.stats()
    Swag.require(stats.evicted == 1 and stats.localCacheFull == 1 and stats.localWriteFailures == 1)
    Swag.require(countCookFiles(directory.path.toString(), ".tmp") == 0)
}

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    private func mkfifo(path: const cstring, mode: u32)->s32

    // A real worker blocks opening a FIFO in place of a shared pack. While it is still
    // pending the cache can read a different local pack, then retry after the share recovers.
    #test
    {
        if Swag.jit()
        {
            return
        }

        let directory = CookDirectory.create("cookshared-stall")
        let local = directory.file("local")
        let share = directory.file("nas")
        expect Directory.create(share)
        let stalledKey = bakerKey(80)
        let stalledName = Cook.Cache.fileName(Baker, stalledKey)
        let stalledPath = Path.combine(share, stalledName)
        Swag.require(mkfifo(stalledPath.storage(), 0x180) == 0)

        let keptKey = bakerKey(81)
        let kept = cookPack(Baker, keptKey, "local before timeout")
        let retry = cookPack(Baker, stalledKey, "shared after timeout")
        var cache: Cook.Cache
        cache.open({tiers: [{path: local}, {path: share, access: .Read, shared: true}],
                    sharedTimeout: 800, sharedRetry: 40})
        Swag.require(cache.putLocal(Cook.Cache.fileName(Baker, keptKey), kept.toSlice()) == .Committed)
        let tier = cache.tiers[1]
        var finished: Swag.AtomicFlag
        var waiting: Threading.Thread
        expect waiting.init(func|cache = ref cache, stalledKey, ref finished|(_: *const Threading.Thread)
        {
            Swag.require(not cache.lookup(Baker, stalledKey).isHit())
            finished.raise()
        })

        expect waiting.start()
        Threading.waitUntil("the stalled shared lookup is in flight", func|tier|()->bool
        {
            Sync.scopedLock(ref tier.mutex)
            return tier.readerRunning and tier.readerJobs.isEmpty()
        })

        let keptHit = cache.lookup(Baker, keptKey)
        Swag.require(keptHit.tier == 0 and not finished.isRaised(), "a shared lookup blocked an unrelated local hit")
        waiting.wait()
        tier.readerWork.wait()
        Swag.require(cache.stats().sharedTimeouts == 1 and cache.stats().cookMemoryReserved == 0)
        Swag.require(not File.exists(Path.combine(local, stalledName)))
        Swag.require(countCookFiles(local, ".tmp") == 0)
        let preserved = expect File.readAllBytes(keptHit.path)
        Swag.require(preserved.toSlice() == kept.toSlice())

        expect File.delete(stalledPath)
        discard expect File.writeAllBytes(stalledPath, retry.toSlice())
        Threading.waitUntil("the recovered shared tier can be retried", func|tier|()->bool => not tier.isOffline())
        let repaired = cache.lookup(Baker, stalledKey)
        Swag.require(repaired.tier == 1 and cache.lookupUsesLocalFile(ref repaired))
        let installed = expect File.readAllBytes(repaired.path)
        Swag.require(installed.toSlice() == retry.toSlice() and countCookFiles(local, ".tmp") == 0)
    }

    // A renderer discarding its last lookup must free the decode slot without
    // declaring the whole shared tier offline for unrelated readers.
    #test
    {
        if Swag.jit() or not Swag.workerCount()
        {
            reportSkippedCase()
            return
        }

        let directory = CookDirectory.create("cookshared-cancel")
        let local = directory.file("local")
        let share = directory.file("nas")
        expect Directory.create(share)
        var cache: Cook.Cache
        cache.open({tiers: [{path: local}, {path: share, access: .Read, shared: true}],
                    sharedTimeout: 1200, sharedRetry: 60000})

        let recipe = Cook.Recipe.create(Baker)
        let key = expect cache.keyOf(recipe)
        let name = Cook.Cache.fileName(Baker, key)
        let path = Path.combine(share, name)
        Swag.require(mkfifo(path.storage(), 0x180) == 0)

        let localKey = bakerKey(183)
        let localPack = cookPack(Baker, localKey, "unrelated visible asset")
        Swag.require(cache.putLocal(Cook.Cache.fileName(Baker, localKey), localPack.toSlice()) == .Committed)
        var source: Streaming.MemorySource
        var loader = Streaming.Loader.create()
        let request = cache.requestLookup(ref loader, ref source, recipe, 1)
        let tier = cache.tiers[1]
        Threading.waitUntil("the cancellable shared lookup is in flight", func|tier|()->bool
        {
            Sync.scopedLock(ref tier.mutex)
            return tier.readerRunning and tier.readerJobs.isEmpty()
        })

        Swag.require(cache.lookup(Baker, localKey).tier == 0 and not loader.isIdle())
        var watch: Time.Stopwatch
        watch.start()
        loader.release(request)
        Threading.waitUntil("the cancelled lookup releases its decode slot", func|loader = ref loader|()->bool => loader.isIdle())
        tier.readerWork.wait()
        let stats = cache.stats()
        Console.printf("cancelled shared lookup: % ms, % inactivity timeouts\n", watch.elapsedMilliseconds(), stats.sharedTimeouts)
        Swag.require(stats.sharedTimeouts == 0, "cancellation must end the wait before the inactivity timeout")
        Swag.require(not tier.isOffline() and stats.cookMemoryReserved == 0)
        Swag.require(not File.exists(Path.combine(local, name)))

        expect File.delete(path)
        let recovered = cookPack(Baker, key, "shared after cancellation")
        discard expect File.writeAllBytes(path, recovered.toSlice())
        let retry = cache.requestLookup(ref loader, ref source, recipe, 1)
        loader.waitFor(retry)
        Swag.require(loader.state(retry) == .Ready)
        let installed = expect Cook.Lookup.decode(loader.data(retry))
        Swag.require(installed.tier == 1 and (expect File.readAllBytes(installed.path)).toSlice() == recovered.toSlice())
        loader.release(retry)
    }

}

// Closing the shared tier completes outstanding submissions with a failed read
// and keeps caller-owned storage valid until the loader has collected them.
#test
{
    let directory = CookDirectory.create("cook-close-range")
    let nas = directory.file("nas")
    let path = Path.combine(nas, "resource")
    expect Directory.create(nas)
    writeCookText(path, "result")
    var cache: Cook.Cache
    cache.open({tiers: [{path: nas, shared: true, access: .Read}]})
    let source: Streaming.ISource = cache.tiers[0]
    cache.beginSharedClose()

    var loader = Streaming.Loader.create()
    let request = loader.request({source, resource: path, size: 6})
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Failed)
    loader.release(request)
}
