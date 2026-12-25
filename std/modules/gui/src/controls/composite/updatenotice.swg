#global public

using Core

// What [[Gui.UpdateNotice]] asks its program to do. The toolkit knows nothing about releases:
// the program supplies each step, with [[Core.Env.replaceInstallation]] and `net` or otherwise.
struct UpdateSteps
{
    public
    {
        check:    maybe func||()->String fail            // Required, on a worker: the newer version, or an empty text.
        prepare:  maybe func||(*UpdateProgress) fail     // Required, on a worker: downloads and readies the release.
        install:  maybe func||() fail                    // Required, on the GUI thread: installs it and restarts.
        cancel:   maybe func||()                         // Stops a running `prepare`, from the GUI thread.
        openPage: maybe func||()                         // Shows the release, offered after a failure.
    }
}

// How far a preparation is. The worker reports, and the notice reads.
struct UpdateProgress
{
    internal
    {
        received: u64
        total:    u64
    }
}

// Where an update stands.
enum UpdateState
{
    Idle          // Nothing has been asked.
    Checking      // A check runs.
    UpToDate      // The installed version is the latest.
    Available     // A newer version waits to be downloaded.
    Preparing     // It is being downloaded.
    Ready         // It can be installed.
    Failed        // A step stopped.
}

// Carries an update from its check to its installation, and says where it stands.
//
// A hidden child of the window it speaks in. It runs the slow steps away from the GUI thread,
// shows a [[Gui.Toast]] whose action moves to the next step, and keeps a dot on the button given
// to [[Gui.UpdateNotice.setMarkTarget]] after the toast has left. A program that draws its own
// interface connects `sigChanged` instead. Its texts are those of [[Gui.Strings]].
//
// ```swag
// let notice = UpdateNotice.create(window, steps)
// notice.setMarkTarget(settingsButton)
// notice.check()                     // At startup: speaks only when a version waits.
// notice.check(quiet: false)         // From a command: always answers.
// ```
struct UpdateNotice
{
    public
    {
        using wnd: Wnd     // Embedded window behavior.

        sigChanged: SigArray!{func||(*UpdateNotice)}     // Emitted when `state` changes.

        readonly
        {
            state:   UpdateState
            version: String     // The newer version, once a check found one.
            error:   String     // Why the last step failed.
        }
    }

    internal
    {
        steps:      UpdateSteps
        late toast: *Toast
        task:       Swag.Task
        progress:   UpdateProgress
        failure:    Swag.Error
        found:      String
        timer:      maybe *Timer
        markTarget: maybe *IconButton
        quiet:      bool
        cancelled:  bool
    }
}

impl UpdateProgress
{
    // Tells how many bytes of `total` have arrived; zero `total` means unknown. Safe from the worker.
    mtd report(received, total: u64)
    {
        discard Atomic.exchange(ref .total, total)
        discard Atomic.exchange(ref .received, received)
    }

    // The part done, from 0 to 100.
    mtd percent()->u32
    {
        let total    = Atomic.add(ref .total, 0)
        let received = Atomic.add(ref .received, 0)
        return total ? cast(u32, Math.min(received, total) * 100 / total) : 0
    }
}

impl UpdateNotice
{
    // Creates the notice of `parent`, which must be on a surface when a step starts.
    #[Swag.Discardable]
    func create(parent: *Wnd, steps: UpdateSteps, id: maybe WndId = null)->*UpdateNotice
    {
        Swag.assert(steps.check and steps.prepare and steps.install)
        with let result = Wnd.create!{UpdateNotice}(parent, null, {}, id)
        {
            .backgroundStyle = .Transparent
            .focusPolicy     = .None
            .wndFlags.add(.Hidden)
            .steps = steps
            .toast = Toast.create(parent)
        }

        let notice = result
        result.toast.sigAction += func|notice|(_) { notice.act() }
        return result
    }

    // Looks for a newer version. A quiet check says nothing unless it finds one.
    mtd check(quiet = true)
    {
        if .state == .Checking or .state == .Preparing
        {
            return
        }

        if .state == .Available or .state == .Ready
        {
            .present()
            return
        }

        .quiet = quiet
        .start(.Checking)
    }

