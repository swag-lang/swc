#global public
#global namespace FileIndex
#global #[Swag.StrictSafety]

// Identifies a directory entry mentioned by the volume change journal.
// The name and parent describe the recorded event and may differ from the current path.
struct JournalChange
{
    public
    {
        identity:         u64        // File reference within the journal's volume.
        parentIdentity:   u64        // File reference of the event's parent directory.
        name:             String     // Single UTF-8 path component, empty when the host withholds names.
        attributes:       File.FileAttributes     // Attributes recorded by the host.
        namespaceChanged: bool       // Creation, deletion, rename, link, or reparse change.
        linksChanged:     bool       // The set of hard-link names may have changed.
        previousName:     bool       // The event can refer to a removed or renamed old entry.
    }
}

// Outcome of reading one bounded volume journal batch.
enum JournalRead
{
    CaughtUp        // The cursor reached the end observed as the read began.
    More            // Additional journal data is already available.
    Unavailable     // The host or volume does not provide an accessible journal.
    Gap             // The saved cursor or a record could not be verified.
}

impl JournalStamp
{
    // Reports whether this cursor identifies an observed journal.
    mtd const isValid()->bool => .id != 0

    // Selects the earlier position for cursors from the same journal.
    // A valid older cursor from another journal is returned so a subsequent read reports the gap.
    mtd const startingAt(older: JournalStamp)->JournalStamp
    {
        if older.id and (older.id != .id or older.next < .next)
        {
            return {id: older.id, next: older.next, unnamed: .unnamed}
        }

        return deref me
    }
}

// Captures the current end of the volume journal for an existing path.
// Returns an invalid cursor if the volume journal is unavailable.
func openJournal(path: string)->JournalStamp => journalNative(path)

// Reads at most one packet of changes without waiting for new records.
//
// The cursor and changes are replaced together on CaughtUp or More. On other outcomes
// both values remain unchanged. Continue reading the same volume with the returned cursor.
func readJournalChanges(path: string, cursor: *JournalStamp, changes: *Array!{JournalChange})->JournalRead
    where ends changes
        => journalChangesNative(path, cursor, changes)

// Resolves the current path of a file reference obtained from the NTFS journal.
// Returns an empty string when the object has disappeared or the caller cannot read its metadata.
func journalPath(volumePath: string, reference: u64)->String => journalPathNative(volumePath, reference)

// Returns the 64-bit NTFS journal reference of an existing directory.
// Returns zero when that directory cannot be identified.
func directoryReference(path: string)->u64 => directoryReferenceNative(path)

// Returns the 64-bit NTFS journal reference held by a file version, or zero when unavailable.
func fileReference(version: File.Version)->u64 => version.host == .Windows ? version.id[0] : 0

// Replaces `paths` with the full NTFS hard-link names of a file in its local volume.
// Returns false without changing `paths` when enumeration is unavailable.
func hardLinkPaths(path: string, paths: *Array!{String})->bool
    where ends paths
{
    if Env.isSandboxed()
    {
        return false
    }

    let mount = volumeLocation(path)
    if mount.root.isEmpty()
    {
        return false
    }

    var names: Array!{String}
    if not volumeLinksNative(path, ref names)
    {
        return false
    }

    for ref name in names
    {
        if name.count < 2 or not Path.isDirectorySeparator(name[0])
        {
            return false
        }

        deref name = catch Path.absolute(Path.combine(mount.root, name.toString()[1 to])) { return false }
    }

    deref paths = #move names
    return true
}
