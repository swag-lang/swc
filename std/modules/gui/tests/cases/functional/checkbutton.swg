#global private

using Swag, Core

const CheckButtonHeadless_Command = "CheckButtonHeadless.Command"

var CheckButtonHeadlessChangedCount: u32

func checkButtonHeadlessChanged(_: *CheckButton)
{
    CheckButtonHeadlessChangedCount += 1
}

// A click toggles the state from Unchecked to Checked and back.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    CheckButtonHeadlessChangedCount = 0

    let check = CheckButton.create(ref host.root, "Enable", {20, 20, 120, 30}, CheckButtonHeadless_Command)
    check.sigChanged += ref checkButtonHeadlessChanged

    Swag.require(not check.isChecked())
    Swag.require(check.state == .Unchecked)

    host.click({40, 35})
    Swag.require(check.isChecked())
    Swag.require(check.state == .Checked)
    Swag.require(CheckButtonHeadlessChangedCount == 1)
    Swag.require(host.commandCount == 1)
    Swag.require(host.lastCommand == CheckButtonHeadless_Command)

    host.click({40, 35})
    Swag.require(not check.isChecked())
    Swag.require(check.state == .Unchecked)
    Swag.require(CheckButtonHeadlessChangedCount == 2)

    // The right edge of the original control rectangle remains clickable after the paint adjustment.
    host.click({139, 35})
    Swag.require(check.isChecked())
    Swag.require(CheckButtonHeadlessChangedCount == 3)
    Swag.require(host.commandCount == 3)
}

// The TriState flag adds the Indeterminate state to the standard toggle cycle.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    CheckButtonHeadlessChangedCount = 0

    let check = CheckButton.create(ref host.root, "Tri", {20, 20, 120, 30})
    check.updateFlags(.TriState)

    host.click({40, 35})
    Swag.require(check.state == .Checked)
    Swag.require(check.isChecked())

    host.click({40, 35})
    Swag.require(check.state == .Indeterminate)
    Swag.require(check.isIndeterminate())

    host.click({40, 35})
    Swag.require(check.state == .Unchecked)

    // Programmatic changes are silent and repaint without simulating input.
    check.setState(.Indeterminate)
    Swag.require(check.isIndeterminate())
    Swag.require(CheckButtonHeadlessChangedCount == 0)
}

// Space and Enter toggle the focused check button.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    CheckButtonHeadlessChangedCount = 0

    let check = CheckButton.create(ref host.root, "Key", {20, 20, 120, 30})
    check.sigChanged += ref checkButtonHeadlessChanged
    host.keyPress(.Tab)

    host.keyPress(Input.Key.Space)
    Swag.require(check.isChecked())
    Swag.require(CheckButtonHeadlessChangedCount == 1)

    host.keyPress(Input.Key.Return)
    Swag.require(not check.isChecked())
    Swag.require(CheckButtonHeadlessChangedCount == 2)
}

// A disabled checkbutton ignores clicks.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    CheckButtonHeadlessChangedCount = 0

    let check = CheckButton.create(ref host.root, "Off", {20, 20, 120, 30})
    check.sigChanged += ref checkButtonHeadlessChanged
    check.disable()

    host.click({40, 35})
    Swag.require(not check.isChecked())
    Swag.require(CheckButtonHeadlessChangedCount == 0)
    Swag.require(host.commandCount == 0)
}

// A box fills and empties over a quick beat, and a radio dot leaves the option the choice left.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 160)
    host.setReducedMotion(false)

    let check = CheckButton.create(ref host.root, "Enable", {20, 20, 120, 30})
    check.toggle()
    Swag.require(check.isChecked() and check.markPresence < 1)
    host.finishAnimations()
    Swag.require(check.markPresence == 1)
    check.setState(.Unchecked)
    host.finishAnimations()
    Swag.require(check.markPresence == 0)

    let first  = RadioButton.create(ref host.root, "First", {20, 60, 120, 30})
    let second = RadioButton.create(ref host.root, "Second", {20, 100, 120, 30})
    first.groupId, second.groupId = "CheckButtonHeadless.Group"
    first.setChecked(true)
    host.finishAnimations()
    Swag.require(first.markPresence == 1)
    second.selectFromUser()
    Swag.require(first.markPresence == 1 and second.markPresence == 0)
    host.finishAnimations()
    Swag.require(first.markPresence == 0 and second.markPresence == 1)
}

// A mark that is hidden on its way comes back where the state puts it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    host.setReducedMotion(false)
    let check = CheckButton.create(ref host.root, "Hidden on its way", {10, 10, 160, 24})
    discard host.renderSettled(ref host.root)
    check.setState(.Checked)
    Swag.require(check.markPresence < 1)
    check.hide()
    check.show()
    discard host.renderSettled(ref host.root)
    Swag.require(check.markPresence == 1)
}
