#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace FileIndex
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Linux has no persistent filesystem-wide change journal.
func journalNative(_: string)->JournalStamp => {}

func journalChangesNative(_: string, _: *JournalStamp, _: *Array!{JournalChange})->JournalRead => .Unavailable

func journalPathNative(_: string, _: u64)->String => {}

func directoryReferenceNative(_: string)->u64 => 0

func volumeLocationNative(_: string)->VolumeLocation => {}

func volumeNamesNative(_: string, _: *Array!{VolumeName}, _: *JournalStamp, _: maybe Checkpoint, _: string, _: maybe *bool)->bool => false

func volumeChangesNative(_: string, _: *JournalStamp, _: *VolumeChanges, _: maybe Checkpoint)->bool => false

func volumeLinksNative(_: string, _: *Array!{String})->bool => false

func volumeModifiedNative(_: File.Version)->Time.DateTime => {}
