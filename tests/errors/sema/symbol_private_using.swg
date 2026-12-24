#global internal

// Opens 'FilePrivate' for every file of the module, as a module-level 'using' does. It must not
// reveal the namespace's private declarations, nor let them hide a file's own.
using FilePrivate
