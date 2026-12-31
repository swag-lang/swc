#global #[Swag.StrictSafety]
#global private

using Core, Viewers.Model.Unreal

// The order of the actors decides that of the scene, so it follows the names alone: the files of a
// folder, then its subfolders from the last to the first.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-actors-", "")
    defer catch Directory.delete(root, recurse: true)
    let names = ["B.uasset", "a.uasset", "note.txt", "0/z.uasset", "0/1/c.uasset", "0/0/d.uasset", "9/e.uasset", "9/A/f.uasset"]
    for name in names
    {
        let path = Path.combine(root, name)
        expect Directory.create(Path.directoryName(path) orelse root, recurse: true)
        expect File.writeAllBytes(path, [0_u8])
    }

    let files    = expect listActorFiles(root)
    let expected = ["B.uasset", "a.uasset", "9/e.uasset", "9/A/f.uasset", "0/z.uasset", "0/1/c.uasset", "0/0/d.uasset"]
    Swag.require(files.count == expected.count)
    for name, index in expected
    {
        Swag.require(Path.equals(files[index], Path.combine(root, name)))
    }

    // A package that cannot be read keeps its place and its reason.
    var prefetch: ActorPrefetch
    var batch:    ActorBatch
    for _ in 2
    {
        prefetch.read(ref batch, files.toSlice())
        Swag.require(batch.actors.count == files.count and batch.meshes.isEmpty())
        for ref actor, index in batch.actors
        {
            Swag.require(actor.path == files[index] and not actor.problem.isEmpty())
        }
    }
}
