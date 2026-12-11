#global if #os == Swag.TargetOs.Linux

namespace __LinuxRT
{
    struct DirectoryEntry
    {
        inode:        u64
        offset:       s64
        recordLength: u16
        kind:         u8
        name:         [256] u8
    }

    const OpenDirectory       = 0x10000_s32
    const CloseOnExec         = 0x80000_s32
    const LockExclusive       = 2_s32
    const MapPrivateAnonymous = 0x22_s32
    const MapShared           = 1_s32
    const ProtectReadWrite    = 3_s32
    const DiscardPages        = 4_s32

    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        func getpid()->s32
        func open(path: [*] const u8, flags: s32, args: ...)->s32
        func openat(directory: s32, path: [*] const u8, flags: s32, args: ...)->s32
        func close(descriptor: s32)->s32
        func flock(descriptor: s32, operation: s32)->s32
        func opendir(path: [*] const u8)->maybe *void
        func closedir(directory: *void)->s32
        func dirfd(directory: *void)->s32
        func readdir(directory: *void)->maybe *DirectoryEntry
        func readlinkat(directory: s32, path: [*] const u8, buffer: [*] u8, capacity: u64)->s64
        func memfd_create(name: [*] const u8, flags: u32)->s32
        func ftruncate(descriptor: s32, length: s64)->s32
        func lseek(descriptor: s32, offset: s64, origin: s32)->s64
        func mmap(address: maybe *void, length: u64, protection: s32, flags: s32, descriptor: s32, offset: s64)->maybe *void
        func mprotect(address: maybe *void, length: u64, protection: s32)->s32
        func madvise(address: maybe *void, length: u64, advice: s32)->s32
        func munmap(address: maybe *void, length: u64)->s32
    }
}