    // Moves to the step that the current state offers: download, cancel, restart, or open the page.
    mtd act()
    {
        switch .state
        {
        case .Available:
            .cancelled = false
            .progress.report(0, 0)
            .start(.Preparing)
            .timer = .addTimer(Time.Duration.fromMilliseconds(200))
            .present()

        case .Preparing:
            if let cancel = .steps.cancel
            {
                .cancelled = true
                cancel()
            }

        case .Ready:
            var failure: Swag.Error
            let install = unwrap .steps.install
            catch install() into failure
            if not failure.isEmpty()
            {
                .stop(ref failure)
            }

        case .Failed:
            if let openPage = .steps.openPage
            {
                openPage()
            }

        default:
            break
        }
    }

    // Shows the toast of the current state again, such as when the marked button is used.
    mtd present()
    {
        let texts = Gui.strings()
        switch .state
        {
        case .UpToDate:  .toast.show(texts.update_UpToDate)
        case .Available: .toast.show(Format.toString(texts.update_Available, .version), tone: .None, action: texts.update_Install)

        case .Preparing: .toast.show(texts.update_Preparing,
                                     Format.toString("% %%", .progress.percent()),
                                     .None,
                                     .steps.cancel ? texts.dlg_Cancel : "")

        case .Ready:  .toast.show(texts.update_Ready, action: texts.update_Restart)
        case .Failed: .toast.show(texts.update_Failed, .error.toString(), .Failure, .steps.openPage ? texts.update_OpenPage : "")
        default:      break
        }
    }

    // Keeps the dot of `button` lit while a version waits.
    mtd setMarkTarget(button: maybe *IconButton)
        where me keeps button
    {
        .markTarget = button
        .applyMark()
    }

    private mtd applyMark()
    {
        if let button = .markTarget
        {
            button.setMark(.state == .Available or
                           .state == .Preparing or
                           .state == .Ready or
                           (.state == .Failed and not .version.isEmpty()))
        }
    }

    private mtd moveTo(state: UpdateState)
    {
        .state = state
        .applyMark()
        .sigChanged.call(me)
    }

    private mtd start(state: UpdateState)
    {
        .error.clear()
        .failure = {}
        .moveTo(state)

        let notice   = me
        let checking = state == .Checking
        .task.submit(func|notice, checking|()
        {
            catch
            {
                if checking
                {
                    let check = unwrap notice.steps.check
                    notice.found = try check()
                }
                else
                {
                    let prepare = unwrap notice.steps.prepare
                    try prepare(ref notice.progress)
                }
            } into notice.failure
        },
                     .taskNotifier(ref .task))
    }

    private mtd stop(failure: *const Swag.Error)
    {
        .error = Errors.message(failure.value())
        .moveTo(.Failed)
        .present()
    }

    private mtd stopTimer()
    {
        if let timer = .timer
        {
            .removeTimer(timer)
            .timer = null
        }
    }

    // Takes over what the worker found.
    private mtd finish()
    {
        .task.wait()
        .stopTimer()
        if .state == .Checking
        {
            if not .failure.isEmpty()
            {
                .error = Errors.message(.failure.value())
                .moveTo(.Failed)
                if not .quiet
                {
                    .present()
                }

                return
            }

            .version = #move .found
            .moveTo(.version.isEmpty() ? UpdateState.UpToDate : .Available)
            if .state == .Available or not .quiet
            {
                .present()
            }
        }
        else if .state == .Preparing
        {
            if .cancelled
            {
                .moveTo(.Available)
                .toast.dismiss()
            }
            else if not .failure.isEmpty()
            {
                .stop(ref .failure)
            }
            else
            {
                .moveTo(.Ready)
                .present()
            }
        }
    }
}

impl IWnd for UpdateNotice
{
    mtd impl onTaskEvent(_: *TaskEvent)
    {
        .finish()
    }

    mtd impl onTimerEvent(_: *TimerEvent)
    {
        if .state == .Preparing
        {
            .present()
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer()
        if .state == .Preparing
        {
            if let cancel = .steps.cancel
            {
                cancel()
            }
        }

        // The worker writes this window until it returns.
        if .state == .Checking or .state == .Preparing
        {
            .task.wait()
        }
    }
}
