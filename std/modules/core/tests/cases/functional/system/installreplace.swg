#global #[Swag.StrictSafety]
#global private

// A fresh directory holding the given files, each containing its own content.
func makeTree(files: [..] const string)->String
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-install-test-%", Guid128.random()))
    expect Directory.create(root, recurse: true)

    // Names and contents alternate.
    for index in files.count / 2
    {
        let path = Path.combine(root, files[2 * index])
        expect Directory.create(unwrap Path.directoryName(path.toString()), recurse: true)
        expect File.writeAllText(path, files[2 * index + 1])
    }

    return root
}

func contentOf(root: String, path: string)->String
{
    return expect File.readAllText(Path.combine(root, path))
}

func isThere(root: String, path: string)->bool => File.exists(Path.combine(root, path))

#test
{
    let target = makeTree(["app", "old", "data/words", "old", "gone", "old", "settings", "mine"])
    let staged = makeTree(["app", "new", "data/words", "new", "data/more", "new"])
    defer discard catch Directory.delete(target, recurse: true)
    defer discard catch Directory.delete(staged, recurse: true)

    expect Env.replaceInstallation(staged, target, ["gone", "absent", "app"])
    Swag.require(contentOf(target, "app") == "new" and contentOf(target, "data/words") == "new")
    Swag.require(contentOf(target, "data/more") == "new" and contentOf(target, "settings") == "mine")
    Swag.require(not isThere(target, "gone"))
    for leftover in [".install-journal", "app.replaced", "data/words.replaced", "gone.replaced"]
    {
        Swag.require(not isThere(target, leftover))
    }

    Swag.require(expect Env.finishReplacement(target))
}

// A file that cannot be put in place restores the whole installation.
#test
{
    let target = makeTree(["app", "old", "sub", "a file, not a directory"])
    let staged = makeTree(["app", "new", "sub/inner", "new", "extra", "new"])
    defer discard catch Directory.delete(target, recurse: true)
    defer discard catch Directory.delete(staged, recurse: true)

    var failure: Swag.Error
    catch Env.replaceInstallation(staged, target) into failure
    Swag.require(not failure.isEmpty())
    Swag.require(contentOf(target, "app") == "old" and contentOf(target, "sub") == "a file, not a directory")
    Swag.require(not isThere(target, "extra") and not isThere(target, "app.replaced"))
    Swag.require(not isThere(target, ".install-journal"))
}

// What a crash left half done is undone at the next start.
#test
{
    let target = makeTree(["app", "new", "app.replaced", "old", "extra", "new",
                           "other", "old", "gone.replaced", "old",
                           ".install-journal", "swapping\nR app\nA extra\nR other\nD gone\n"])
    defer discard catch Directory.delete(target, recurse: true)

    Swag.require(expect Env.finishReplacement(target))
    Swag.require(contentOf(target, "app") == "old" and contentOf(target, "other") == "old")
    Swag.require(contentOf(target, "gone") == "old" and not isThere(target, "extra"))
    Swag.require(not isThere(target, ".install-journal"))
}

// A complete replacement keeps its new files and drops the old ones.
#test
{
    let target = makeTree(["app", "new", "app.replaced", "old", ".install-journal", "swapped\nR app\n"])
    defer discard catch Directory.delete(target, recurse: true)

    Swag.require(expect Env.finishReplacement(target))
    Swag.require(contentOf(target, "app") == "new" and not isThere(target, "app.replaced"))
    Swag.require(not isThere(target, ".install-journal"))
}

#test
{
    let target = makeTree(["app", "old"])
    let staged = makeTree([])
    defer discard catch Directory.delete(target, recurse: true)
    defer discard catch Directory.delete(staged, recurse: true)

    for remove in ["../outside", "/rooted"]
    {
        var failure: Swag.Error
        catch Env.replaceInstallation(staged, target, [remove]) into failure
        Swag.require(not failure.isEmpty())
    }

    Swag.require(contentOf(target, "app") == "old")
}

// A file to remove can be named twice, and a name that the journal cannot hold is refused before any change.
#test
{
    let target = makeTree(["app", "old", "gone", "old"])
    let staged = makeTree(["app", "new"])
    defer discard catch Directory.delete(target, recurse: true)
    defer discard catch Directory.delete(staged, recurse: true)

    var failure: Swag.Error
    catch Env.replaceInstallation(staged, target, ["gone\nR app"]) into failure
    Swag.require(not failure.isEmpty() and contentOf(target, "app") == "old")

    expect Env.replaceInstallation(staged, target, ["gone", "gone"])
    Swag.require(contentOf(target, "app") == "new" and not isThere(target, "gone"))
}
