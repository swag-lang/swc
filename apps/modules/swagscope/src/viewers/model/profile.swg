#global internal
#global namespace Viewers.Model

using Core, Core.Errors, Gui

impl ModelView
{
    mtd toggleProfile(arguments: [..] const string)
        where ends .children
        where ends .commandPlayers
    {
        .pollProfile(force: true)
        catch .runViewCommand(ModelCommands.ToggleProfile, arguments) as error
        {
            let noticed = .noticedProfile
            .pollProfile(force: true)
            if noticed == .noticedProfile
            {
                .showProfileFailure(Errors.message(error))
            }
        }
    }

    mtd pollProfile(force = false)
        where ends .children
    {
        let now = Time.monotonicMilliseconds()
        if not .view or (not force and now < .nextProfilePoll)
        {
            return
        }

        .nextProfilePoll = now + 150
        let status = .view.profileStatus()
        if (status.phase != .Complete and status.phase != .Failed) or status.directory == .noticedProfile
        {
            return
        }

        .noticedProfile = status.directory
        if status.phase == .Failed
        {
            .showProfileFailure(status.error)
            return
        }

        .profileReport   = status.report
        .profileTimeline = status.timeline
        let name = Path.fileName(status.timeline) orelse status.timeline.toString()
        .profileToast().show(texts().ui_ProfileSaved, action: name)
    }

    mtd openProfileTimelineBinding()->Commands.Binding
    {
        return {spec: {name: ModelCommands.OpenProfileTimeline, title: texts().cmd_OpenProfileTimeline,
                       description: texts().ui_OpenProfileTimelineHelp},
                disabled: .profileTimeline.isEmpty(),
                invoke: func|view = me|(_, arguments, _) fail
                {
                    if arguments.count or not File.exists(view.profileTimeline)
                    {
                        fail BadParameterError{"A saved trace is required and this command takes no arguments"}
                    }

                    view.postCommand!{PathOptions}(TabCommands.OpenItem, {path: view.profileTimeline})
                }}
    }

    mtd profileTimelineBinding()->Commands.Binding
    {
        let strings = texts()
        return {spec: {name: ModelCommands.RevealProfileTimeline, title: strings.cmd_RevealProfileTimeline,
                       description: strings.ui_RevealProfileTimelineHelp},
                disabled: .profileTimeline.isEmpty(),
                invoke: func|view = me|(_, arguments, _) fail
                {
                    if arguments.count or not File.exists(view.profileTimeline)
                    {
                        fail BadParameterError{"A saved trace is required and this command takes no arguments"}
                    }

                    if not Env.showInFileExplorer(view.profileTimeline)
                    {
                        fail Swag.SystemError{"The file manager could not show the Perfetto trace"}
                    }
                }}
    }

    mtd profileReportBinding()->Commands.Binding
    {
        let strings = texts()
        return {spec: {name: ModelCommands.OpenProfileReport, title: strings.cmd_OpenProfileReport,
                       description: strings.ui_OpenProfileReportHelp},
                disabled: .profileReport.isEmpty(),
                invoke: func|view = me|(_, arguments, _) fail
                {
                    if arguments.count or not File.exists(view.profileReport)
                    {
                        fail BadParameterError{"A saved report is required and this command takes no arguments"}
                    }

                    view.postCommand!{PathOptions}(TabCommands.OpenItem, {path: view.profileReport})
                }}
    }

    private mtd showProfileFailure(message: string)
    {
        .profileToast().show(texts().ui_ProfileFailed, message, .Failure)
    }

    private mtd profileToast()->*Toast
    {
        if not .profileNotice
        {
            let toast = Toast.create(me, "scope.model.profileNotice")
            toast.sigAction += func|view = me|(_) { view.postCommandEvent(ModelCommands.OpenProfileTimeline) }
            .profileNotice  = toast
        }

        return .profileNotice
    }
}
