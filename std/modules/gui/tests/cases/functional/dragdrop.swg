#global private

using Swag, Core

// A window that records the gesture and claims every payload it is offered.
internal struct DropCatcher
{
    using wnd: Wnd

    enters, leaves, overs, drops: u32
    lastFiles: Array!{String}
    lastText:  String
    claim = true
}

impl IWnd for DropCatcher
{
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        if not .claim
        {
            evt.accepted = false
            return
        }

        switch evt.kind
        {
        case .Enter:
            .enters += 1

        case .Leave:
            .leaves += 1

        case .Over:
            .overs += 1

        case .Drop:
            .drops += 1
            .lastFiles.clear()
            .lastFiles.add(evt.data.files.toSlice())
            .lastText = evt.data.text
        }

        evt.effect = pickDropEffect(evt.allowed, evt.modifiers)
    }
}

// Creates a claiming `DropCatcher` inside `parent`, at `rect`.
internal func makeCatcher(parent: *Wnd, rect: Math.Rectangle)->*DropCatcher => Wnd.create!{DropCatcher}(parent, rect)

// The wash follows the full target and the painted invitation keeps its contrast in both palettes.
#test
{
    for light in [false, true]
    {
        var host: Testing.HeadlessHost
        host.setup(320, 200)
        if light
        {
            host.theme.setLight()
            host.theme.metrics.surfaceWnd_ShadowSize   = 0
            host.theme.metrics.surfaceWnd_CornerRadius = 0
            host.notify(.ThemeChanged)
        }

        let parent = makeCatcher(ref host.root, {0, 0, 320, 200})
        parent.padding = {24, 32, 24, 16}
        let highlight = FileDropHighlight.create(parent, "Drop a file")
        highlight.showTarget(true)
        parent.applyLayout()
        Swag.require(highlight.position == parent.clientRect())

        // The invitation keeps its contrast on a ground of its own.
        let image = host.renderSettled()
        let chip  = Math.Rectangle{120, 86, 80, 28}
        let fill  = image.pixelColor(160, 90)
        var contrast: f32
        for y in cast(s32, chip.y) until cast(s32, chip.bottom())
        {
            for x in cast(s32, chip.x) until cast(s32, chip.right())
            {
                contrast = Math.max(contrast, image.pixelColor(x, y).contrastRatio(fill))
            }
        }

        Swag.require(highlight.label == "Drop a file" and contrast >= 4.5)

        highlight.leave()
        Swag.require(not highlight.isLocallyVisible())
        let baseline = host.renderSettled()
        let cell     = Math.Rectangle{20, 25, 100, 80}
        highlight.showTargetIn(cell)
        let marked = host.renderSettled()
        Swag.require(highlight.target == cell and highlight.label.isEmpty())
        Swag.require(marked.pixelColor(70, 60) != baseline.pixelColor(70, 60))
        Swag.require(marked.pixelColor(200, 60) == baseline.pixelColor(200, 60))

        highlight.showTarget(true)
        parent.resize(280, 180)
        Swag.require(highlight.position == parent.clientRect() and highlight.target == parent.clientRect())
    }
}

// The wash glides inside one area, fades between two areas, and comes back from what is on screen.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.setReducedMotion(false)
    let highlight = FileDropHighlight.create(ref host.root, "")
    let left      = Math.Rectangle{0, 0, 160, 200}
    let right     = Math.Rectangle{160, 0, 160, 200}
    let half      = Math.Rectangle{0, 0, 80, 200}
    highlight.aim(left, left)
    host.finishAnimations()
    Swag.require(highlight.shown == left and highlight.shownAlpha == 1)

    highlight.aim(left, half)
    host.advanceAnimations(0.05)
    Swag.require(highlight.shown.width > half.width and highlight.shown.width < left.width)
    host.finishAnimations()
    Swag.require(highlight.shown == half)

    highlight.aim(right, right)
    Swag.require(highlight.shown == right and highlight.ghost == half and highlight.ghostAlpha == 1)
    host.finishAnimations()
    Swag.require(highlight.ghostAlpha == 0 and highlight.shownAlpha == 1)

    // A drag that passes to another control leaves and comes back at once.
    highlight.leave()
    highlight.aim(right, right)
    Swag.require(highlight.isLocallyVisible() and highlight.presentationOpacity == 1 and highlight.shownAlpha == 1)
}

