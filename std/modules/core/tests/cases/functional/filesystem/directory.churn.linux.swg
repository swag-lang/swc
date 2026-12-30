#global if #os == Swag.TargetOs.Linux
#global private

// A directory can be listed while another program creates and deletes what it holds.
#test
{
    struct Churn
    {
        root: String
    }

    var churn = Churn{CoreTests.makeFilesystemTestPath("core_directory_churn")}
    expect Directory.create(churn.root)
    defer discard catch Directory.delete(churn.root, recurse: true)

    var worker: Threading.Thread
    expect worker.init(func(thread: *const Threading.Thread)
    {
        let root = cast(*const Churn, unwrap thread.userParam).root.toString()
        for turn in 400
        {
            let folder = Path.combine(root, Format.toString("folder%", turn % 7))
            let file   = Path.combine(folder, "file")
            expect Directory.create(folder)
            discard expect File.writeAllBytes(file, ['x'_u8])
            expect File.delete(file)
            expect Directory.delete(folder)
        }
    },
                       ref churn)
    expect worker.start()
    while not worker.isDone()
    {
        discard expect Directory.enumerate(churn.root, {recurse: true})
    }

    worker.wait()
    Swag.require((expect Directory.enumerate(churn.root, {})).isEmpty())
}
