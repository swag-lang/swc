#global namespace FilePrivate

// Declarations used by 'sema_err_symbol_private'. A top-level 'private' declaration belongs to
// its file even inside a namespace that other files share, so the uses are written elsewhere.

private const FilePrivateHidden  = 1
internal const FilePrivateShared = 2

// Homonym of a private constant of 'sema_err_symbol_private'.
private const FilePrivateLabel = "namespace"
