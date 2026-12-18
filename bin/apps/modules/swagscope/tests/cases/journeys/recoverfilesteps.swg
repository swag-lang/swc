#global private

using Core, Gui

// Keep queued file steps with their own pane, recover from a removed file, then close during another open.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let workspace = unwrap journey.window.workspace
    let first     = journey.copyData("txt/sample.txt", "Left/01-Notes.txt")
    let missing   = journey.copyData("txt/sample.txt", "Left/02-Removed.txt")
    let skipped   = journey.copyData("pdf/sample.pdf", "Left/03-Reference.pdf")
    let last      = journey.copyData("csv/sample.csv", "Left/04-Table.csv")
    let other     = journey.copyData("txt/sample.txt", "Right/01-Letter.txt")
    let otherNext = journey.copyData("txt/comprehensive.txt", "Right/02-Letter.txt")
    workspace.openScene([first, other], .SideBySide, manual: true)
    let scene = unwrap workspace.scene()
    let left  = unwrap scene.views[0].document
    let right = unwrap scene.views[1].document
    journey.waitForFile(first, left)
    journey.waitForFile(other, right)
    expect File.delete(missing)

    workspace.selectView(0)
    let outgoing = left.currentView
    left.sendCommandEvent(ViewerCommands.NextFile)

    // Let the real classification worker start without delivering its completion to the window.
    left.continueStartup()
    Swag.require(left.choiceLoad.started and left.desiredFile() == missing)
    left.sendCommandEvent(ViewerCommands.NextFile)
    Swag.require(left.desiredFile() == skipped)
    left.sendCommandEvent(ViewerCommands.PreviousFile)
    Swag.require(left.desiredFile() == missing and left.currentFile == first and left.currentView == outgoing)

    workspace.selectView(1)
    right.sendCommandEvent(ViewerCommands.NextFile)
    journey.waitForFile(otherNext, right)
    journey.waitFor("removed file reported in its original pane", func|left, path = missing.toString()|()->bool =>
                    left.currentFile == path and
                    left.currentView is ViewerErrorView and
                    not left.hasFileRequest())
    let failure = assume cast(*ViewerErrorView, left.currentView)
    Swag.require(failure.reasonLabel.text() == appStrings().ui_FailureNotFound)
    Swag.require(workspace.activeDocument() == right and right.currentFile == otherNext)
    Swag.require(not workspace.primary.recent.contains(skipped) and not workspace.primary.recent.contains(missing))

    workspace.selectView(0)
    let steps = left.readingLine.fileSteps
    Swag.require(steps.previous.isEnabled() and steps.next.isEnabled() and steps.ordinal.text() == "2 / 4")
    left.sendCommandEvent(ViewerCommands.NextFile)
    left.sendCommandEvent(ViewerCommands.NextFile)
    journey.waitForFile(last, left)
    Swag.require(right.currentFile == otherNext and not workspace.primary.recent.contains(skipped))

    left.sendCommandEvent(ViewerCommands.PreviousFile)
    left.continueStartup()
    Swag.require(left.choiceLoad.started and left.desiredFile() == skipped and left.currentFile == last)
    left.sendCommandEvent(TabCommands.Close)
    journey.waitFor("scene closed and its file requests retired", func|workspace|()->bool =>
                    workspace.scenes.isEmpty() and
                    workspace.retiring.isEmpty() and
                    workspace.primary.home.isLocallyVisible())
    Swag.require(not workspace.primary.hasFileRequest() and not workspace.primary.recent.contains(skipped))
}
