#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func testSetClipboardImage(width, height: s32)
{
    Clipboard.addImage(Gui.Testing.indexedImage(width, height))
    Swag.require(Clipboard.hasImage())
}

func testResetClipboardToImage()
{
    var image = Image.create(1, 1, .BGRA8)
    image.clear()
    Clipboard.addImage(image)
}

// Copy and Cut go through the clipboard typed-value format (the process-local fake
// under the headless host), then keep the capture undoable after the selected form
// is removed.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testResetClipboardToImage()

    let shape = test-addShape(f.capture, 10, 20, 30, 40)
    shape.kind = .Rectangle
    f.capture.selection.add(0)
    Swag.require(Swag.kindOf(f.capture.forms[0]) == FormShape)

    f.main.sendCommandEvent(ActionCopyPaste.Copy)

    var copiedPayload: CaptureClipboardForms
    Swag.require(Clipboard.getTypedValue(ref copiedPayload, #typeof(CaptureClipboardForms)))
    Swag.require(copiedPayload.forms.count == 1)
    Swag.require(copiedPayload.forms[0].kind == .Shape)
    Swag.require(copiedPayload.forms[0].shape.kind == .Rectangle)
    Swag.require(copiedPayload.forms[0].shape.x == 10)
    Swag.require(copiedPayload.forms[0].shape.y == 20)
    Swag.require(copiedPayload.forms[0].shape.w == 30)
    Swag.require(copiedPayload.forms[0].shape.h == 40)

    f.main.sendCommandEvent(ActionCopyPaste.Cut)
    Swag.require(f.capture.forms.count == 0)
    Swag.require(f.capture.selection.count == 0)
    Swag.require(f.capture.canUndo())

    var cutPayload: CaptureClipboardForms
    Swag.require(Clipboard.getTypedValue(ref cutPayload, #typeof(CaptureClipboardForms)))
    Swag.require(cutPayload.forms.count == 1)
    Swag.require(cutPayload.forms[0].kind == .Shape)

    f.capture.undo()
    Swag.require(f.capture.forms.count == 1)
    Swag.require(f.capture.selection.count == 1)
    Swag.require(f.capture.selection[0] == 0)
}

// Paste consumes typed Swag Capture forms from the clipboard and owns them through
// the normal CreateForm undo command.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testResetClipboardToImage()

    let shape = test-addShape(f.capture, 12, 14, 20, 18)
    shape.kind = .RoundRectangle
    f.capture.selection.add(0)
    f.main.sendCommandEvent(ActionCopyPaste.Copy)

    f.capture.paintRect = Math.Rectangle{0, 0, f.capture.width, f.capture.height}
    f.capture.selection.clear()
    f.main.sendCommandEvent(ActionCopyPaste.Paste)

    Swag.require(f.capture.forms.count == 2)
    Swag.require(f.capture.selection.count == 1)
    Swag.require(f.capture.selection[0] == 1)
    Swag.require(Swag.kindOf(f.capture.forms[1]) == FormShape)
    Swag.require(assume cast(*FormShape, f.capture.forms[1]).kind == .RoundRectangle)

    f.capture.undo()
    Swag.require(f.capture.forms.count == 1)

    f.capture.redo()
    Swag.require(f.capture.forms.count == 2)
}

// Copying an image with another annotation keeps the typed forms and the ordinary bitmap.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    let image = test-addImage(f.capture, 3, 4, 12, 10)
    image.image = Gui.Testing.indexedImage(12, 10)
    discard test-addShape(f.capture, 6, 8, 24, 20)
    f.capture.selection.add(0)
    f.capture.selection.add(1)
    f.main.sendCommandEvent(ActionCopyPaste.Copy)

    var payload: CaptureClipboardForms
    Swag.require(Clipboard.hasImage())
    Swag.require(Clipboard.getTypedValue(ref payload, CaptureClipboardForms))
    Swag.require(payload.forms.count == 2)
    Swag.require(payload.forms[0].kind == .Image and payload.forms[1].kind == .Shape)
    Swag.require(Slice.equals(payload.forms[0].image.image.pixels.toSlice(), image.image.pixels.toSlice()))
}

// Image clipboard paths are covered both as a whole-capture copy and as paste
// targets: a new image form, then replacing the inside image of an existing one.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)
    testResetClipboardToImage()

    f.capture.width   = 40
    f.capture.height  = 24
    f.capture.backImg = Gui.Testing.indexedImage(40, 24)
    f.main.sendCommandEvent(ActionCopyPaste.CopyAsImage)

    let copiedImage = Clipboard.getImage()
    Swag.require(copiedImage.isValid())
    Swag.require(copiedImage.width == 40)
    Swag.require(copiedImage.height == 24)

    testSetClipboardImage(11, 7)
    f.capture.paintRect = Math.Rectangle{0, 0, f.capture.width, f.capture.height}
    f.main.sendCommandEvent(ActionCopyPaste.Paste)

    Swag.require(f.capture.forms.count == 1)
    Swag.require(Swag.kindOf(f.capture.forms[0]) == FormImage)
    let pastedImage = assume cast(*FormImage, f.capture.forms[0])
    Swag.require(pastedImage.kind == .Image)
    Swag.require(pastedImage.image.isValid())
    Swag.require(pastedImage.image.width == 11)
    Swag.require(pastedImage.image.height == 7)

    f.capture.undo()
    Swag.require(f.capture.forms.count == 0)

    with let target = test-addImage(f.capture, 3, 4, 12, 10)
    {
        .kind  = .Image
        .image = Gui.Testing.indexedImage(2, 2)
    }

    f.capture.selection.add(0)

    testSetClipboardImage(6, 5)
    f.main.sendCommandEvent(ActionCopyPaste.PasteImageInside)
    Swag.require(target.image.width == 6)
    Swag.require(target.image.height == 5)
    Swag.require(f.capture.canUndo())

    f.capture.undo()
    Swag.require(target.image.width == 2)
    Swag.require(target.image.height == 2)
}
