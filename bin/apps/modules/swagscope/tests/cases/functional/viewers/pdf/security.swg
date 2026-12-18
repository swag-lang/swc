#global private

using Core, Gui, Gui.Testing, Viewers

#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    let path   = scopeTestFixturePath("pdf/password-r6.pdf")
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)

    let viewer = expect cast(*PdfDocument.Panel, window.currentView)
    Swag.require(host.autoHandled and viewer.unlockButton!.isVisible())
    Swag.require(viewer.pdfView.pageCount() == 0)

    var attempts: u64
    host.app.sigFrame += func|host = ref host, ref attempts|(app)
    {
        for surface in app.surfaces where not surface.isHidden
        {
            if surface.view() is FormDlg as dialog where dialog.form.rows.count == 1
            {
                let field = expect cast(*PasswordEdit, dialog.form.rows[0].field)
                let value = attempts == 0 ? "wrong" : "scope-test"
                attempts += 1
                Swag.require(attempts <= 2)
                field.setFocus()
                for byte in value
                {
                    host.sendRune(Input.Key.A, cast(rune, byte))
                }

                Swag.require(dialog.closeWithResult(Dialog.BtnOk))
                return
            }
        }
    }

    defer host.app.sigFrame.clear()
    host.clickWnd(unwrap viewer.unlockButton)
    completeQueuedViewerFile(ref host, window)

    Swag.require(attempts == 2 and viewer.pdfView.pageCount() == 2 and not viewer.locked!.isLocallyVisible())
    let matches = viewer.pdfView.findTextMatches("second page")
    Swag.require(matches.count == 1 and matches[0].pageIndex == 1)
}
