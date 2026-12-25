#global private

using Swag, Core

// Runs the frames until the notice has taken over the end of its step.
func settle(host: *Testing.HeadlessHost, notice: *UpdateNotice)
{
    notice.task.wait()
    host.pump()
}

func clickAction(host: *Testing.HeadlessHost, toast: *Toast)
{
    let area = toast.surfaceRect()
    host.click({area.x + toast.actionRect.horzCenter(), area.vertCenter()})
}

// The action of the toast leads from the check to the installation, and the dot follows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()

    var installed: bool
    let steps = Env.UpdateSteps{
        check: func||()->String fail => String.from("1.2"),
        prepare: func||(progress: *Env.UpdateProgress) fail { progress.report(5, 10) },
        install: func|installed = ref installed|() fail { deref installed = true }}

    let button = IconButton.createQuiet(ref host.root, menu: false)
    let notice = UpdateNotice.create(ref host.root, steps)
    notice.setMarkTarget(button)

    notice.check()
    settle(ref host, notice)
    Swag.require(notice.state == .Available and button.hasMark)
    Swag.require(notice.toast.message == "Version 1.2 is available" and notice.toast.action == "Install")

    clickAction(ref host, notice.toast)
    Swag.require((notice.state == .Preparing or notice.state == .Ready) and notice.toast.isLocallyVisible())
    settle(ref host, notice)
    Swag.require(notice.state == .Ready and notice.toast.action == "Restart")
    Swag.require(notice.progress.percent() == 50)

    clickAction(ref host, notice.toast)
    Swag.require(installed)
}

// A quiet check is silent when nothing is new or the source cannot be reached.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()

    var steps = Env.UpdateSteps{
        check: func||()->String fail => String.from(""),
        prepare: func||(_: *Env.UpdateProgress) fail {},
        install: func||() fail {}}

    let current = UpdateNotice.create(ref host.root, steps)
    current.check()
    settle(ref host, current)
    Swag.require(current.state == .UpToDate and not current.toast.isLocallyVisible())
    current.check(quiet: false)
    settle(ref host, current)
    Swag.require(current.toast.message == "This version is up to date")

    steps.check = func||()->String fail { fail Errors.InvalidFormatError{"no answer"} }
    let broken = UpdateNotice.create(ref host.root, steps)
    broken.check()
    settle(ref host, broken)
    Swag.require(broken.state == .Failed and not broken.toast.isLocallyVisible())
    broken.check(quiet: false)
    settle(ref host, broken)
    Swag.require(broken.toast.message == "The update failed" and broken.toast.detail == "no answer")
}

// One call gives the appearance button its updates; a build that cannot update itself gets none.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()

    let button = AppearanceButton.create(unwrap host.root.surface, "test.appearance")
    var steps  = Env.UpdateSteps{
        check: func||()->String fail => String.from("1.2"),
        prepare: func||(_: *Env.UpdateProgress) fail {},
        install: func||() fail {}}
    Swag.require(button.enableUpdates(steps) == null)

    steps.available = true
    let notice = unwrap button.enableUpdates(steps)
    notice.check()
    settle(ref host, notice)
    Swag.require(notice.state == .Available and button.button.hasMark)
}