// Anonymous memfds provide one process-lifetime anchor without a persistent /dev/shm name.
// All artifacts discover the retained descriptor through procfs. Independent opens of the
// process directory share its inode lock, serializing first publication across threads and
// independently loaded runtimes. CLOEXEC prevents the anchor crossing an exec boundary.
#[Swag.Safety(.ValueBorrow, false)]
func __hostProcessStorage(key: u32, size: u32)->maybe *void
{
    using __LinuxRT
    if size == 0
    {
        return null
    }

    let lock = open("/proc/self".buffer, OpenDirectory | CloseOnExec)
    if lock < 0
    {
        return null
    }

    defer discard close(lock)
    while flock(lock, LockExclusive) != 0
    {
        if deref __errno_location() != Interrupted
        {
            return null
        }
    }

    const Prefix = "Swag.Rt."
    const Digits = "0123456789abcdef"
    var name: [26] u8
    Swag.memcpy(ref name[0], Prefix.buffer, Prefix.count)
    let processId = cast(u32, getpid())
    for index in 8_u32
    {
        name[8 + index]  = Digits[(processId >> (28 - index * 4)) & 15]
        name[17 + index] = Digits[(key >> (28 - index * 4)) & 15]
    }

    name[16] = 46     // '.'; a forked process must not join its parent's registry.

    const LinkPrefix = "/memfd:"
    const LinkSuffix = " (deleted)"
    var wanted: [48] u8
    Swag.memcpy(ref wanted[0], LinkPrefix.buffer, LinkPrefix.count)
    Swag.memcpy(ref wanted[LinkPrefix.count], ref name[0], 25)
    Swag.memcpy(ref wanted[LinkPrefix.count + 25], LinkSuffix.buffer, LinkSuffix.count)
    const WantedLength = LinkPrefix.count + 25 + LinkSuffix.count

    let directory = opendir("/proc/self/fd".buffer)
    if not directory
    {
        return null
    }

    defer discard closedir(unwrap directory)
    let directoryId = dirfd(directory)
    for
    {
        let entry = readdir(directory)
        if not entry
        {
            break
        }

        var target: [64] u8
        let length = readlinkat(directoryId, ref entry.name[0], ref target[0], target.count)
        if length != cast(s64, WantedLength) or Swag.memcmp(ref target[0], ref wanted[0], WantedLength) != 0
        {
            continue
        }

        let descriptor = openat(directoryId, ref entry.name[0], 2 | CloseOnExec)
        if descriptor < 0
        {
            return null
        }

        defer discard close(descriptor)
        if lseek(descriptor, 0, 2) != cast(s64, size)
        {
            return null
        }

        let view = mmap(null, size, ProtectReadWrite, MapShared, descriptor, 0)
        return cast(s64, view) == -1 ? null : view
    }

    let descriptor = memfd_create(ref name[0], 1)
    if descriptor < 0
    {
        return null
    }

    if ftruncate(descriptor, cast(s64, size)) != 0
    {
        discard close(descriptor)
        return null
    }

    let view = mmap(null, size, ProtectReadWrite, MapShared, descriptor, 0)
    if cast(s64, view) == -1
    {
        discard close(descriptor)
        return null
    }

    // Keep the descriptor discoverable until process exit; the kernel owns crash cleanup.
    return view
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostProcessSingleton(key: u32, candidate: *void)->*void
{
    let view = __hostProcessStorage(key, 8)
    if not view
    {
        return candidate
    }

    let previous = Swag.atomicCompareExchange(cast(*u64, view), 0, cast(u64, candidate))
    return previous == 0 ? candidate : cast(*void, previous)
}

// The record of one reservation, at the start of its hidden metadata page. Records form a treap
// ordered by address: a lookup, an insertion and a removal visit O(log N) records whatever the
// order in which reservations come and go, and the nodes need no memory beyond the page each
// reservation already has.
private struct LinuxPageReservation
{
    left:               maybe *LinuxPageReservation
    right:              maybe *LinuxPageReservation
    size:               u64
    priority:           u64
    firstPageCommitted: bool
}

private struct LinuxPageRegistry
{
    lock:      maybe *void
    root:      maybe *LinuxPageReservation
    processId: s32
}

// The key names the registry layout. Key 4 named a list of records with another layout: a runtime
// built before the treap keeps its own registry instead of misreading this one.
private const LinuxPageRegistryKey = 7_u32
private var linuxPageRegistryCache: u64

#[Swag.Safety(.ValueBorrow, false)]
private func __linuxPageRegistry()->maybe *LinuxPageRegistry
{
    let processId = __LinuxRT.getpid()
    let known     = Swag.atomicLoad(ref linuxPageRegistryCache)
    if known and cast(*LinuxPageRegistry, known).processId == processId
    {
        return cast(*LinuxPageRegistry, known)
    }

    let registry = __hostProcessStorage(LinuxPageRegistryKey, #sizeof(LinuxPageRegistry))
    if not registry
    {
        return null
    }

    cast(*LinuxPageRegistry, registry).processId = processId
    let previous = Swag.atomicCompareExchange(ref linuxPageRegistryCache, known, cast(u64, registry))
    if previous != known
    {
        discard __LinuxRT.munmap(registry, #sizeof(LinuxPageRegistry))
        return cast(*LinuxPageRegistry, previous)
    }

    // A forked child has its own process-storage anchor. The inherited mapping still belongs to
    // the parent's reservation list and must not receive the child's private mapping addresses.
    if known
    {
        discard __LinuxRT.munmap(cast(*void, known), #sizeof(LinuxPageRegistry))
    }

    return cast(*LinuxPageRegistry, registry)
}

// One hidden metadata page precedes each reservation. The registry retains allocation identity
// when Linux splits or merges VMAs, so an electric allocation never probes an inaccessible page.
#[Swag.Safety(.ValueBorrow, false)]
func __hostPageReserve(size: u64)->maybe [*] u8
{
    using __LinuxRT
    if size == 0 or
       size % AllocatorHostCommitGranularity != 0 or
       size > Swag.U64.Max - AllocatorHostCommitGranularity
    {
        return null
    }

    let registry = __linuxPageRegistry()
    if not registry
    {
        return null
    }

    let total   = size + AllocatorHostCommitGranularity
    let mapping = mmap(null, total, 0, MapPrivateAnonymous, -1, 0)
    if cast(s64, mapping) == -1
    {
        return null
    }

    if mprotect(mapping, AllocatorHostCommitGranularity, ProtectReadWrite) != 0
    {
        discard munmap(mapping, total)
        return null
    }

    let record = cast(*LinuxPageReservation, unwrap mapping)
    record.size     = size
    record.priority = __linuxReservationPriority(cast(u64, record))
    __linuxLockProcessWide(ref registry.lock)
    __linuxInsertReservation(ref registry.root, record)
    __linuxUnlockProcessWide(ref registry.lock)
    return cast([*] u8, cast(u64, mapping) + AllocatorHostCommitGranularity)
}

#[Swag.Safety(.ValueBorrow, false)]
private func __linuxSetPageCommitted(address: maybe *void, size: u64, committed: bool)
{
    let registry = __linuxPageRegistry()
    if not registry
    {
        return
    }

    if size < AllocatorHostCommitGranularity or cast(u64, address) < AllocatorHostCommitGranularity
    {
        return
    }

    __linuxLockProcessWide(ref registry.lock)
    defer __linuxUnlockProcessWide(ref (unwrap registry).lock)
    let link   = __linuxFindReservation(ref registry.root, cast(u64, address) - AllocatorHostCommitGranularity)
    let record = deref link
    if record
    {
        record.firstPageCommitted = committed
    }
}

func __hostPageCommit(address: maybe *void, size: u64)->bool
{
    if __LinuxRT.mprotect(address, size, __LinuxRT.ProtectReadWrite) != 0
    {
        return false
    }

    __linuxSetPageCommitted(address, size, true)
    return true
}

func __hostPageDecommit(address: maybe *void, size: u64)
{
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if address
        {
            let location = #curlocation
            Swag.__valueBorrowWrite(address, size, ref location)
        }
    }

    if __LinuxRT.mprotect(address, size, 0) == 0
    {
        __linuxSetPageCommitted(address, size, false)
        discard __LinuxRT.madvise(address, size, __LinuxRT.DiscardPages)
    }
}

func __hostPageRelease(address: maybe *void, size: u64)
{
    if not address
    {
        return
    }

    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        let location = #curlocation
        Swag.__valueBorrowWrite(address, size, ref location)
    }

    __linuxReleaseReservation(address, size)
}

func allocatorHostPageRelease(address: maybe *void, reservedSize, committedSize: u64)
{
    if not address
    {
        return
    }

    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        let location = #curlocation
        Swag.__valueBorrowWrite(address, committedSize, ref location)
    }

    __linuxReleaseReservation(address, reservedSize)
}

#[Swag.Safety(.ValueBorrow, false)]
private func __linuxReleaseReservation(address: *void, size: u64)
{
    let registry = __linuxPageRegistry()
    if not registry
    {
        return
    }

    if cast(u64, address) < AllocatorHostCommitGranularity
    {
        return
    }

    __linuxLockProcessWide(ref registry.lock)
    defer __linuxUnlockProcessWide(ref (unwrap registry).lock)
    let link   = __linuxFindReservation(ref registry.root, cast(u64, address) - AllocatorHostCommitGranularity)
    let record = deref link
    if not record or record.size != size
    {
        return
    }

    // Unlink before unmapping: the record lives in the page being returned. A refused unmap
    // relinks it, so the reservation stays known exactly as it was.
    __linuxRemoveReservation(link)
    if __LinuxRT.munmap(record, size + AllocatorHostCommitGranularity) != 0
    {
        __linuxInsertReservation(ref registry.root, record)
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostPageAllocationBase(address: u64)->u64
{
    let registry = __linuxPageRegistry()
    if not registry
    {
        return 0
    }

    __linuxLockProcessWide(ref registry.lock)
    defer __linuxUnlockProcessWide(ref (unwrap registry).lock)

    // The candidate is the record with the highest address below 'address': records never
    // overlap, so no other reservation can hold it.
    var candidate: maybe *LinuxPageReservation
    var node = registry.root
    while node
    {
        if cast(u64, node) < address
        {
            candidate = node
            node      = node.right
        }
        else
        {
            node = node.left
        }
    }

    if not candidate
    {
        return 0
    }

    let base = cast(u64, candidate) + AllocatorHostCommitGranularity
    if address < base or address - base >= candidate.size
    {
        return 0
    }

    return candidate.firstPageCommitted ? base : 0
}

// A treap priority derived from the record address. Mixing the page number spreads the addresses
// mmap hands out in sequence, so the expected depth stays logarithmic without a random source.
#[Swag.Safety(.Overflow, false)]
private func __linuxReservationPriority(record: u64)->u64
{
    var value = record >> 12
    value = (value ^ (value >> 30)) * 0xBF58_476D_1CE4_E5B9_u64
    value = (value ^ (value >> 27)) * 0x94D0_49BB_1331_11EB_u64
    return value ^ (value >> 31)
}

// The link that holds the record at 'record', or the empty link where it would be.
#[Swag.Safety(.ValueBorrow, false)]
private func __linuxFindReservation(root: *maybe *LinuxPageReservation, record: u64)->*maybe *LinuxPageReservation
{
    var link = root
    for
    {
        let node = deref link
        if not node or cast(u64, node) == record
        {
            return link
        }

        if record < cast(u64, node)
        {
            link = ref node.left
        }
        else
        {
            link = ref node.right
        }
    }
}

// Descends to the first link whose record has a lower priority, then splits that subtree around
// the new record, which takes its place.
#[Swag.Safety(.ValueBorrow, false)]
private func __linuxInsertReservation(root: *maybe *LinuxPageReservation, record: *LinuxPageReservation)
{
    let key  = cast(u64, record)
    var link = root
    for
    {
        let node = deref link
        if not node or node.priority < record.priority
        {
            break
        }

        if key < cast(u64, node)
        {
            link = ref node.left
        }
        else
        {
            link = ref node.right
        }
    }

    var below = ref record.left
    var above = ref record.right
    var node  = deref link
    while node
    {
        if cast(u64, node) < key
        {
            deref below = node
            below       = ref node.right
            node        = node.right
        }
        else
        {
            deref above = node
            above       = ref node.left
            node        = node.left
        }
    }

    deref below = null
    deref above = null
    deref link  = record
}

// Replaces the record held by 'link' with the merge of its two subtrees.
#[Swag.Safety(.ValueBorrow, false)]
private func __linuxRemoveReservation(link: *maybe *LinuxPageReservation)
{
    let record = unwrap deref link
    var place  = link
    var low    = record.left
    var high   = record.right
    for
    {
        if not low
        {
            deref place = high
            return
        }

        if not high
        {
            deref place = low
            return
        }

        if low.priority > high.priority
        {
            deref place = low
            place       = ref low.right
            low         = low.right
        }
        else
        {
            deref place = high
            place       = ref high.left
            high        = high.left
        }
    }
}

// Test seams: runtime tests cannot name the reserved host functions.
#static if #command == Swag.CompilerCommand.Test
{
    // The height of the reservation treap, which bounds the records any registry operation visits.
    #[Swag.Safety(.ValueBorrow, false)]
    func allocatorHostRegistryHeight()->u32
    {
        let registry = __linuxPageRegistry()
        if not registry
        {
            return 0
        }

        __linuxLockProcessWide(ref registry.lock)
        defer __linuxUnlockProcessWide(ref (unwrap registry).lock)
        return __linuxReservationHeight(registry.root)
    }

    #[Swag.Safety(.ValueBorrow, false)]
    private func __linuxReservationHeight(node: maybe *LinuxPageReservation)->u32
    {
        if not node
        {
            return 0
        }

        return 1 + Swag.max(__linuxReservationHeight(node.left), __linuxReservationHeight(node.right))
    }

    // The base of the committed reservation holding 'address', as electric lookups see it.
    func allocatorHostAllocationBase(address: u64)->u64 => __hostPageAllocationBase(address)
}
