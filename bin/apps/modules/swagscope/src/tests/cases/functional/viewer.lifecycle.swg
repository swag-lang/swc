#global if #command == Swag.CompilerCommand.Test
#global private

using Core

func lifecycleTestLoad(fileName: string)->s32 fail
{
    if fileName == "success"
    {
        return 42
    }

    fail Errors.InvalidFormatError{Errors.mkString(fileName)}
}

// The worker's caught value has ended before finish reads its independently owned message.
#test
{
    var load: Viewer.BackgroundLoad!{s32}
    load.start("worker-owned failure", ref lifecycleTestLoad)
    load.task.wait()
    var value: s32
    let failure = load.finish(ref value)
    Swag.require(failure == failureShape(appStrings().ui_FailureFormat, "worker-owned failure"))
    Swag.require(not load.started)

    load.start("success", ref lifecycleTestLoad)
    load.task.wait()
    let success = load.finish(ref value)
    Swag.require(success.isEmpty() and value == 42)

    load.start("replacement failure", ref lifecycleTestLoad)
    load.task.wait()
    let replacement = load.finish(ref value)
    Swag.require(replacement == failureShape(appStrings().ui_FailureFormat, "replacement failure"))
    Swag.require(failure == failureShape(appStrings().ui_FailureFormat, "worker-owned failure"))
}
