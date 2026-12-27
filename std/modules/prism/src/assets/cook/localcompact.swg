#global internal
#global namespace Cook

using Core, Swag

private const MiB = 1024 * 1024_u64
private const CompactStagingFloor = 16 * MiB
private const PromotionHeadroom = 32 * MiB
private const SharedCopyLifetimeMs = 5 * 60 * 1000_u64
private const SharedConfirmationLimit = 4096

internal impl Cache
{
    // Called with both directory writer locks and the pack's conversion lease held.
    mtd compactLocal(tier: *CacheTier, file: File.FileInfo)->u64
    {
        let name = Path.fileName(file.fullName) orelse ""
        let target = Path.combine(tier.path, compactPackName(name))
        if File.exists(target)
        {
            return 0
        }

        let volume = catch Directory.volumeSpace(tier.path) { return 0 }
        let floor = Math.min(CompactStagingFloor, .options.localFreeSpaceReserve)
        let available = volume.available - Math.min(volume.available, floor)
        let size = .convertLocal(file.fullName, target, true, available)
        if not size
        {
            return 0
        }

        let saved = file.size - size
        Sync.scopedLock(ref .mutex)
        .counters.compacted += 1
        .counters.compactedBytes += saved
        return saved
    }

    mtd requestLocalPromotion(tier: *CacheTier, target, source: string)
    {
        Sync.scopedLock(ref .mutex)
        if not .promotion.tier
        {
            .promotion = {tier, target: String.from(target), source: String.from(source)}
        }
    }

    mtd serviceLocalPromotion()
    {
        var request: LocalPromotion
        scope
        {
            Sync.scopedLock(ref .mutex)
            request = #move .promotion
        }

        if let tier = request.tier
        {
            discard .promoteLocal(tier, request.target, request.source)
        }
    }

    // Only the recheck and commit hold the directory writer locks. An idle
    // compact pack can be large enough for re-encoding to take seconds.
    mtd promoteLocal(tier: *CacheTier, target, source: string)->bool
    {
        let local = unwrap tier.local
        let promotion = catch tryLockLocalWriter(Path.combine(tier.path, ".prism-promotion.lock")) { return false }
        if not promotion.isOpen()
        {
            return false
        }

        if File.exists(target)
        {
            return true
        }

        let info = catch File.info(source) { return false }
        var stage = File.stage(target)
        var size: u64
        scope
        {
            var probe = catch lockPackConversion(source) { return false }
            if not probe.isOpen()
            {
                return false
            }
            probe.close()

            let reader = catch PackLease.pin(source) { return false }
            if not reader.slot
            {
                return false
            }

            var room: u64
            scope
            {
                Sync.scopedLock(ref local.writer)
                let writer = catch local.lockWriter(tier.path) { return false }
                discard writer
                room = .promotionRoom(tier, info.size)
            }
            size = .stageLocal(source, ref stage, false, room)
        }
        if not size
        {
            return false
        }

        Sync.scopedLock(ref local.writer)
        let writer = catch local.lockWriter(tier.path) { return false }
        discard writer
        if File.exists(target)
        {
            return true
        }

        let lease = catch lockPackConversion(source) { return false }
        if not lease.isOpen()
        {
            return false
        }
        let current = catch File.info(source) { return false }
        if current.size != info.size or current.identity != info.identity or
           size > .promotionRoom(tier, info.size, size) or not .commitConversion(ref stage, source, target)
        {
            return false
        }

        local.used = local.used - Math.min(local.used, info.size) + size
        local.forgetHit(Path.fileName(source) orelse "")
        Sync.scopedLock(ref .mutex)
        .counters.promoted += 1
        return true
    }

    private mtd promotionRoom(tier: *CacheTier, sourceBytes: u64, staged = 0_u64)->u64
    {
        let local = unwrap tier.local
        let volume = catch Directory.volumeSpace(tier.path) { return 0 }
        let reserve = .options.localFreeSpaceReserve
        let free = volume.available - Math.min(volume.available, reserve)
        if free <= PromotionHeadroom
        {
            return 0
        }

        let otherBytes = local.used - Math.min(local.used, sourceBytes)
        let budget = .options.localBudget
        let ceiling = budget ? budget - budget / 10 : Swag.U64.Max
        let room = ceiling - Math.min(ceiling, otherBytes)
        return Math.min(room, Cook.addWorkingBytes(free - PromotionHeadroom, staged, 1))
    }

    private mtd convertLocal(source, target: string, compact: bool, maxBytes: u64)->u64
    {
        var stage = File.stage(target)
        let size = .stageLocal(source, ref stage, compact, maxBytes)
        return size and .commitConversion(ref stage, source, target) ? size : 0
    }

    private mtd stageLocal(source: string, stage: *File.StagedFile, compact: bool, maxBytes: u64)->u64
    {
        if maxBytes < Streaming.Pack.Alignment
        {
            return 0
        }
        let indexSize = catch Streaming.Pack.localRewriteIndexSize(source) { return 0 }
        // Parsed tables, names and the encoded prefix coexist with the codec scratch.
        let memory = .reserveCookMemory(Cook.addWorkingBytes(4 * MiB, indexSize, 8))
        if not memory.hasValue()
        {
            return 0
        }

        let closing = ref .maintenanceClosing
        let cancelled = func|closing|()->bool => closing.isRaised()
        return catch Streaming.Pack.rewriteLocalPack(source, stage.path, compact, maxBytes, indexSize, cancelled) orelse 0
    }

    private mtd commitConversion(stage: *File.StagedFile, source, target: string)->bool
    {
        if .maintenanceClosing.isRaised()
        {
            return false
        }
        catch stage.commit(replace: false) { return false }
        Streaming.retireCookFile(source)
        catch File.delete(source)
        {
            catch File.delete(target)
            return false
        }
        return true
    }

    mtd confirmedSharedCopy(name: string)->bool
    {
        let now = monotonicMilliseconds()
        for tier in .tiers where tier.shared and tier.access != .Write
        {
            Sync.scopedLock(ref tier.mutex)
            if not tier.closeAt and tier.offlineUntil <= now
            {
                if let hit = tier.sharedCopies.tryFind(String.from(name)) where hit.value > now
                {
                    return true
                }
            }
        }
        return false
    }
}

internal impl CacheTier
{
    mtd confirmSharedCopy(name: string)
    {
        if not .rememberShared or .access == .Write or not Utf8.endsWith(name, Cache.PackExtension)
        {
            return
        }

        Sync.scopedLock(ref .mutex)
        if .sharedCopies.count >= SharedConfirmationLimit
        {
            .sharedCopies.clear()
        }
        let item = .sharedCopies.findOrAdd(String.from(name))
        item.value = monotonicMilliseconds() + SharedCopyLifetimeMs
    }
}
