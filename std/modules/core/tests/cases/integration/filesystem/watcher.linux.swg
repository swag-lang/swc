#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

// Fill the kernel queue without reading it. Alternating create/delete events for the same
// pathname do not coalesce, so a bounded number of operations forces IN_Q_OVERFLOW.
#[Swag.TestTag("integration.watcher.overflow")]
#test
{
    var limitText = expect File.readAllText("/proc/sys/fs/inotify/max_queued_events")
    limitText.trim()
    let limit = expect StrConv.toU32(limitText.toString())
    Swag.require(limit > 0 and limit <= 65536, "bounded kernel-overflow stress requires a queue limit no greater than 65536")

    let root = CoreTests.makeFilesystemTestPath("core_watcher_kernel_overflow")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var watcher = expect Directory.watch(root, {filter: .FileName})
    let path    = expect Path.nativePath(Path.combine(root, "cycle"))
    for _ in limit / 2 + 128
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            Swag.require(Linux.symlinkat("target".buffer, Linux.AT_FDCWD, path.storage()) == 0)
        }

        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            Swag.require(Linux.unlinkat(Linux.AT_FDCWD, path.storage(), 0) == 0)
        }
    }

    var overflow: bool
    for _ in limit / 64 + 16
    {
        let batch = expect watcher.next(0)
        if batch.status == .Overflow
        {
            overflow = true
            break
        }

        Swag.require(batch.status == .Changes, "watcher stopped before reporting kernel overflow")
    }

    Swag.require(overflow, "kernel queue loss was not reported as Overflow")
    Swag.require((expect watcher.next(0)).status == .Cancelled)
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_watcher_new_subtree")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var watcher = expect Directory.watch(root, {recurse: true})
    let child   = Path.combine(root, "new")
    expect Directory.create(child)

    // Linux cannot atomically subscribe to a new directory and its existing contents.
    // Overflow requests a rescan, but the newly installed subscription remains usable.
    Swag.require((expect watcher.next()).status == .Overflow)
    let file = Path.combine(child, "observed")
    discard expect File.writeAllBytes(file, ['x'_u8])
    Swag.require(expect waitForWatchChange(ref watcher, .Added, file.toString()))
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_watcher_root_removed")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var watcher = expect Directory.watch(root)
    expect Directory.delete(root)
    Swag.require((expect watcher.next()).status == .Overflow)
    Swag.require((expect watcher.next(0)).status == .Cancelled)
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root    = CoreTests.makeFilesystemTestPath("core_watcher_move_out")
    let outside = CoreTests.makeFilesystemTestPath("core_watcher_moved_file")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch File.delete(outside)
    let original = Path.combine(root, "original")
    discard expect File.writeAllBytes(original, ['x'_u8])
    var watcher = expect Directory.watch(root, {filter: .FileName})
    expect File.move(outside, original)

    // An unmatched move is eventually Removed; it must not wait for another filesystem event.
    Swag.require(expect waitForWatchChange(ref watcher, .Removed, original.toString()))
    Swag.require((expect watcher.next(0)).status == .TimedOut)
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root    = CoreTests.makeFilesystemTestPath("core_watcher_links")
    let outside = CoreTests.makeFilesystemTestPath("core_watcher_link_target")
    expect Directory.create(root)
    expect Directory.create(outside)
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch Directory.delete(outside, recurse: true)
    let link         = Path.combine(root, "link")
    let linkNative   = expect Path.nativePath(link)
    let targetNative = expect Path.nativePath(outside)
    var linked: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        linked = Linux.symlinkat(targetNative.storage(), Linux.AT_FDCWD, linkNative.storage())
    }

    Swag.require(linked == 0)
    var watcher = expect Directory.watch(root, {recurse: true})
    let file    = Path.combine(outside, "unobserved")
    discard expect File.writeAllBytes(file, ['x'_u8])
    Swag.require((expect watcher.next(20)).status == .TimedOut)
    requireError(try Directory.watch(link))
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root    = CoreTests.makeFilesystemTestPath("core_watcher_move_reuse")
    let outside = CoreTests.makeFilesystemTestPath("core_watcher_move_reuse_outside")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch File.delete(outside)
    let original = Path.combine(root, "original")
    discard expect File.writeAllBytes(original, ['x'_u8])
    var watcher = expect Directory.watch(root, {filter: .FileName})
    expect File.move(outside, original)
    discard expect File.writeAllBytes(original, ['y'_u8])

    // Do not emit Added followed later by Removed for a name which still exists.
    Swag.require((expect watcher.next()).status == .Overflow)
    Swag.require((expect watcher.next(0)).status == .Cancelled)
}

#[Swag.TestTag("integration.watcher")]
#test
{
    let root    = CoreTests.makeFilesystemTestPath("core_watcher_move_parent")
    let child   = Path.combine(root, "child")
    let outside = CoreTests.makeFilesystemTestPath("core_watcher_move_parent_outside")
    expect Directory.create(child, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch File.delete(outside)
    let original = Path.combine(child, "original")
    discard expect File.writeAllBytes(original, ['x'_u8])
    var watcher = expect Directory.watch(root, {recurse: true})
    expect File.move(outside, original)
    expect Directory.delete(child)

    // Parent removal must not be followed by a delayed removal at an obsolete child path.
    Swag.require((expect watcher.next()).status == .Overflow)
    Swag.require((expect watcher.next(0)).status == .Cancelled)
}

// A directory that disappears before the watcher reads its creation asks for a rescan, and leaves the stream open.
#[Swag.TestTag("integration.watcher")]
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_watcher_short_lived")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var watcher = expect Directory.watch(root, {recurse: true})
    let gone    = Path.combine(root, "gone")
    expect Directory.create(gone)
    expect Directory.delete(gone)
    Swag.require((expect watcher.next()).status == .Overflow)

    let file = Path.combine(root, "observed")
    discard expect File.writeAllBytes(file, ['x'_u8])
    Swag.require(expect waitForWatchChange(ref watcher, .Added, file.toString()))
    Swag.require((expect watcher.next(0)).status != .Cancelled)
}

// A new directory renamed before the watcher reads its creation is watched under its final name.
#[Swag.TestTag("integration.watcher")]
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_watcher_renamed_new")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var watcher = expect Directory.watch(root, {recurse: true})
    let first   = Path.combine(root, "first")
    let last    = Path.combine(root, "last")
    expect Directory.create(first)
    expect File.move(last, first)
    Swag.require((expect watcher.next()).status == .Overflow)

    let file = Path.combine(last, "observed")
    discard expect File.writeAllBytes(file, ['x'_u8])
    Swag.require(expect waitForWatchChange(ref watcher, .Added, file.toString()))
}

// A subdirectory found while its parent is read, and reported by an event too, is watched once.
#[Swag.TestTag("integration.watcher")]
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_watcher_nested_new")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let inner = Path.combine(root, "inner")
    expect Directory.create(inner)
    var watcher = expect Directory.watch(root, {recurse: true})

    // What the event of a directory created between the subscription to its parent and the listing does.
    let native = unwrap watcher.native
    expect native.addWatchTree(watcher.options, inner)
    Swag.require(native.directories.count == 2)

    let file = Path.combine(inner, "observed")
    discard expect File.writeAllBytes(file, ['x'_u8])
    Swag.require(expect waitForWatchChange(ref watcher, .Added, file.toString()))
}
