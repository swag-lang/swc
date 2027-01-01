#global #[Swag.StrictSafety]
#global private

using Core

private const Source = """
    #global #[Swag.StrictSafety]
    using Core

    func empty(_: *const Threading.Thread) {}

    func joinEmptyThread()
    {
        var thread: Threading.Thread
        expect thread.init(ref empty)
        expect thread.start()
        Threading.wait(ref thread)
    }

    #main
    {
        joinEmptyThread()
        var done: Swag.AtomicFlag
        var thread: Threading.Thread
        expect thread.init(func|ref done|(_) { discard done.raise() })
        expect thread.start()
        Threading.waitUntil("the thread setting the flag", func|ref done|()->bool => done.isRaised())
        Threading.wait(ref thread)
        Swag.require(done.isRaised())
    }
    """

private const Joined = """
    #global #[Swag.StrictSafety]
    using Core

    func empty(_: *const Threading.Thread) {}

    #main
    {
        var thread: Threading.Thread
        expect thread.init(ref empty)
        expect thread.start()
        thread.wait()
    }
    """

// A thread capture needs a loan through join, and the variadic join must expose its end effect.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/plain/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("w/modules/plain/src/p.swg", Joined)
    let joined = work.run("sema -w w -m plain -bc release")
    requireNoPart(joined, "error[")
    requirePart(joined, "exit 0\n")

    work.add("w/modules/use/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("w/modules/use/src/u.swg", Source)
    let checked = work.run("sema -w w -m use -bc release")
    requirePart(checked, "strict_err_stored_capture")
    requirePart(checked, "strict_err_ended_view")
    requirePart(checked, "strict_err_missing_clause")
    requirePart(checked, "strict_err_shared_argument")
    requirePart(checked, "exit 5\n")
}
