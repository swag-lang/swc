#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Swag

// Recursive deletion removes a directory symlink without walking into its target.
#test
{
    let root   = CoreTests.makeFilesystemTestPath("symlink_root")
    let target = CoreTests.makeFilesystemTestPath("symlink_target")
    let link   = Path.combine(root, "linked")
    let marker = Path.combine(target, "keep.txt")
    expect Directory.create(root)
    expect Directory.create(target)
    defer
    {
        discard catch Directory.delete(root, recurse: true)
        discard catch Directory.delete(target, recurse: true)
    }

    expect File.writeAllText(marker, "keep")
    for suffix in ["", "/", "/./"]
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            Swag.require(Linux.symlinkat(target.storage(), Linux.AT_FDCWD, link.storage()) == 0)
        }

        var requested = String.from(link)
        requested.append(suffix)

        expect Directory.delete(requested, recurse: true)
        Swag.require(not Directory.exists(link))
        Swag.require(Directory.exists(target))
        Swag.require(File.exists(marker))
        Swag.require((expect File.readAllText(marker)) == "keep")
    }
}

// A names-only scan uses the same link rules as the full directory metadata scan.
#test
{
    let root        = CoreTests.makeFilesystemTestPath("file_paths")
    let regular     = Path.combine(root, "file.txt")
    let directory   = Path.combine(root, "folder.txt")
    let fileLink    = Path.combine(root, "file-link.txt")
    let folderLink  = Path.combine(root, "folder-link.txt")
    let missingLink = Path.combine(root, "missing-link.txt")
    let missing     = Path.combine(root, "missing.txt")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(directory)
    expect File.writeAllText(regular, "entry")
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.symlinkat(regular.storage(), Linux.AT_FDCWD, fileLink.storage()) == 0)
    }

    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.symlinkat(directory.storage(), Linux.AT_FDCWD, folderLink.storage()) == 0)
    }

    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.symlinkat(missing.storage(), Linux.AT_FDCWD, missingLink.storage()) == 0)
    }

    let paths = expect Directory.enumerateFilePaths(root)
    let files = expect Directory.enumerateFiles(root)
    Swag.require(paths.count == 3 and paths.count == files.count)
    Swag.require(paths.contains(regular) and paths.contains(fileLink) and paths.contains(missingLink))
    for ref file in files
    {
        Swag.require(paths.contains(file.fullName))
    }
}