// A drop reaches the window under the pointer, with the payload it carries.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 100, 100})
    let effect  = host.dropFiles({50, 50}, ["c:/tmp/one.txt"])

    Swag.require(effect == .Copy)
    Swag.require(catcher.drops == 1)
    Swag.require(catcher.lastFiles.count == 1)
    Swag.require(catcher.lastFiles[0] == "c:/tmp/one.txt")
}

// Entering and leaving are derived from the position, once each.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 80, 80})

    discard host.dragFilesOver({50, 50}, ["c:/tmp/one.txt"])
    discard host.dragFilesOver({60, 60}, ["c:/tmp/one.txt"])
    Swag.require(catcher.enters == 1)
    Swag.require(catcher.overs == 2)
    Swag.require(catcher.leaves == 0)

    // Moving outside the window leaves it, and moving back enters it again.
    discard host.dragFilesOver({150, 150}, ["c:/tmp/one.txt"])
    Swag.require(catcher.leaves == 1)
    discard host.dragFilesOver({50, 50}, ["c:/tmp/one.txt"])
    Swag.require(catcher.enters == 2)
}

// A cancelled gesture still tells the window it was left, so a highlight is never stuck on.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 80, 80})
    discard host.dragFilesOver({50, 50}, ["c:/tmp/one.txt"])
    host.cancelDrag()

    Swag.require(catcher.enters == 1)
    Swag.require(catcher.leaves == 1)
    Swag.require(catcher.drops == 0)
}

// A drop is followed by a leave, whatever the target answered.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 80, 80})
    discard host.dropFiles({50, 50}, ["c:/tmp/one.txt"])

    Swag.require(catcher.drops == 1)
    Swag.require(catcher.leaves == 1)
}

// A window destroyed while a drag hovers it leaves nothing behind for the next move to follow.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 80, 80})
    discard host.dragFilesOver({50, 50}, ["c:/tmp/one.txt"])
    Swag.require(host.app.dragEnterWnd == cast(maybe *Wnd, catcher))

    catcher.destroy()
    host.pump()
    Swag.require(host.app.dragEnterWnd == null)

    // The gesture goes on over what is left, which is nothing that takes a drop.
    let effect = host.dropFiles({50, 50}, ["c:/tmp/one.txt"])
    Swag.require(effect == .None)
}

// A window that declines lets the gesture bubble to its parent.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let outer = makeCatcher(ref host.root, {10, 10, 150, 150})
    let inner = makeCatcher(outer, {10, 10, 50, 50})
    inner.claim = false

    let effect = host.dropFiles({40, 40}, ["c:/tmp/one.txt"])
    Swag.require(effect == .Copy)
    Swag.require(inner.drops == 0)
    Swag.require(outer.drops == 1)
}

// The target answers within what the source allows, and the modifiers pick among them.
#test
{
    Swag.require(pickDropEffect(DropEffect.Copy | .Move, .None) == .Copy)
    Swag.require(pickDropEffect(DropEffect.Copy | .Move, .Shift) == .Move)
    Swag.require(pickDropEffect(DropEffect.Copy | .Move, .Control) == .Copy)
    Swag.require(pickDropEffect(DropEffect.Copy | .Link, Input.KeyModifiers.Control | .Shift) == .Link)

    // A modifier naming an effect the source refuses falls back to what it does offer.
    Swag.require(pickDropEffect(.Copy, .Shift) == .Copy)

    // Nothing offered stays nothing, and a lone effect is taken with no modifier held.
    Swag.require(pickDropEffect(.None, .None) == .None)
    Swag.require(pickDropEffect(.Link, .None) == .Link)
}

