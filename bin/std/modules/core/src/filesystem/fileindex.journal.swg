#global public
#global namespace FileIndex

// Identifies a directory entry mentioned by the volume change journal.
// The name and parent describe the recorded event and may differ from the current path.
struct JournalChange
{
    public
    {
        identity:       u64                 // File reference within the journal's volume.
        parentIdentity: u64                 // File reference of the event's parent directory.
        name:           String              // Single UTF-8 path component.
        attributes:     File.FileAttributes // Attributes recorded by the host.
        namespaceChanged: bool              // Creation, deletion, rename, link, or reparse change.
        linksChanged:   bool                // The set of hard-link names may have changed.
    }
}

// Outcome of reading one bounded volume journal batch.
enum JournalRead
{
    CaughtUp    // The cursor reached the end observed as the read began.
    More        // Additional journal data is already available.
    Unavailable // The host or volume does not provide an accessible journal.
    Gap         // The saved cursor or a record could not be verified.
}

impl JournalStamp
{
    // Reports whether this cursor identifies an observed journal.
    mtd const isValid()->bool => .id != 0
}

// Captures the current end of the volume journal for an existing path.
// Returns an invalid cursor if the volume journal is unavailable.
func openJournal(path: string)->JournalStamp => journalNative(path)

// Reads at most one packet of changes without waiting for new records.
//
// The cursor and changes are replaced together on CaughtUp or More. On other outcomes
// both values remain unchanged. Continue reading the same volume with the returned cursor.
func readJournalChanges(path: string, cursor: *JournalStamp, changes: *Array!{JournalChange})->JournalRead
    => journalChangesNative(path, cursor, changes)

// Returns the 64-bit NTFS journal reference of an existing directory.
// Returns zero when that directory cannot be identified.
func directoryReference(path: string)->u64 => directoryReferenceNative(path)
