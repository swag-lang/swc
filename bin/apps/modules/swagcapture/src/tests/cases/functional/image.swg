#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Image actions that do not open dialogs mutate the backing image in memory and
// remain undoable through the normal action path.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 4
    f.capture.height  = 3
    f.capture.backImg = Gui.Testing.indexedImage(4, 3)

    let before00 = f.capture.backImg.pixelColor(0, 0)
    let before30 = f.capture.backImg.pixelColor(3, 0)
    let before02 = f.capture.backImg.pixelColor(0, 2)

    f.main.sendCommandEvent(ActionImage.MirrorImage)
    Swag.require(f.capture.backImg.pixelColor(0, 0).argb == before30.argb)
    f.capture.undo()
    Swag.require(f.capture.backImg.pixelColor(0, 0).argb == before00.argb)

    f.main.sendCommandEvent(ActionImage.FlipImage)
    Swag.require(f.capture.backImg.pixelColor(0, 0).argb == before02.argb)
    f.capture.undo()
    Swag.require(f.capture.backImg.pixelColor(0, 0).argb == before00.argb)
}

// Rotation and explicit resize update both the image and the capture dimensions
// through serial undo groups.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 30
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(30, 20)

    f.main.sendCommandEvent(ActionImage.RotateImageRight)
    Swag.require(f.capture.backImg.width == 20)
    Swag.require(f.capture.backImg.height == 30)
    Swag.require(f.capture.width == 20)
    Swag.require(f.capture.height == 30)
    Swag.require(f.capture.canUndo())

    f.capture.undo()
    Swag.require(f.capture.backImg.width == 30)
    Swag.require(f.capture.backImg.height == 20)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)

    f.main.sendCommandEvent(ActionImage.RotateImageLeft)
    Swag.require(f.capture.backImg.width == 20)
    Swag.require(f.capture.backImg.height == 30)
    Swag.require(f.capture.width == 20)
    Swag.require(f.capture.height == 30)
    Swag.require(f.capture.canUndo())

    f.capture.undo()
    Swag.require(f.capture.backImg.width == 30)
    Swag.require(f.capture.backImg.height == 20)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)

    g_KeepRatio = false
    f.gui.clickModalButtonWhenShown(Dialog.BtnOk)
    f.gui.withModalEdit("Width", "40")
    f.gui.withModalEdit("Height", "28")

    f.main.sendCommandEvent(ActionImage.ResizeImage)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.capture.backImg.width == 40)
    Swag.require(f.capture.backImg.height == 28)
    Swag.require(f.capture.width == 40)
    Swag.require(f.capture.height == 28)

    f.capture.undo()
    Swag.require(f.capture.backImg.width == 30)
    Swag.require(f.capture.backImg.height == 20)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)
}

// With the ratio kept, the resize box gives the other side the nearest whole size.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 300
    f.capture.height  = 200
    f.capture.backImg = Gui.Testing.indexedImage(300, 200)

    let keepRatio = g_KeepRatio
    defer g_KeepRatio = keepRatio
    g_KeepRatio = true
    f.gui.clickModalButtonWhenShown(Dialog.BtnOk)
    f.gui.withModalEdit("Width", "100")
    f.main.sendCommandEvent(ActionImage.ResizeImage)
    f.gui.pump()

    Swag.require(f.gui.autoHandled)
    Swag.require(f.capture.width == 100 and f.capture.height == 67)
}

// Dialog-backed image actions can now run through a real headless modal surface.
// The frame callback supplies the dialog result deterministically; no OS dialog or
// filesystem interaction is involved.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 30
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(30, 20)

    g_ResizeMode = 1
    var modalFrames: u32
    var didClick:    bool
    f.gui.app.sigFrame += func|host = ref f.gui, frames = ref modalFrames, didClick = ref didClick|(_)
    {
        deref frames += 1
        g_Width      = 42
        g_Height     = 27
        if not deref didClick
        {
            let modalButtonClicked = host.clickModalButton(Dialog.BtnOk)
            Swag.require(modalButtonClicked)
            deref didClick = true
        }
    }

    f.main.sendCommandEvent(ActionImage.ExpandCapture)
    f.gui.pump()

    Swag.require(f.gui.openedSurfaceCount() == 0)
    Swag.require(modalFrames == 1)
    Swag.require(didClick)
    Swag.require(f.capture.width == 42)
    Swag.require(f.capture.height == 27)
    Swag.require(f.capture.backImagePos.x == 0)
    Swag.require(f.capture.backImagePos.y == 0)
    Swag.require(f.capture.canUndo())

    f.capture.undo()
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)
}

// An expansion grows away from a near anchor, evenly around a centered one, and toward a far one.
#test
{
    let near   = anchorSplit(10, 0)
    let center = anchorSplit(10, 1)
    let far    = anchorSplit(10, 2)
    Swag.require(near.before == 0 and near.after == 10)
    Swag.require(center.before == 5 and center.after == 5)
    Swag.require(far.before == 10 and far.after == 0)
}