// A payload a source builds reads back through the same accessors a target uses.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    var data: DragData
    Swag.require(not data.hasFiles() and not data.hasText() and not data.hasImage())

    data.addFile("c:/tmp/one.png")
    data.setText("beside it")
    var source = Testing.indexedImage(5, 3)
    data.setImage(source)

    Swag.require(data.singleFile() == "c:/tmp/one.png")
    Swag.require(data.text == "beside it")
    Swag.require(data.hasImage())

    // A picture handed in is the one handed back, with no encode-decode round trip in between.
    let held = unwrap data.image()
    Swag.require(held.width == 5 and held.height == 3)

    data.clear()
    Swag.require(not data.hasFiles() and not data.hasText() and not data.hasImage())
    Swag.require(data.image() == null)
}

// A file the payload carries itself is produced when it is read, and only then.
#test
{
    var runs = 0_u32

    var data: DragData
    data.addContent("late.txt", func|ref runs|()
    {
        runs += 1
        return Testing.textBytes("produced")
    })

    // Announcing the gesture costs nothing: the name is there and the bytes are not.
    Swag.require(data.hasContents())
    Swag.require(data.contents.count == 1)
    Swag.require(data.contents[0].name == "late.txt")
    Swag.require(not data.contents[0].isReady())
    Swag.require(runs == 0)

    // The first read pays for it, and every later one is free.
    Swag.require(Testing.bytesAre(data.contentData(0), "produced"))
    Swag.require(runs == 1)
    Swag.require(Testing.bytesAre(data.contentData(0), "produced"))
    Swag.require(runs == 1)
    Swag.require(data.contents[0].isReady())

    data.clear()
    Swag.require(not data.hasContents())
}

// A file whose content is already in hand needs no producer, and reads as ready straight away.
#test
{
    var data: DragData
    data.addContent("now.bin", [1_u8, 2, 3])

    Swag.require(data.contents.count == 1)
    Swag.require(data.contents[0].isReady())

    Swag.require(Slice.equals(data.contentData(0), [1_u8, 2, 3]))
}

// A picture handed to a payload is not encoded until something asks for the encoded form.
#test
{
    var data: DragData
    data.setImage(Testing.indexedImage(6, 4))

    // The payload knows it carries a picture without touching the encoder.
    Swag.require(data.hasImage())
    Swag.require(data.imageBytes.isEmpty())

    let held = unwrap data.image()
    Swag.require(held.width == 6 and held.height == 4)
    Swag.require(data.imageBytes.isEmpty())

    // Asking for the bytes is what pays, and it pays once.
    Swag.require(data.encodedImage().count != 0)
    Swag.require(data.imageEncoded)

    let size = data.imageBytes.count
    Swag.require(data.encodedImage().count == size)
}

// A drag started with no desktop under it, or with nothing to carry, goes nowhere.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 80, 80})

    var empty: DragData
    var effect = catcher.startDrag(ref empty)
    Swag.require(effect == .None)

    var data: DragData
    data.setText("nowhere to go")
    effect = catcher.startDrag(ref data)
    Swag.require(effect == .None)

    // A payload carrying nothing but a file of its own is still something to drag, so this one
    // is refused for the missing desktop rather than for an empty payload.
    var carried: DragData
    carried.addContent("only.txt", cast([..] const u8, "content"))
    effect = catcher.startDrag(ref carried)
    Swag.require(effect == .None)
}

// A drop on nothing is refused without reaching any window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 20, 20})
    let effect  = host.dropFiles({500, 500}, ["c:/tmp/one.txt"])

    Swag.require(effect == .None)
    Swag.require(catcher.drops == 0)
}

// An edit box takes dropped text where the pointer is, and emits its change notification.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)

    let edit    = EditBox.create(ref host.root, "AC", {0, 0, 240, 26})
    var changed = 0_u32
    edit.sigTextChanged += func|ref changed|(_)
    {
        changed += 1
    }

    // The text lands where the pointer is, not where the caret happened to be: the box moved its
    // caret under the payload while it hovered, which is what the reader was looking at.
    let rect = edit.surfaceRect()
    edit.setSelection(0, 0)

    let effect = host.dropText(Math.Point{rect.right() - 2, rect.center().y}, "B")
    Swag.require(effect == .Copy)
    Swag.require(edit.text() == "ACB")
    Swag.require(changed == 1)

    discard host.dropText(Math.Point{rect.x + 2, rect.center().y}, "Z")
    Swag.require(edit.text() == "ZACB")
}

