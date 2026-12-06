#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Duplicate an annotated capture, rename the copy, then delete only that copy.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main     = journey.main
    var original = journey.newCapture()
    let capture  = unwrap main.editWnd.getCapture()
    capture.title = "Original"
    journey.drawForm(ActionToolMode.Arrow, .Arrow, {5, 5}, {45, 30})
    capture.linkedImage = Path.combine(journey.root, "linked.png")
    Swag.require(capture.changed, "the active duplicate must include unsaved editor changes")

    main.sendCommandEvent(ActionFile.DupCapture)
    journey.waitFor("active duplicate written", func|main|()->bool => main.duplicateJob == null and g_Library.files.count == 2)
    journey.openLibrary(2)
    var copy: maybe *LibraryItem
    for item in main.libWnd.view.items where item.fi.fullName != original
    {
        copy = item
    }

    Swag.require(copy != null)
    main.libWnd.view.openItem(copy)
    journey.waitFor("duplicate opened", func|main, ref original|()->bool
    {
        let opened = main.editWnd.getCapture()
        return not main.libraryMode and opened and opened.file != original and opened.forms.count == 1
    })

    let duplicated = unwrap main.editWnd.getCapture()
    Swag.require(duplicated.linkedImage.isEmpty(), "a duplicate must not keep the original external link")
    var duplicatePath = String.from(duplicated.file)
    var answered: bool
    let app = journey.app
    defer app.sigFrame.clear()
    app.sigFrame += func|app, answered = ref answered|(_)
    {
        if deref answered or app.surfaces.count < 2
        {
            return
        }

        let dialog = assume cast(*EditDlg, app.surfaces.back().view())
        dialog.edit!.setText("Reviewed copy")
        deref answered = true
        Swag.require(dialog.closeWithResult(Dialog.BtnOk))
    }

    main.sendCommandEvent(ActionFile.RenameCapture)
    Swag.require(answered)
    journey.waitFor("copy renamed", func|main|()->bool => main.editWnd.getCapture()!.title == "Reviewed copy")

    journey.confirmCommand(ActionFile.DeleteCapture, Dialog.BtnYes)
    journey.waitFor("copy removed", func|ref duplicatePath|()->bool => not File.exists(duplicatePath))
    Swag.require(File.exists(original))
    journey.openLibrary(1)
    Swag.require(main.libWnd.view.items[0].fi.fullName == original)
}
