#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// A message made of one run that wrapping cannot break, which is what a path or a URL is.
func unbreakableMessage()->String
{
    var result: #returntype
    result = "This will overwrite the original image.\n<i>Z:"
    for 8
    {
        result += "\\a-very-long-and-unbreakable-directory-name"
    }

    result += "\\picture.png</i>"
    return result
}

// Every standard message action returns the button the reader chose from a real modal surface.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 500)

    host.clickModalButtonWhenShown(Dialog.BtnOk)
    MessageDlg.ok(ref host.surface, "The operation is complete.")
    Swag.require(host.autoHandled)

    host.clickModalButtonWhenShown(Dialog.BtnOk)
    let okCancel = MessageDlg.okCancel(ref host.surface, "Save the changes?")
    Swag.require(host.autoHandled and okCancel == Dialog.BtnOk)

    host.clickModalButtonWhenShown(Dialog.BtnYes)
    let yesNo = MessageDlg.yesNo(ref host.surface, "Continue?")
    Swag.require(host.autoHandled and yesNo == Dialog.BtnYes)

    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    let yesNoCancel = MessageDlg.yesNoCancel(ref host.surface, "Save the changes?")
    Swag.require(host.autoHandled and yesNoCancel == Dialog.BtnCancel)

    host.clickModalButtonWhenShown(Dialog.BtnNo)
    let confirmation = MessageDlg.confirm(ref host.surface, "The file could not be found.", "Remove it from the history?")
    Swag.require(host.autoHandled and confirmation == Dialog.BtnNo)
}

// A box is bounded by its maximum width, whatever the message is made of.
//
// Word wrapping has nothing to break a run carrying no space on, so a box holding a path measured
// that path on one line and opened as wide as it: a modal wider than the display, with its own
// actions off the side of it. The message is cut with an ellipsis instead.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 400)

    let message  = unbreakableMessage()
    with let dlg = MessageDlg.create(ref host.surface, message.toString(), {markupMessage: true})
    {
        .addButton("Ok", Dialog.BtnOk, true)
    }

    Swag.require(dlg.label.textHorizontalAlignment == .Left)
    Swag.require(dlg.contentView != null)
    Swag.require(dlg.label.parent!.parent == dlg.contentView)

    // The box sizes itself as it opens, so its rectangle is read from inside the modal loop.
    var width = 0_f32
    host.app.sigFrame += func|host = ref host, dlg, width = ref width|(_)
    {
        if deref width != 0
        {
            return
        }

        deref width = dlg.surface!.position.width
        let modalButtonClicked = host.clickModalButton(Dialog.BtnOk)
        Swag.require(modalButtonClicked)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnOk)

    // The message runs several times the width of the host; the box it opened does not.
    Swag.require(width != 0)
    Swag.require(width <= 700)
}

// A box nobody is going to answer fails the test at once, naming its title and its message,
// instead of spinning until the run times out. The host stands where it stood before the box,
// and a box the test does answer is left alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 400)

    let before = host.app.timing.frameCount
    let caught = Swag.catchPanic(func|host = ref host|() { MessageDlg.error(ref host.surface, "The file is gone") })
    Swag.require(caught.raised)
    Swag.require(host.app.timing.frameCount - before <= 2)

    let text = caught.message()
    Swag.require(Utf8.contains(text, strings().dlg_ErrorTitle))
    Swag.require(Utf8.contains(text, "The file is gone"))
    Swag.require(host.app.modalSurfaces.isEmpty() and host.app.inModalLoop == 0)
    Swag.require(not host.surface.isDisabled)

    // Armed, the same box is answered.
    host.clickModalButtonWhenShown(Dialog.BtnOk)
    MessageDlg.error(ref host.surface, "The file is gone")
    Swag.require(host.autoHandled)
}
