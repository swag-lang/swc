#global private

using Core, Gui, Pixel, Viewers.DiskUsage

func renderVolumePicker(host: *Testing.HeadlessHost, owner: *ViewerWindow, volumes: [..] const String, initial, expected: string)->Image
{
    var image: Image
    let multiple = volumes.count > 1
    host.app.sigFrame += func|host, ref image, multiple|(_)
    {
        for surface in host.app.surfaces where not surface.isHidden
        {
            if surface.view() is FormDlg as dialog
            {
                Swag.require(not image.isValid(), "Enter did not confirm the volume picker")
                let field = dialog.form.rows[0].field
                if multiple
                {
                    let list = expect cast(*ListCtrl, field)
                    Swag.require(list.focusIndex == 1 and list.isLineSelected(1))
                    host.keyPress(.Down)
                    Swag.require(list.focusIndex == 2 and list.isLineSelected(2))
                }
                else
                {
                    Swag.require(field is Label)
                }

                image = host.renderSurface(surface)
                host.keyPress(.Return)
                return
            }
        }
    }

    let path = chooseLocationVolume(owner, volumes, initial, texts().ui_Choose, texts().ui_Name)
    host.app.sigFrame.clear()
    Swag.require(path == expected and image.isValid())
    return image
}

// A single volume needs only its name and the default action.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let volume: String = #raw "C:\"
    let image = renderVolumePicker(ref host, workspace.primary, [volume], "", volume)
    Pixel.Testing.assertImageGolden(ref image, "diskusage.volume.single.encre")
}

// The volume list preselects the current volume, and arrows followed by Enter choose another.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, dpiScale: 1.25)
    defer host.shutdown()
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    let volumes: [3] String = [#raw "C:\", #raw "D:\", #raw "E:\"]
    let image = renderVolumePicker(ref host, workspace.primary, volumes, #raw "D:\Projects", volumes[2])
    Pixel.Testing.assertImageGolden(ref image, "diskusage.volume.list.paper")
}
