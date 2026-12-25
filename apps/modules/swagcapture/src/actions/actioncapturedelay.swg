using Gui, Core

// The commands that choose how many seconds a capture waits before it is taken.
struct ActionCaptureDelay {}

impl ActionCaptureDelay
{
    const CommandPrefix = "capture.delay."

    const Delay   = "capture.delay.delay"
    const Delay0  = "capture.delay.delay0"
    const Delay3  = "capture.delay.delay3"
    const Delay5  = "capture.delay.delay5"
    const Delay10 = "capture.delay.delay10"
}

// One wait the capture menu offers, with its command and glyph.
struct CaptureDelayChoice
{
    seconds: s32
    id:      WndId
    icon:    CaptureIcons
}

// The waits the capture menu offers. Any other number can still be set in the options, and the
// menu names it all the same.
const CaptureDelays: [4] CaptureDelayChoice = [{0, ActionCaptureDelay.Delay0, .Capture},
                                               {3, ActionCaptureDelay.Delay3, .Delay3},
                                               {5, ActionCaptureDelay.Delay5, .Delay5},
                                               {10, ActionCaptureDelay.Delay10, .Delay10}]

// Returns the words naming a wait of `seconds`: "No Delay", or "5 Seconds".
func captureDelayName(seconds: s32)->String
{
    if seconds <= 0
    {
        return appStrings().act_NoDelay
    }

    return MainWnd.countWords(appStrings().count_Seconds, cast(u64, seconds))
}

impl IActionUI for ActionCaptureDelay
{
    acceptOwnCmdIds()

    // The menu entry names the wait in force. Each choice has its own glyph and the selected
    // delay is checked.
    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main  = mainWndOf(cxt)
        let delay = main.captureOptions.delay
        if cxt.id == ActionCaptureDelay.Delay
        {
            evt.updatedFields |= .Icon | .Name
            evt.icon = cxt.wnd!.theme().icon(.HourGlass)
            evt.name = delay == 0 ? appStrings().act_DelayBefore : Format.toString(appStrings().act_DelayDuration, captureDelayName(delay))
            return true
        }

        for choice in CaptureDelays where choice.id == cxt.id
        {
            evt.updatedFields |= .Icon | .Name | .Checked | .RenderingHint
            evt.icon          = main.icon(choice.icon)
            evt.renderingHint = .ExclusiveGroup
            evt.name          = captureDelayName(choice.seconds)
            evt.checked       = delay == choice.seconds
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        for choice in CaptureDelays where choice.id == cxt.id
        {
            main.captureOptions.delay = choice.seconds
        }

        return true
    }
}
