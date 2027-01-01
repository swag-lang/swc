#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

private struct PreviewReservation
{
    file:     String
    bytes:    u64
    work:     u64
    retired:  bool
    inMemory: bool
}

private struct CachedTar
{
    version: File.Version
    bytes:   Array!{u8}
    archive: Zip
    storage: u64
}

// Shares temporary storage and decoding work among all archive previews in one window.
// A child keeps its storage reservation for as long as a live viewer or history can open it.
#[Swag.NoCopy]
struct PreviewPool
{
    private
    {
        mutex:         Swag.Mutex
        reservations:  Array!{PreviewReservation}
        memoryFiles:   Array!{File.MemoryFile}
        tar:           CachedTar
        tarGeneration: u64
        listingWork:   u64
    }
}

impl PreviewPool
{
    const FileLimit     = 32_u64
    func storageLimit()->u64 => PreviewBudget.byteLimit()
    func workLimit()->u64 => Math.max(Hardware.memoryShare(1024 * 1024 * 1024_u64), Zip.gzipWorkLimit(), Zip.zstdTarWorkLimit())
    func tarCacheLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)

    mtd reserve(file: string, bytes, work: u64) fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        discard try .reserveLocked(file, bytes, work)
    }

    private mtd reservedStorage()->u64
    {
        var result: #returntype = 0_u64
        for ref reservation in .reservations
        {
            result += reservation.bytes
        }

        return result
    }

    private mtd reservedWork()->u64
    {
        var result = .listingWork
        for ref reservation in .reservations
        {
            result += reservation.work
        }

        return result
    }

    private mtd reserveLocked(file: string, bytes, work: u64, requireTar = false)->bool fail
    {
        for index in reversed(.reservations.count) where .reservations[index].retired
        {
            .deleteReservation(index)
        }

        for ref reservation in .reservations where reservation.file == file
        {
            fail Errors.BadParameterError{}
        }

        let available = .storageLimit() - .reservedStorage()
        if .reservations.count == FileLimit or bytes > available
        {
            fail PreviewLimit.SharedStorage
        }

        if work > .workLimit() - .reservedWork()
        {
            fail PreviewLimit.SharedWork
        }

        if .tar.storage > available - bytes
        {
            if requireTar
            {
                return false
            }

            .tar = {}
        }

        .reservations.add({file: String.from(file), bytes: bytes, work: work})
        return true
    }

    // Archive listings reserve decode work and remember when the cache was last cleared.
    mtd reserveListingWork(work: u64)->u64 fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        if work > .workLimit() - .reservedWork()
        {
            fail PreviewLimit.SharedWork
        }

        .listingWork += work
        return .tarGeneration
    }

    mtd releaseListingWork(work: u64)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .listingWork -= work
    }

    mtd loadTarListing(version: File.Version, result: *Zip)->bool
        where result.entries keeps me
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .tar.version.sameVersion(version)
        {
            return false
        }

        deref result = .tar.archive
        return true
    }

    // Retains one small, validated TAR and its index. Child reservations can evict it.
    mtd storeTar(generation: u64, version: File.Version, bytes: *Array!{u8}, archive: *const Zip)
    {
        if not version.sameFile(version) or bytes.capacity > .tarCacheLimit() or Swag.isCancelled()
        {
            return
        }

        var storage = bytes.capacity + archive.entries.capacity * #sizeof(ZipEntry)
        for ref entry in archive.entries
        {
            storage += entry.path.capacity + entry.tarLinkTarget.capacity
        }

        .mutex.lock()
        defer .mutex.unlock()
        if generation == .tarGeneration and
           not Swag.isCancelled() and
           storage <= .tarCacheLimit() and
           storage <= .storageLimit() - .reservedStorage()
        {
            .tar = {version, bytes: #move deref bytes, archive: deref archive, storage}
        }
    }

    // Reserves the output and copies a member while its decoded TAR remains in the pool.
    mtd reserveTarMember(file: string, current: File.Version, entry: *const ZipEntry, result: *Array!{u8})->bool fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .tar.version.sameVersion(current) or not current.sameVersion(entry.sourceVersion)
        {
            return false
        }

        let size = entry.uncompressedSize
        let at   = entry.dataOffset
        if at > .tar.bytes.count or size > .tar.bytes.count - at
        {
            fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
        }

        if not try .reserveLocked(file, size, size * 2, requireTar: true)
        {
            return false
        }

        result.add(.tar.bytes.toSlice()[at until at + size])
        return true
    }

    mtd clearTar()
    {
        releaseModelScene()
        .mutex.lock()
        defer .mutex.unlock()
        .tarGeneration += 1
        .tar = {}
    }

    mtd finish(file: string, written, needsCleanup: bool)
        where ends .memoryFiles
        where ends .reservations
    {
        .mutex.lock()
        defer .mutex.unlock()
        for ref reservation, index in .reservations where reservation.file == file
        {
            reservation.work = 0
            if needsCleanup
            {
                .deleteReservation(index)
            }
            else if not written
            {
                .reservations.removeAtOrdered(index)
            }

            return
        }
    }

    mtd remove(file: string)
        where ends .memoryFiles
        where ends .reservations
    {
        if not file.count
        {
            return
        }

        .mutex.lock()
        defer .mutex.unlock()
        for ref reservation, index in .reservations where reservation.file == file
        {
            .deleteReservation(index)
            return
        }
    }

    // Replaces the worker's reservation key with the process-local filename it published.
    // The file holds `bytes` bytes, which a converted member only bounds when it is reserved.
    mtd publishMemory(key: string, file: #move File.MemoryFile, bytes: u64)->String fail
        where ends .memoryFiles
    {
        .mutex.lock()
        defer .mutex.unlock()
        for ref reservation in .reservations where reservation.file == key
        {
            let path = String.from(file.path())
            reservation.file     = path
            reservation.bytes    = bytes
            reservation.inMemory = true
            reservation.work     = 0
            .memoryFiles.add(#move file)
            return path
        }

        fail Errors.BadParameterError{}
    }

    private mtd deleteReservation(index: u64)
    {
        let reservation = ref .reservations[index]
        if reservation.inMemory
        {
            for ref file, i in .memoryFiles where file.path() == reservation.file
            {
                .memoryFiles.removeAtOrdered(i)
                break
            }

            .reservations.removeAtOrdered(index)
            return
        }

        catch File.delete(reservation.file) as err
        {
            if not (err is Errors.FileNotFoundError)
            {
                reservation.retired = true
                return
            }
        }

        .reservations.removeAtOrdered(index)
    }

    mtd opDrop()
    {
        // All child workers have exited when the owning window releases its storage.
        releaseModelScene()
        for ref reservation in .reservations where not reservation.inMemory
        {
            discard catch File.delete(reservation.file)
        }
    }
}
