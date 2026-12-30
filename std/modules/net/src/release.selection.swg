#global #[Swag.StrictSafety]
#global internal

using Core

// Finds the installation package and borrows its record from the release.
func updatePackage(release: *const Release, application: string)->maybe *const ReleaseAsset
    where result from release.assets
{
    #static if #os == Swag.TargetOs.Windows
    {
        const System    = "windows"
        const Extension = ".zip"
    }

    #static if #os != Swag.TargetOs.Windows
    {
        const System    = "linux"
        const Extension = ".tar.gz"
    }

    let suffix = #cfg == "devmode" ? "-devmode" : ""
    var name   = Format.toString("%-%-%-x86_64", application, release.version, System)
    name += suffix
    name += Extension
    for ref asset in release.assets
    {
        if asset.name == name
        {
            return asset
        }
    }

    return null
}

// Returns the obsolete installation paths, borrowing the previous file list.
func updateFilesToRemove(installed, next: string)->Array!{string}
    where result from installed
{
    var kept: HashTable!{string, bool}
    for line in Tokenize.splitLines(next)
    {
        kept.add(line, true)
    }

    let previous = Tokenize.splitLines(installed)
    var removed: Array!{string}
    for line in previous
    {
        if line.count and not kept.contains(line)
        {
            removed.add(line)
        }
    }

    return removed
}