// A read-only edit box refuses every payload.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)

    let edit = EditBox.create(ref host.root, "keep", {0, 0, 240, 26})
    edit.updateFlags(.ReadOnly)

    let effect = host.dropText(edit.surfaceRect().center(), "no")
    Swag.require(effect == .None)
    Swag.require(edit.text() == "keep")
}

// A file replaces the whole content, but only when the box asked for file drops.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)

    let edit = EditBox.create(ref host.root, "", {0, 0, 240, 26})
    let pt   = edit.surfaceRect().center()

    var effect = host.dropFiles(pt, ["c:/tmp/one.vault"])
    Swag.require(effect == .None)
    Swag.require(edit.text() == "")

    edit.updateFlags(.AcceptFileDrop)
    Swag.require(host.dragFilesOver(pt, ["c:/tmp/one.vault"]) == .Copy)
    let highlight = unwrap edit.fileDropHighlight
    Swag.require(highlight.isLocallyVisible())
    host.cancelDrag()
    Swag.require(not highlight.isLocallyVisible())
    effect = host.dropFiles(pt, ["c:/tmp/one.vault"])
    Swag.require(effect == .Copy)
    Swag.require(edit.text() == "c:/tmp/one.vault")

    // Several files name no single value, so the box has nothing to answer.
    effect = host.dropFiles(pt, ["c:/tmp/a.vault", "c:/tmp/b.vault"])
    Swag.require(effect == .None)
    Swag.require(edit.text() == "c:/tmp/one.vault")
}

// An application parents its main window to the surface window, the way `SurfaceWnd.create`
// parents the view it is handed, so that tree is not under the host's `root`. The gesture has to
// reach it all the same, or every pointer helper is blind to the shape a real application builds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.surfaceWnd, {10, 10, 100, 100})
    let effect  = host.dropFiles({50, 50}, ["c:/tmp/one.txt"])

    Swag.require(effect == .Copy)
    Swag.require(catcher.drops == 1)
    Swag.require(catcher.lastFiles.count == 1)
}

// A disabled window over the target does not swallow the gesture: the application walks up to the
// nearest enabled ancestor, and so does the harness. A drop overlay a viewer keeps disabled so it
// never takes the pointer is exactly that shape.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)

    let catcher = makeCatcher(ref host.root, {10, 10, 100, 100})
    let overlay = Wnd.create!{Wnd}(catcher, {0, 0, 100, 100})
    overlay.disable()

    let effect = host.dropFiles({50, 50}, ["c:/tmp/one.txt"])
    Swag.require(effect == .Copy)
    Swag.require(catcher.drops == 1)
}

// Releasing the button of a drag drops. The other button gives up once it is released too, even
// when the first one was let go meanwhile.
#test
{
    for withRight in [false, true]
    {
        func step(buttons: *DragButtons, withRight, held, other: bool)->DragStep
        {
            return withRight ? buttons.update(left: other, right: held) : buttons.update(left: held, right: other)
        }

        var dropped: DragButtons
        Swag.require(step(ref dropped, withRight, held: true, other: false) == .Continue)
        Swag.require(step(ref dropped, withRight, held: false, other: false) == .Drop)

        for held in [true, false]
        {
            var canceled: DragButtons
            Swag.require(step(ref canceled, withRight, held: true, other: false) == .Continue)
            Swag.require(step(ref canceled, withRight, held: true, other: true) == .Continue)
            Swag.require(step(ref canceled, withRight, held: held, other: false) == .Cancel)
        }
    }
}

// Files that leave a place and come back to it while its wash fades find it whole.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 200)
    host.setReducedMotion(false)
    let wash   = FileDropHighlight.create(ref host.root, "Drop here")
    let left   = Math.Rectangle{0, 0, 150, 200}
    let right  = Math.Rectangle{150, 0, 150, 200}
    wash.aim(left, left)
    host.finishAnimations()
    wash.aim(right, right)
    Swag.require(wash.shownAlpha < 1)
    wash.leave()
    wash.aim(right, right)
    host.finishAnimations()
    Swag.require(wash.shownAlpha == 1 and wash.shown == right and wash.ghostAlpha == 0)
}
