#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace FileIndex

// Linux has no persistent filesystem-wide change journal.
func journalNative(root: string)->JournalStamp => {}

func volumeNamesNative(root: string, records: *Array!{VolumeName}, stamp: *JournalStamp)->bool => false

func volumeLinksNative(path: string, names: *Array!{String})->bool => false

func volumeModifiedNative(version: File.Version)->Time.DateTime => {}