// Expand Image uses the same modal resize dialog but only grows the backing
// bitmap; the capture canvas dimensions stay unchanged.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 30
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(30, 20)

    g_ResizeMode = 1
    var didClick: bool
    f.gui.app.sigFrame += func|host = ref f.gui, didClick = ref didClick|(_)
    {
        g_Width  = 42
        g_Height = 27
        if not deref didClick
        {
            let modalButtonClicked = host.clickModalButton(Dialog.BtnOk)
            Swag.require(modalButtonClicked)
            deref didClick = true
        }
    }

    f.main.sendCommandEvent(ActionImage.ExpandImage)
    f.gui.pump()

    Swag.require(didClick)
    Swag.require(f.capture.backImg.width == 42)
    Swag.require(f.capture.backImg.height == 27)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)
    Swag.require(f.capture.canUndo())

    f.capture.undo()
    Swag.require(f.capture.backImg.width == 30)
    Swag.require(f.capture.backImg.height == 20)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)
}

// A grab across two 2560-wide monitors is 5120 wide, and the canvas of such a capture still
// expands.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 5120
    f.capture.height  = 1440
    f.capture.backImg = Image.create(5120, 1440, .BGRA8)

    let resizeMode = g_ResizeMode
    defer g_ResizeMode = resizeMode
    g_ResizeMode       = 1
    f.gui.app.sigFrame += func|host = ref f.gui|(_)
    {
        g_Width  = 5160
        g_Height = 1440
        discard host.clickModalButton(Dialog.BtnOk)
    }

    f.main.sendCommandEvent(ActionImage.ExpandCapture)
    f.gui.pump()
    Swag.require(f.capture.width == 5160 and f.capture.height == 1440)
}

// Centred, an expansion by an odd number of pixels gives the odd one to the right and the bottom:
// the image and the canvas take exactly the size asked for.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 30
    f.capture.height  = 20
    f.capture.backImg = Gui.Testing.indexedImage(30, 20)

    let split = anchorSplit(11, 1)
    Swag.require(split.before == 5 and split.after == 6)
    let shrink = anchorSplit(-7, 1)
    Swag.require(shrink.before + shrink.after == -7)

    let resizeMode = g_ResizeMode
    defer g_ResizeMode = resizeMode
    g_ResizeMode       = 5
    f.gui.app.sigFrame += func|host = ref f.gui|(_)
    {
        g_Width  = 41
        g_Height = 27
        discard host.clickModalButton(Dialog.BtnOk)
    }

    f.main.sendCommandEvent(ActionImage.ExpandImage)
    f.gui.pump()
    Swag.require(f.capture.backImg.width == 41 and f.capture.backImg.height == 27)

    f.main.sendCommandEvent(ActionImage.ExpandCapture)
    f.gui.pump()
    Swag.require(f.capture.width == 41 and f.capture.height == 27)
}

// Trim Capture finds the opaque pixels of the image: the canvas shrinks to the box they cover, and
// a part of the image outside the canvas does not count.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 100
    f.capture.height  = 80
    f.capture.backImg = Image.create(40, 20, .BGRA8)
    f.capture.backImg.fill(Argb.Red)
    f.capture.backImagePos = {-10, 30}

    f.main.sendCommandEvent(ActionImage.TrimCapture)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 20)

    f.capture.undo()
    Swag.require(f.capture.width == 100)
    Swag.require(f.capture.height == 80)
}

// Trim Capture can be exercised entirely in memory: it crops to visible content,
// removes out-of-canvas forms, crops the backing image and can be undone.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 100
    f.capture.height  = 80
    f.capture.backImg = Image.create(100, 80, .BGRA8)
    f.capture.backImg.fill(Argb.Zero)

    let inside = test-addShape(f.capture, 10, 15, 30, 25)
    discard test-addShape(f.capture, 150, 150, 20, 20)

    f.main.sendCommandEvent(ActionImage.TrimCapture)
    Swag.require(f.capture.forms.count == 1)
    Swag.require(f.capture.forms[0].buffer == inside)
    Swag.require(f.capture.width == 30)
    Swag.require(f.capture.height == 25)
    Gui.Testing.assertRect(inside.IForm.boundRect(), 0, 0, 30, 25)
    Swag.require(f.capture.backImg.width == 30)
    Swag.require(f.capture.backImg.height == 25)

    f.capture.undo()
    Swag.require(f.capture.forms.count == 2)
    Swag.require(f.capture.width == 100)
    Swag.require(f.capture.height == 80)
    Gui.Testing.assertRect(inside.IForm.boundRect(), 10, 15, 30, 25)
    Swag.require(f.capture.backImg.width == 100)
    Swag.require(f.capture.backImg.height == 80)
}

// Trimming keeps the part of a form the canvas shows when the form crosses an edge, and a form
// wholly outside, which it removes, widens nothing.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.capture.width   = 400
    f.capture.height  = 300
    f.capture.backImg = Image.create(400, 300, .BGRA8)
    f.capture.backImg.fill(Argb.Zero)

    let across = test-addShape(f.capture, -20, 50, 100, 40)
    let inside = test-addShape(f.capture, 200, 100, 50, 50)
    discard test-addShape(f.capture, 300, -100, 20, 20)

    f.main.sendCommandEvent(ActionImage.TrimCapture)
    Swag.require(f.capture.forms.count == 2)
    Swag.require(f.capture.width == 250)
    Swag.require(f.capture.height == 100)
    Gui.Testing.assertRect(across.IForm.boundRect(), -20, 0, 100, 40)
    Gui.Testing.assertRect(inside.IForm.boundRect(), 200, 50, 50, 50)
    Swag.require(f.capture.backImg.width == 250 and f.capture.backImg.height == 100)

    f.capture.undo()
    Swag.require(f.capture.forms.count == 3)
    Swag.require(f.capture.width == 400 and f.capture.height == 300)
}
