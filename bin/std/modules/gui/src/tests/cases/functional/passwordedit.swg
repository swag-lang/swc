#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 60)

    let password = PasswordEdit.create(ref host.root, {20, 20, 240, 26})
    password.setPlaceholder("Password")
    password.edit.setFocus()
    host.sendRune(Input.Key.A, 'A')
    host.sendRune(Input.Key.A, '\u00E9')
    host.sendRune(Input.Key.A, '\U0001F642')

    Swag.require(password.edit.text() == "***")
    Swag.require(Slice.equals(password.bytes(), cast([..] const u8, "A\u00E9\U0001F642")))
    Swag.require(password.byteCount == 7)

    host.keyPress(Input.Key.Left)
    host.keyPress(Input.Key.Back)
    Swag.require(password.edit.text() == "**")
    Swag.require(Slice.equals(password.bytes(), cast([..] const u8, "A\U0001F642")))

    password.selectAll()
    host.sendRune(Input.Key.B, 'Z')
    Swag.require(password.edit.text() == "*")
    Swag.require(Slice.equals(password.bytes(), cast([..] const u8, "Z")))
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 60)

    let password = PasswordEdit.create(ref host.root, {20, 20, 240, 26})
    password.edit.setFocus()
    host.sendRune(Input.Key.A, 's')
    host.sendRune(Input.Key.A, 'e')
    host.sendRune(Input.Key.A, 'c')
    host.sendRune(Input.Key.A, 'r')
    host.sendRune(Input.Key.A, 'e')
    host.sendRune(Input.Key.A, 't')

    host.shortcut(Input.Key.V, Input.KeyModifiers.Control)
    host.shortcut(Input.Key.Insert, Input.KeyModifiers.Shift)
    Swag.require(Slice.equals(password.bytes(), cast([..] const u8, "secret")))
    Swag.require(password.edit.text() == "******")

    password.clear()
    Swag.require(password.isEmpty())
    Swag.require(password.edit.text() == "")
    for byte in password.storage
    {
        Swag.require(byte == 0)
    }
}

// A password field refuses dropped text: it would show in clear and never reach the password.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 60)

    let password = PasswordEdit.create(ref host.root, {20, 20, 240, 26})
    let rect     = password.edit.surfaceRect()
    let effect   = host.dropText(Math.Point{rect.center().x, rect.center().y}, "secret")
    Swag.require(effect == .None)
    Swag.require(password.edit.text() == "")
    Swag.require(password.byteCount == 0)
}

// Rejecting an over-capacity replacement preserves the selected password and does not report a change.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 60)

    let password = PasswordEdit.create(ref host.root, {20, 20, 240, 26}, flags: .None)
    password.edit.setFocus()
    for index in 0 until PasswordEdit.MaximumByteLength
    {
        password.storage[index] = 'a'
    }

    password.byteCount = PasswordEdit.MaximumByteLength
    password.runeCount = PasswordEdit.MaximumByteLength
    var mask: Array!{u8}
    mask.resize(PasswordEdit.MaximumByteLength)
    Swag.memset(mask.storage(), '*', mask.count)
    password.edit.setText(Swag.makeString(mask.buffer, mask.count), false)
    password.edit.setSelection(PasswordEdit.MaximumByteLength, PasswordEdit.MaximumByteLength)

    var changes: u32
    password.sigChanged += func|changes = ref changes|(_) { deref changes += 1 }
    password.edit.setSelection(500, 501)
    host.sendRune(Input.Key.A, '\U0001F642')

    Swag.require(password.byteCount == PasswordEdit.MaximumByteLength)
    Swag.require(password.runeCount == PasswordEdit.MaximumByteLength)
    Swag.require(password.edit.text().count == PasswordEdit.MaximumByteLength)
    for byte in password.bytes()
    {
        Swag.require(byte == 'a')
    }

    for mask in password.edit.text()
    {
        Swag.require(mask == '*')
    }

    Swag.require(changes == 0)
    Swag.require(password.edit.selBeg == 500 and password.edit.selEnd == 501)
}
