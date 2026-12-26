#global private

using Swag, Core

// What closes while a modal loop runs stays in memory until the event that opened the loop is over.

struct Witness
{
    destroyed: u32     // Destroy events that the window received
    released:  u32     // Windows whose memory returned
}

struct WitnessWnd
{
    using wnd: Wnd
    witness:   maybe *Witness
    text:      String
}

impl WitnessWnd
{
    mtd opDrop()
    {
        if .witness
        {
            .witness.released += 1
        }
    }
}

impl IWnd for WitnessWnd
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .witness
        {
            .witness.destroyed += 1
        }
    }
}

func createWitness(host: *Testing.HeadlessHost, witness: *Witness)->*WitnessWnd
{
    let result = Wnd.create!{WitnessWnd}(ref host.root, Math.Rectangle{10, 10, 80, 20})
    result.witness = witness
    result.text    = "still readable"
    return result
}

func createBox(surface: *Surface)->*MessageDlg
{
    let result = MessageDlg.create(surface, "Continue?")
    result.addButton("Ok", Dialog.BtnOk, true)
    return result
}

// A window reads itself after the box that one of its events opened.
#test
{
    var witness: Witness
    var host:    Testing.HeadlessHost
    host.setup(600, 400)
    let opener        = createWitness(ref host, ref witness)
    var answer: WndId = ""
    opener.hookOnEvent = func|ref host, ref answer|(wnd, evt)
    {
        if evt is CommandEvent
        {
            host.clickModalButtonWhenShown(Dialog.BtnOk)
            answer = createBox(ref host.surface).doModal()
            Swag.require(wnd.isVisible() and wnd.position.width == 80)
            return true
        }

        return false
    }

    opener.sendCommandEvent("open")
    Swag.require(answer == Dialog.BtnOk)
    Swag.require(witness.destroyed == 0 and witness.released == 0)
}

// The box destroys the window that opened it: the window can still be read after the box, and goes
// once the event is over.
#test
{
    var witness: Witness
    var host:    Testing.HeadlessHost
    host.setup(600, 400)
    let opener = createWitness(ref host, ref witness)
    var isOver: bool
    opener.hookOnEvent = func|ref host, ref witness, ref isOver|(wnd, evt)
    {
        if evt is CommandEvent
        {
            let box    = createBox(ref host.surface)
            var frames = 0_u32
            host.app.sigFrame += func|wnd, box, ref frames|(app)
            {
                frames += 1
                if frames == 1
                {
                    wnd.destroy()
                }
                else if frames == 4
                {
                    // The frame that a handler asks for releases nothing either.
                    app.runFrame()
                    box.closeWithResult(Dialog.BtnOk)
                }
            }

            discard box.doModal()
            host.app.sigFrame.clear()
            Swag.require(frames >= 4)
            Swag.require(wnd.isPendingDestroy and witness.destroyed == 0 and witness.released == 0)
            Swag.require((assume cast(*WitnessWnd, wnd.itf)).text == "still readable")
            Swag.require(box.isPendingDestroy and box.label.text().count != 0)
            isOver = true
            return true
        }

        return false
    }

    opener.sendCommandEvent("open")
    Swag.require(isOver)
    host.pump()
    Swag.require(witness.destroyed == 1 and witness.released == 1)
}

// A box opens another one, which destroys the window under both.
#test
{
    var witness: Witness
    var host:    Testing.HeadlessHost
    host.setup(600, 400)
    let opener = createWitness(ref host, ref witness)
    let outer  = createBox(ref host.surface)
    var depth  = 0_u32
    var state  = 0_u32
    host.app.sigFrame += func|opener, outer, ref depth, ref state|(app)
    {
        if state == 0
        {
            state = 1
            let inner = createBox(unwrap outer.surface)
            state = 2
            discard inner.doModal()
            depth = app.inModalLoop

            // The inner box and the window are gone for the reader, and still here for this code.
            Swag.require(inner.isPendingDestroy and inner.label.text().count != 0)
            Swag.require(opener.isPendingDestroy and opener.text == "still readable")
            state = 4
            app.exitModal(Dialog.BtnCancel)
        }
        else if state == 2
        {
            state = 3
            opener.destroy()
        }
        else if state == 3
        {
            // One frame passed since the window was destroyed.
            app.exitModal(Dialog.BtnOk)
        }
    }

    let answer = outer.doModal()
    host.app.sigFrame.clear()
    Swag.require(answer == Dialog.BtnCancel)
    Swag.require(state == 4 and depth == 1)
    Swag.require(outer.isPendingDestroy and opener.isPendingDestroy)
    Swag.require(witness.destroyed == 0 and witness.released == 0)
    Swag.require(host.app.inModalLoop == 0 and host.app.modalSurfaces.isEmpty())
    host.pump()
    Swag.require(witness.destroyed == 1 and witness.released == 1)
    Swag.require(host.openedSurfaceCount() == 0)
}

// The application ends while a box is open: the box returns without an answer, and what it leaves
// can still be read.
#test
{
    var witness: Witness
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(600, 400)
        let opener = createWitness(ref host, ref witness)
        let box    = createBox(ref host.surface)
        var frames = 0_u32
        host.app.sigFrame += func|opener, ref frames|(app)
        {
            frames += 1
            if frames == 2
            {
                opener.destroy()
                app.postQuitEvent()
            }
            else if frames == 3
            {
                // A host that asks for a frame here learns that the session ended, and releases nothing.
                Swag.require(app.mustQuit and not app.runHostedFrame())
            }
        }

        let answer = box.doModal()
        host.app.sigFrame.clear()
        Swag.require(host.app.mustQuit and answer.count == 0)
        Swag.require(opener.text == "still readable" and box.isPendingDestroy)
        Swag.require(witness.released == 0)
    }

    Swag.require(witness.destroyed == 1 and witness.released == 1)
}

// A box that its own code destroys ends its loop, without an answer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 400)
    let box    = createBox(ref host.surface)
    var frames = 0_u32
    host.app.sigFrame += func|box, ref frames|(app)
    {
        frames += 1
        if frames == 2
        {
            box.surface!.destroy()
        }
        else if frames == 10
        {
            app.exitModal("late")
        }
    }

    let answer = box.doModal()
    host.app.sigFrame.clear()
    Swag.require(frames == 2 and answer.count == 0)
    Swag.require(box.isPendingDestroy and box.label.text().count != 0)
    Swag.require(host.app.inModalLoop == 0 and not host.surface.isDisabled)
    host.pump()
    Swag.require(host.openedSurfaceCount() == 0)
}
