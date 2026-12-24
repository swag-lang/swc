using Gui

// The commands of a timed capture: playback, seeking, and the kept spans of the media and forms.
struct ActionTimeline {}

impl ActionTimeline
{
    const CommandPrefix = "capture.timeline."

    const Play         = "capture.timeline.play"
    const PrevFrame    = "capture.timeline.prevFrame"
    const NextFrame    = "capture.timeline.nextFrame"
    const SeekBackward = "capture.timeline.seekBackward"
    const SeekForward  = "capture.timeline.seekForward"
    const ShowFrom     = "capture.timeline.showFrom"
    const ShowUntil    = "capture.timeline.showUntil"
    const ShowAlways   = "capture.timeline.showAlways"
    const TrimStart    = "capture.timeline.trimStart"
    const TrimEnd      = "capture.timeline.trimEnd"
    const KeepAll      = "capture.timeline.keepAll"
}

impl IActionUI for ActionTimeline
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main         = mainWndOf(cxt)
        let capture      = main.getCapture()
        let timed        = capture and capture.isTimed() and capture.frames and not main.libraryMode
        let video        = timed and capture!.media == .Video
        let frame        = video and main.timeline ? main.timeline.navigationFrame(unwrap capture) : (capture?.playhead orelse 0)
        let selected     = timed and capture!.selection.count
        let playhead     = timed ? capture!.playheadTime() : 0
        let trimTime     = video ? capture!.frames!.timeOf(frame) : playhead
        var canShowFrom  = selected
        var canShowUntil = selected
        if selected
        {
            let selectedCapture = unwrap capture
            for index in selectedCapture.selection
            {
                let form: *BaseForm = selectedCapture.forms[index]
                let finish = form.timeEnd ? form.timeEnd : selectedCapture.timeline.duration
                canShowFrom  = canShowFrom and playhead < finish
                canShowUntil = canShowUntil and playhead > form.timeStart
            }
        }

        evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden
        evt.hidden        = not timed
        switch cxt.id
        {
        case .Play:
            let playing = main.timeline and main.timeline.isPlaying()
            evt.name     = playing ? appStrings().act_PauseAnimation : appStrings().act_PlayAnimation
            evt.icon     = main.theme().icon(playing ? .Pause : .Play)
            evt.disabled = not timed

        case .PrevFrame:
            evt.name     = appStrings().act_PreviousFrame
            evt.icon     = main.theme().icon(.SearchPrevious)
            evt.disabled = not timed or frame == 0

        case .NextFrame:
            evt.name     = appStrings().act_NextFrame
            evt.icon     = main.theme().icon(.SearchNext)
            evt.disabled = not timed or frame >= capture!.timeline.frameCount - 1

        case .SeekBackward:
            evt.name     = appStrings().act_SeekBackward
            evt.icon     = main.theme().icon(.SeekBackward)
            evt.disabled = not video
            evt.hidden   = not video

        case .SeekForward:
            evt.name     = appStrings().act_SeekForward
            evt.icon     = main.theme().icon(.SeekForward)
            evt.disabled = not video
            evt.hidden   = not video

        case .ShowFrom:
            evt.name     = appStrings().act_ShowFromHere
            evt.icon     = main.theme().icon(.SeekForward)
            evt.disabled = not canShowFrom

        case .ShowUntil:
            evt.name     = appStrings().act_ShowUntilHere
            evt.icon     = main.theme().icon(.SeekBackward)
            evt.disabled = not canShowUntil

        case .ShowAlways:
            evt.name     = appStrings().act_ShowAlways
            evt.icon     = main.theme().icon(.Eye)
            evt.disabled = not selected

        case .TrimStart:
            evt.name     = video ? appStrings().act_CutStart : appStrings().act_TrimStart
            evt.icon     = main.icon(.TimelineStart)
            evt.disabled = not timed or trimTime >= capture!.trimEnd()

        case .TrimEnd:
            evt.name     = video ? appStrings().act_CutEnd : appStrings().act_TrimEnd
            evt.icon     = main.icon(.TimelineEnd)
            evt.disabled = not timed or trimTime <= capture!.trimStart()

        case .KeepAll:
            evt.name     = appStrings().act_KeepAll
            evt.icon     = main.theme().icon(.History)
            evt.disabled = not timed or not capture!.isTrimmed()
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = main.getCapture()
        if not capture or not capture.isTimed()
        {
            return true
        }

        switch cxt.id
        {
        case .Play:
            main.timeline?.togglePlay()

        case .PrevFrame, .NextFrame:
            let step = cxt.id == .NextFrame ? 1_s64 : -1_s64
            if capture.media == .Video and main.timeline
            {
                main.timeline.stepVideoFrame(step)
            }
            else
            {
                catch capture.stepFrame(step)
                main.timeline?.invalidate()
            }

        case .SeekBackward, .SeekForward:
            const SeekStep = 10_000_000_s64     // Ten seconds in the timeline's microseconds.
            main.timeline?.seekVideoBy(cxt.id == .SeekForward ? SeekStep : -SeekStep)

        case .ShowFrom:
            capture.setSelectionSpan(start: true)
            main.timeline?.invalidate()

        case .ShowUntil:
            capture.setSelectionSpan(start: false)
            main.timeline?.invalidate()

        case .ShowAlways:
            capture.clearSelectionSpan()
            main.timeline?.invalidate()

        case .TrimStart, .TrimEnd:
            let frame = main.timeline?.navigationFrame(capture) orelse capture.playhead
            let time  = capture.frames?.timeOf(frame) orelse 0
            if cxt.id == .TrimStart and time < capture.trimEnd()
            {
                capture.setTrim(time, capture.timeline.outPoint)
            }
            else if cxt.id == .TrimEnd and time > capture.trimStart()
            {
                capture.setTrim(capture.timeline.inPoint, time)
            }

            main.timeline?.invalidate()

        case .KeepAll:
            capture.setTrim(0, 0)
            main.timeline?.invalidate()
        }

        return true
    }
}
