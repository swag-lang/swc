#global internal
#global namespace Cook

using Core, Swag

private const CompactSuffix = ".compact.swagpack"
private const PackLeaseDirectory = ".prism-pack-leases"

func isCompactPack(name: string)->bool => Utf8.endsWith(name, CompactSuffix)

func compactPackName(name: string)->String
    => String.join(name[until name.count - Cache.PackExtension.count], CompactSuffix)

func standardPackName(name: string)->String
    => isCompactPack(name) ? String.join(name[until name.count - CompactSuffix.count], Cache.PackExtension) : String.from(name)

// A background promotion can win between lookup and opening the compact pack.
func promotedPackPath(path: string)->String
{
    if isCompactPack(path)
    {
        let standard = Path.combine(Path.directoryName(path), standardPackName(Path.fileName(path) orelse ""))
        if File.exists(standard)
        {
            return standard
        }
    }
    return {}
}

func enablePackLeases(directory: string) fail
{
    try Directory.create(Path.combine(directory, PackLeaseDirectory), true)
}

private func leasePath(pack: string)->String
{
    let name = Path.fileName(pack) orelse ""
    let directory = Path.combine(Path.directoryName(pack), PackLeaseDirectory)
    return Path.combine(directory, standardPackName(name))
}

// Both representations of a key share one lease. Other packs remain eligible
// for eviction no matter how many readers this process holds.
private struct PackLeaseSlot
{
    path: String
    file: File.FileStream
    readers: u64
}

private var packLeasesMutex: Mutex
private var packLeases: HashTable!{String, *PackLeaseSlot}

#[Swag.NoCopy]
struct PackLease
{
    slot: maybe *PackLeaseSlot
}

impl PackLease
{
    func pin(path: string)->PackLease fail
    {
        let name = leasePath(path)
        Sync.scopedLock(ref packLeasesMutex)
        if let found = packLeases.tryFind(name)
        {
            found.value.readers += 1
            return {slot: found.value}
        }

        let guard = try openPackLeaseGuard(name)
        if not guard.isOpen()
        {
            return {}
        }

        var file = try tryLockLocalReader(name)
        if not file.isOpen()
        {
            return {}
        }

        let slot = Memory.new!{PackLeaseSlot}()
        slot.path = name
        slot.file = #move file
        slot.readers = 1
        packLeases.add(name, slot)
        return {slot: slot}
    }

    mtd opDrop()
    {
        if let slot = .slot
        {
            Sync.scopedLock(ref packLeasesMutex)
            slot.readers -= 1
            if not slot.readers
            {
                packLeases.remove(slot.path)
                Memory.delete(slot)
            }
        }
    }
}

func lockPackConversion(path: string)->File.FileStream fail
{
    let name = leasePath(path)
    let guard = try openPackLeaseGuard(name)
    if not guard.isOpen()
    {
        return {}
    }
    return try tryLockLocalWriter(name)
}

private func openPackLeaseGuard(name: string)->File.FileStream fail
    => try tryLockLocalReader(Path.combine(Path.directoryName(name), ".guard"))

// A reader cannot open a new lease inode while the guard is held exclusively.
// Leave busy leases for a later eviction.
func retirePackLease(path: string)
{
    let name = leasePath(path)
    let guard = catch tryLockLocalWriter(Path.combine(Path.directoryName(name), ".guard")) orelse File.FileStream{}
    if not guard.isOpen() or not File.exists(name)
    {
        return
    }

    let standard = Path.combine(Path.directoryName(path), standardPackName(Path.fileName(path) orelse ""))
    let compact  = Path.combine(Path.directoryName(path), compactPackName(Path.fileName(standard) orelse ""))
    if File.exists(standard) or File.exists(compact)
    {
        return
    }

    var lease = catch tryLockLocalWriter(name) orelse File.FileStream{}
    if lease.isOpen()
    {
        lease.close()
        catch File.delete(name)
    }
}

func packLeasesEnabled(directory: string)->bool
    => Directory.exists(Path.combine(directory, PackLeaseDirectory))

func hasPackLeases(path: string)->bool
    => packLeasesEnabled(Path.directoryName(path) orelse "")
