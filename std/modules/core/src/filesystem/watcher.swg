#global #[Swag.StrictSafety]
#global public
#global namespace Directory

// Filesystem properties that can cause a watcher notification.
#[Swag.EnumFlags]
enum WatchFilter
{
    FileName          // File creation, deletion, and rename.
    DirectoryName     // Directory creation, deletion, and rename.
    Attributes        // Attribute changes.
    Size              // File size changes.
    LastWrite         // Last-write time changes.
    LastAccess        // Last-access time changes.
    Creation          // Creation-time changes.
    Security          // Security descriptor changes.
    Common = FileName | DirectoryName | Size | LastWrite     // Changes commonly used by build and editor tools.
    All    = Common | Attributes | LastAccess | Creation | Security     // Every portable notification category.
}

// Kind of one normalized filesystem change.
enum ChangeKind
{
    Added        // A path appeared.
    Removed      // A path disappeared.
    Modified     // A watched property changed.
    Renamed      // One path was renamed; both `oldPath` and `path` are populated.
    Writing      // Linux observed a write. With `writeTransitions`, its writable handle closing reports `Modified`.
}

// Outcome of one [[Core.Directory.Watcher.next]] call.
enum WatchStatus
{
    Changes       // One or more normalized changes are available.
    TimedOut      // The wait duration elapsed; the pending host request remains active.
    Overflow      // Host notifications were lost; the caller must rescan the watched tree.
    Cancelled     // [[Core.Directory.Watcher.cancel]] stopped the stream permanently.
}

// One normalized change reported by a directory watcher.
struct Change
{
    public
    {
        kind:    ChangeKind     // Operation represented by this value.
        path:    String         // Full path after the change, or the removed path.
        oldPath: String         // Full path before a rename; empty for other kinds.
    }
}

// One completed watcher read.
struct WatchBatch
{
    public
    {
        status:  WatchStatus        // Outcome that determines how the caller should continue.
        changes: Array!{Change}     // Normalized changes; populated only for `Changes`.
    }
}

// Options used to create a [[Core.Directory.Watcher]].
struct WatchOptions
{
    public
    {
        filter           = WatchFilter.Common     // Properties that produce notifications.
        recurse          = false                  // Whether descendants of the watched directory are included.
        bufferSize       = 64 * 1024_u32          // Native notification buffer in bytes, from 4 KiB through 64 KiB.
        writeTransitions = false                  // Linux: distinguish writes from writable handles closing. Windows keeps its native notifications.
    }
}

// Owns a cancellable stream of filesystem changes for one directory tree.
//
// [[Core.Directory.Watcher.next]] has at most one outstanding host read. A timeout preserves that
// request, so the next call continues waiting without a notification gap. `cancel` may be called
// from another thread and permanently changes subsequent reads to `Cancelled`. `close` releases
// resources and must not race with any other method.
//
// Linux watches directories with inotify. Recursive traversal skips linked directories; opening
// a root whose final path component is a symbolic link fails. Parent components follow normal
// filesystem resolution. Keep the root's ancestor paths stable while watching. Directory aliases
// through bind mounts fail with ENOTSUP.
// Linux maps Security and Attributes to attribute notifications, Size and LastWrite to modify
// notifications, and Creation to newly created entries; these categories can overlap.
#[Swag.NoCopy]
struct Watcher
{
    public readonly
    {
        root:    String           // Absolute directory whose changes are reported.
        options: WatchOptions     // Scope, filter, and buffer policy fixed at creation.
    }

    #[Swag.Owns]
    internal native: maybe *WatcherNative     // State of the host, made by `openNative`.
}

// Starts watching `root` with the default options.
func watch(root: string)->Watcher fail => try watch(root, {})

// Starts watching `root` with an explicit scope and notification policy.
func watch(root: string, options: WatchOptions)->Watcher fail
{
    if not options.filter
    {
        fail Errors.BadParameterError{}
    }

    if (options.filter & ~WatchFilter.All) != cast(WatchFilter, 0)
    {
        fail Errors.BadParameterError{}
    }

    if options.bufferSize < 4 * 1024 or options.bufferSize > 64 * 1024
    {
        fail Errors.BadParameterError{}
    }

    var result: #returntype
    result.root    = try Path.absolute(root)
    result.options = options
    try result.openNative()
    return result
}

impl Watcher
{
    // Releases the watcher and cancels an outstanding read; repeated calls do nothing.
    mtd close()
        where ends .native
    {
        .closeNative()
    }

    // Releases the watcher and cancels an outstanding read.
    mtd opDrop()
        where ends .native
    {
        .close()
    }

    // Returns whether this value owns an open host watcher.
    mtd const isOpen()->bool => .native != null

    // Permanently cancels the stream and wakes a thread blocked in [[Core.Directory.Watcher.next]].
    //
    // This is the only method that may safely run concurrently with `next`. Repeated calls do
    // nothing. The watcher remains owned until `close` or automatic destruction.
    mtd cancel()
    {
        if .native
        {
            .cancelNative()
        }
    }

    // Waits for the next batch of filesystem changes.
    //
    // `waitMilliseconds` is zero for polling and [[Swag.U32.Max]] for an unbounded wait. Rename
    // records split by host buffer boundaries are paired across calls. `Overflow` means paths may
    // have changed without a corresponding record and requires a complete rescan.
    //
    // Linux retains unmatched rename cookies for 50 ms across reads; moves out of the scope then
    // become Removed, and unmatched moves into it become Added. Adding a recursive subtree also
    // reports Overflow because changes before its subscription cannot be recovered. Queue loss,
    // root removal/rename, unmount, or an event overlapping an unresolved moved path reports
    // Overflow and permanently cancels the stream: recreate the watcher before rescanning.
    // Native read/subscription failures also cancel the Linux stream and propagate the error.
    mtd next(waitMilliseconds = Swag.U32.Max)->WatchBatch fail
        where ends .native
    {
        Swag.assert(.isOpen())
        return try .nextNative(waitMilliseconds)
    }
}
