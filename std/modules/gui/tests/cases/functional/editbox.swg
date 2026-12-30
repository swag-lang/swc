#global private

using Swag, Core

const EditHeadless_Default = "EditHeadless.Default"
const EditHeadless_Cancel  = "EditHeadless.Cancel"

var EditHeadlessEnterCount:  u32
var EditHeadlessEscapeCount: u32

func editHeadlessEnter(_: *EditBox)
{
    EditHeadlessEnterCount += 1
}

// Clearing from the optional trailing button keeps the edit caret in the field, so a live search
// can immediately accept the next query.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)

    let field = EditBox.create(ref host.root, "query", {20, 30, 220, 28}, flags: .ClearButton)
    field.setFocus()
    Swag.require(not field.children.isEmpty())
    host.click(field.children.back().surfaceRect().center())
    Swag.require(not (field.text()).count and field.hasFocus())
}

func editHeadlessEscape(_: *EditBox)
{
    EditHeadlessEscapeCount += 1
}

// setText/text round-trips the content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "Hello", {20, 20, 200, 26})
    Swag.require(edit.text() == "Hello")

    edit.setText("World")
    Swag.require(edit.text() == "World")
}

// Cancellation reports the focus transition without committing; the next ordinary exit commits.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 100)
    let edit = EditBox.create(ref host.root, "before", {10, 10, 180, 26})
    let next = PushButton.create(ref host.root, "Next", {10, 50, 100, 26})
    var lost, committed: u32
    edit.sigFocusLost += func|lost = ref lost|(_) { deref lost += 1 }
    edit.sigCommitted += func|committed = ref committed|(_) { deref committed += 1 }

    edit.setFocus()
    edit.setText("cancelled")
    edit.cancelEdit(next)
    Swag.require(edit.text() == "before" and next.hasFocus())
    Swag.require(lost == 1 and committed == 0)
    edit.setFocus()
    edit.setText("kept")
    next.setFocus()
    Swag.require(edit.text() == "kept" and lost == 2 and committed == 1)
}

// Typing runes inserts text at the caret.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setFocus()

    host.sendRune(Input.Key.A, 'H')
    host.sendRune(Input.Key.A, 'i')
    Swag.require(edit.text() == "Hi")
}

// Backspace removes the rune before the caret.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setFocus()

    host.sendRune(Input.Key.A, 'A')
    host.sendRune(Input.Key.A, 'B')
    Swag.require(edit.text() == "AB")

    host.keyPress(Input.Key.Back)
    Swag.require(edit.text() == "A")
}

// selectAll + deleteSelection clears the content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "Hello", {20, 20, 200, 26})
    edit.selectAll()
    edit.deleteSelection()
    Swag.require(edit.text() == "")
}

// A read-only editbox ignores typed runes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "lock", {20, 20, 200, 26}, null, EditBoxFlags.ReadOnly)
    edit.setFocus()

    host.sendRune(Input.Key.A, 'Z')
    Swag.require(edit.text() == "lock")
}

// maximum length caps the number of runes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setMaximumLength(3)
    edit.setFocus()

    host.sendRune(Input.Key.A, '1')
    host.sendRune(Input.Key.A, '2')
    host.sendRune(Input.Key.A, '3')
    host.sendRune(Input.Key.A, '4')
    Swag.require(edit.text() == "123")

    edit.setSelection(1, 3)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == "23")
    host.sendRune(Input.Key.A, 'é')
    Swag.require(edit.text() == "1é")
    edit.setSelection(edit.text().count, edit.text().count)
    host.sendRune(Input.Key.A, '4')
    Swag.require(edit.text() == "1é4")
}

// The cached caret/selection pixel offset must match the snapped position the
// text is actually drawn with. The glyph run is rendered with per-glyph pixel
// snapping, so a caret computed from the raw (unsnapped) advances drifts further
// from the real glyph edge the longer the text is.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    let longText = "The quick brown fox jumps over the lazy dog 0123456789"
    let edit     = EditBox.create(ref host.root, longText, {0, 0, 380, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let len = (edit.text()).count
    edit.setSelection(len, len)

    let fontR    = nnFont(edit.font().regular)
    let expected = Pixel.Painter.measureStringSnapped(edit.text(), fontR)
    let drift    = Math.abs(edit.posSelEnd - expected)

    // Caret must land within a pixel of the drawn glyph edge regardless of length.
    Swag.require(drift <= 1.0)
}

// Right-aligned caret offset must also track the snapped draw position (this path
// was already snapped; the test guards against a regression).
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    let longText = "The quick brown fox jumps over the lazy dog 0123456789"
    let edit     = EditBox.create(ref host.root, longText, {0, 0, 380, 26}, null, EditBoxFlags.RightAligned)
    edit.setFocus()

    let len = (edit.text()).count
    edit.setSelection(len, len)

    let fontR    = nnFont(edit.font().regular)
    let expected = Pixel.Painter.measureStringSnapped(edit.text(), fontR)
    let drift    = Math.abs(edit.posSelEnd - expected)
    Swag.require(drift <= 1.0)
}

// A leading icon reserves the same themed gap for the caret, glyphs, selection, and hit testing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 60)

    let edit = EditBox.create(ref host.root, "query", {0, 0, 280, 36})
    edit.setIcon(host.theme.icon(.Search, 18))
    edit.setFocus()
    edit.setSelection((edit.text()).count, (edit.text()).count)

    let caret    = edit.caretRect()
    let expected = edit.leftTextMargin() + edit.posSelEnd
    Swag.require(Math.abs(caret.x - expected) <= 0.5)
}

// Clicking maps the X position to a byte index using the same snapped advances the
// glyphs are drawn with: indices are non-decreasing as the click moves right, the
// far left lands on 0 and the far right lands on the last index.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 60)
    let edit = EditBox.create(ref host.root, "Hello world example text", {0, 0, 400, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let rect = edit.surfaceRect()
    let yc   = rect.vertCenter()

    // Far left clamps to the first byte.
    host.click(Math.Point{rect.x + 1, yc})
    Swag.require(edit.selEnd == 0)

    // Sweeping rightwards yields monotonically non-decreasing caret indices.
    var prev = 0_u64
    var x    = rect.x + 2
    while x < rect.right() - 2
    {
        host.click(Math.Point{x, yc})
        Swag.require(edit.selEnd >= prev)
        prev = edit.selEnd
        x    += 8
    }

    // Far right clamps to the end of the text.
    host.click(Math.Point{rect.right() - 1, yc})
    Swag.require(edit.selEnd == (edit.text()).count)
}

// Clicking on a glyph then reading back its caret pixel offset round-trips: the
// caret sits within half an average glyph of where the click landed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 60)
    let edit = EditBox.create(ref host.root, "Monotonic caret round trip", {0, 0, 400, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let fontR = nnFont(edit.font().regular)
    let len   = (edit.text()).count

    // For every caret index, the cached offset must equal the snapped advance to that
    // byte (what the renderer would place the glyph edge at).
    for idx in 0 to len
    {
        edit.setSelection(idx, idx)
        let expected = Pixel.Painter.measureStringSnapped(edit.text(), fontR, idx)
        Swag.require(Math.abs(edit.posSelEnd - expected) <= 0.5)
    }
}

// Home / End / arrow navigation moves the caret to the expected byte positions.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 60)
    let edit = EditBox.create(ref host.root, "abcdef", {0, 0, 260, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    host.keyPress(Input.Key.End)
    Swag.require(edit.selBeg == 6 and edit.selEnd == 6)

    host.keyPress(Input.Key.Home)
    Swag.require(edit.selBeg == 0 and edit.selEnd == 0)

    host.keyPress(Input.Key.Right)
    Swag.require(edit.selEnd == 1)

    host.keyPress(Input.Key.Right)
    Swag.require(edit.selEnd == 2)

    host.keyPress(Input.Key.Left)
    Swag.require(edit.selEnd == 1)
}

// Shift+arrow extends a selection while keeping its anchor; posSelBeg/posSelEnd stay
// in sync with the snapped advances of both ends.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 60)
    let edit = EditBox.create(ref host.root, "selection", {0, 0, 260, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    host.keyPress(Input.Key.Home)
    host.keyPress(Input.Key.Right, Input.KeyModifiers.Shift)
    host.keyPress(Input.Key.Right, Input.KeyModifiers.Shift)
    host.keyPress(Input.Key.Right, Input.KeyModifiers.Shift)
    Swag.require(edit.selBeg == 0 and edit.selEnd == 3)

    let fontR = nnFont(edit.font().regular)
    Swag.require(Math.abs(edit.posSelBeg - Pixel.Painter.measureStringSnapped(edit.text(), fontR, 0)) <= 0.5)
    Swag.require(Math.abs(edit.posSelEnd - Pixel.Painter.measureStringSnapped(edit.text(), fontR, 3)) <= 0.5)
}

// Ctrl+Left / Ctrl+Right jump by words.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 60)
    let edit = EditBox.create(ref host.root, "one two three", {0, 0, 320, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    host.keyPress(Input.Key.Home)
    host.keyPress(Input.Key.Right, Input.KeyModifiers.Control)
    Swag.require(edit.selEnd == 3)     // end of "one"

    host.keyPress(Input.Key.Right, Input.KeyModifiers.Control)
    Swag.require(edit.selEnd == 4)     // crosses the space to the start of "two"

    host.keyPress(Input.Key.Right, Input.KeyModifiers.Control)
    Swag.require(edit.selEnd == 7)     // end of "two"

    host.keyPress(Input.Key.Left, Input.KeyModifiers.Control)
    Swag.require(edit.selEnd == 4)     // back to the start of "two"
}

// A scrolled (overflowing) left-aligned box keeps the caret at the end aligned with
// the snapped text width after the scroll offset is applied.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 60)

    // Narrow box, long text -> horizontal scroll kicks in.
    let edit = EditBox.create(ref host.root, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ", {0, 0, 120, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let len = (edit.text()).count
    edit.setSelection(len, len)

    let fontR    = nnFont(edit.font().regular)
    let expected = Pixel.Painter.measureStringSnapped(edit.text(), fontR, len)
    Swag.require(Math.abs(edit.posSelEnd - expected) <= 0.5)
}

// A caret placed after the last character of an overflowing (scrolled) box must
// stay inside the visible edit rectangle — the scroll has to leave room for it,
// otherwise it is clipped at the right edge and appears to vanish.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 60)
    let edit = EditBox.create(ref host.root, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ", {0, 0, 120, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let len = (edit.text()).count
    edit.setSelection(len, len)
    edit.updateScroll()

    // The box must actually be scrolled, otherwise the test proves nothing.
    Swag.require(edit.scrollPosX > 0)

    let cc = edit.caretClip()
    Swag.require(cc.caret.x >= cc.view.x - 0.5)     // not clipped left
    Swag.require(cc.caret.right() <= cc.view.right() + 0.5)     // not clipped right (the bug)
}

// As the caret sweeps an overflowing box (home -> each rune -> end), it must stay
// visible at every position once the scroll is updated.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 60)
    let edit = EditBox.create(ref host.root, "abcdefghijklmnopqrstuvwxyz0123456789", {0, 0, 120, 26}, null, EditBoxFlags.None)
    edit.setFocus()

    let len = (edit.text()).count
    for idx in 0 to len
    {
        edit.setSelection(idx, idx)
        edit.updateScroll()
        let cc = edit.caretClip()
        Swag.require(cc.caret.x >= cc.view.x - 0.5)
        Swag.require(cc.caret.right() <= cc.view.right() + 0.5)
    }
}

// Enter and Escape emit their dedicated signals.
// (EditBoxFlags.None keeps focus on the edit box after submit or cancel.)
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    EditHeadlessEnterCount  = 0
    EditHeadlessEscapeCount = 0

    let edit = EditBox.create(ref host.root, "x", {20, 20, 200, 26}, null, EditBoxFlags.None)
    edit.sigSubmitted += ref editHeadlessEnter
    edit.sigCancelled += ref editHeadlessEscape

    edit.setFocus()
    host.keyPress(Input.Key.Return)
    Swag.require(EditHeadlessEnterCount == 1)

    host.keyPress(Input.Key.Escape)
    Swag.require(EditHeadlessEscapeCount == 1)
}

// A field of a form hands Enter and Escape to the surface, whatever was typed into it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    host.recordCommands()

    let ok     = PushButton.create(ref host.root, "Ok", {10, 10, 80, 24}, EditHeadless_Default)
    let cancel = PushButton.create(ref host.root, "Cancel", {100, 10, 80, 24}, EditHeadless_Cancel)
    let field  = EditBox.create(ref host.root, "kept", {10, 50, 200, 26})

    host.surface.defaultButton = ok
    host.surface.cancelButton  = cancel

    field.setFocus()
    field.setText("typed")

    host.keyPress(Input.Key.Return)
    Swag.require(host.lastCommand == EditHeadless_Default)

    host.keyPress(Input.Key.Escape)
    Swag.require(host.lastCommand == EditHeadless_Cancel)

    // The field neither answered for the box nor undid itself: it is one control of a form the
    // reader is dismissing whole.
    Swag.require(field.text() == "typed")
    Swag.require(field.hasFocus())
}

// A box that is an edit of its own keeps both keys: Escape puts back what it was given and
// releases the focus, and the surface never hears about it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    host.recordCommands()

    let cancel = PushButton.create(ref host.root, "Cancel", {100, 10, 80, 24}, EditHeadless_Cancel)
    let field  = EditBox.create(ref host.root, "kept", {10, 50, 200, 26}, null, EditBoxFlags.ReleaseFocusOnEnterOrEscape)
    host.surface.cancelButton = cancel

    field.setFocus()
    field.setText("typed")

    let before = host.commandCount
    host.keyPress(Input.Key.Escape)
    Swag.require(host.commandCount == before)
    Swag.require(field.text() == "kept")
    Swag.require(not field.hasFocus())
}

// A rune the validator rejects over a selection leaves the rune count intact, so the maximum length still holds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)

    let edit = EditBox.create(ref host.root, "255", {20, 20, 200, 26})
    edit.setUnsignedIntegerRange(0, 999)
    edit.setMaximumLength(3)
    edit.setFocus()
    edit.selectAll()

    host.sendRune(Input.Key.X, 'x')
    Swag.require(edit.text() == "255")
    for digit in ['1', '2', '3', '4']
    {
        host.sendRune(Input.Key.A, digit)
    }

    Swag.require(edit.text() == "123")
}

func assertEditContent(edit: *EditBox, text: string, expected: EditBoxCheckResult)
{
    // setText filters rejected runes before validation; seed the whole candidate to check its result.
    edit.textStorage = text
    let result = edit.checkContent()
    Swag.require(result == expected, text)
    Swag.require(edit.isInvalid == (expected == .InvalidVisible), text)
}

// Signed overflow is invalid even when the configured range already spans every s64 value.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setSignedIntegerRange()

    assertEditContent(edit, "42", .Valid)
    assertEditContent(edit, "-9223372036854775808", .Valid)
    assertEditContent(edit, "9223372036854775807", .Valid)
    assertEditContent(edit, "9223372036854775808", .InvalidVisible)
    assertEditContent(edit, "9223372036854775808tail", .InvalidSilent)
    assertEditContent(edit, "-9223372036854775809", .InvalidVisible)
    assertEditContent(edit, "-", .Incomplete)
    assertEditContent(edit, "+", .Incomplete)
    assertEditContent(edit, "", .InvalidSilent)
    assertEditContent(edit, "word", .InvalidSilent)
    assertEditContent(edit, "42tail", .InvalidSilent)

    edit.setSignedIntegerRange(-5, 5)
    assertEditContent(edit, "-5", .Valid)
    assertEditContent(edit, "5", .Valid)
    assertEditContent(edit, "-6", .InvalidVisible)
    assertEditContent(edit, "6", .InvalidVisible)
    assertEditContent(edit, "0", .Valid)
}

// Saturation to U64.Max must not turn overflow into an accepted value at the default upper bound.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setUnsignedIntegerRange()

    assertEditContent(edit, "0", .Valid)
    assertEditContent(edit, "18446744073709551615", .Valid)
    assertEditContent(edit, "18446744073709551616", .InvalidVisible)
    assertEditContent(edit, "18446744073709551616tail", .InvalidSilent)
    assertEditContent(edit, "0xFF", .Valid)
    assertEditContent(edit, "0b101", .Valid)
    assertEditContent(edit, "0x10000000000000000", .InvalidVisible)
    assertEditContent(edit, "", .InvalidSilent)
    assertEditContent(edit, "-1", .InvalidSilent)
    assertEditContent(edit, "word", .InvalidSilent)
    assertEditContent(edit, "12tail", .InvalidSilent)

    // parseU64 only recognizes a base prefix when at least one digit follows it.
    assertEditContent(edit, "0x", .InvalidSilent)

    edit.setUnsignedIntegerRange(3, 9)
    assertEditContent(edit, "3", .Valid)
    assertEditContent(edit, "9", .Valid)
    assertEditContent(edit, "2", .InvalidVisible)
    assertEditContent(edit, "10", .InvalidVisible)
    assertEditContent(edit, "5", .Valid)
}

// Hexadecimal mode parses bare digits and preserves the parser's overflow result.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setHexadecimalRange()

    assertEditContent(edit, "aF", .Valid)
    assertEditContent(edit, "FFFFFFFFFFFFFFFF", .Valid)
    assertEditContent(edit, "10000000000000000", .InvalidVisible)
    assertEditContent(edit, "10000000000000000tail", .InvalidSilent)
    assertEditContent(edit, "", .InvalidSilent)
    assertEditContent(edit, "G", .InvalidSilent)
    assertEditContent(edit, "AFtail", .InvalidSilent)
    assertEditContent(edit, "0x", .InvalidSilent)
    assertEditContent(edit, "0xFF", .InvalidSilent)

    edit.setHexadecimalRange(0x10, 0x20)
    assertEditContent(edit, "10", .Valid)
    assertEditContent(edit, "20", .Valid)
    assertEditContent(edit, "F", .InvalidVisible)
    assertEditContent(edit, "21", .InvalidVisible)
    assertEditContent(edit, "1A", .Valid)
}

// Floating-point input keeps editable exponent prefixes distinct from malformed or overflowing values.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})
    edit.setFloatingPointRange()

    assertEditContent(edit, "-1.25", .Valid)
    assertEditContent(edit, "1.7976931348623157e308", .Valid)
    assertEditContent(edit, "1e999", .InvalidVisible)
    assertEditContent(edit, "1e999tail", .InvalidSilent)
    assertEditContent(edit, "-1e999", .InvalidVisible)
    assertEditContent(edit, "-", .Incomplete)
    assertEditContent(edit, "+", .Incomplete)
    assertEditContent(edit, "1e", .Incomplete)
    assertEditContent(edit, "1e+", .Incomplete)
    assertEditContent(edit, "1e-", .Incomplete)
    assertEditContent(edit, "", .InvalidSilent)
    assertEditContent(edit, "word", .InvalidSilent)
    assertEditContent(edit, "1e+word", .InvalidSilent)
    assertEditContent(edit, "1.25tail", .InvalidSilent)

    edit.setFloatingPointRange(-2.5, 2.5)
    assertEditContent(edit, "-2.5", .Valid)
    assertEditContent(edit, "2.5", .Valid)
    assertEditContent(edit, "-2.75", .InvalidVisible)
    assertEditContent(edit, "2.75", .InvalidVisible)
    assertEditContent(edit, "0", .Valid)
}

// Unrestricted text remains valid, including after leaving an invalid numeric field.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, null, {20, 20, 200, 26})

    assertEditContent(edit, "plain text", .Valid)
    edit.setSignedIntegerRange(-5, 5)
    assertEditContent(edit, "6", .InvalidVisible)
    edit.setTextInput()
    assertEditContent(edit, "6", .Valid)
    assertEditContent(edit, "words + 42tail", .Valid)
}

// A validator can depend on external state without replacing the callback or editing the text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit  = EditBox.create(ref host.root, "query", {20, 20, 200, 26})
    var valid = true
    var calls: u32
    edit.setValidator(func|ref valid, ref calls|(_)->EditBoxCheckResult
    {
        calls += 1
        return valid ? .Valid : .InvalidVisible
    })
    Swag.require(calls == 1 and edit.isValid())
    edit.setSelection(1, 3)
    edit.setFocus()

    valid = false
    Swag.require(edit.revalidate() == .InvalidVisible and not edit.isValid())
    valid = true
    Swag.require(edit.revalidate() == .Valid and edit.isValid())
    Swag.require(calls == 3 and edit.text() == "query" and edit.hasFocus())
    let selection = edit.selection()
    Swag.require(selection.start == 1 and selection.end == 3)
}

// Redirecting focus from a Lost callback can skip the incoming editor's Gained event.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)
    let first       = EditBox.create(ref host.root, "", {20, 20, 100, 32})
    let skipped     = EditBox.create(ref host.root, "", {20, 60, 100, 32})
    let destination = EditBox.create(ref host.root, "", {20, 100, 100, 32})
    first.setFocus()
    first.sigFocusLost += func|destination|(_) { destination.setFocus() }
    skipped.setFocus()
    Swag.require(destination.hasFocus() and not skipped.hasFocus())
    host.sendRune(.A, 'a')
    Swag.require(destination.text() == "a" and skipped.text() == "")
}

// A read-only box answers the editing keys without changing its text or its caret.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "lock", {20, 20, 200, 26}, null, EditBoxFlags.ReadOnly)
    edit.setFocus()
    edit.setSelection(2, 2)
    discard Clipboard.copyText("key")

    host.keyPress(.V, .Control)
    host.keyPress(.Insert, .Shift)
    host.keyPress(.Back)
    host.keyPress(.Delete)
    Swag.require(edit.text() == "lock")
    Swag.require(edit.selBeg == 2 and edit.selEnd == 2)
}

// A pasted text stays on one line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "[]", {20, 20, 200, 26})
    edit.setFocus()
    edit.setSelection(1, 1)
    discard Clipboard.copyText("one\r\n\ttwo\n")
    host.keyPress(.V, .Control)
    Swag.require(edit.text() == "[one two]")
}

// An arrow without Shift leaves the selection by the edge it points to.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let edit = EditBox.create(ref host.root, "abcdef", {20, 20, 200, 26})
    edit.setFocus()
    edit.setSelection(2, 4)
    host.keyPress(.Left)
    Swag.require(edit.selBeg == 2 and edit.selEnd == 2)
    edit.setSelection(4, 2)
    host.keyPress(.Right)
    Swag.require(edit.selBeg == 4 and edit.selEnd == 4)
}

// Returns where the caret is painted when it stands before byte `at`.
func caretX(edit: *EditBox, at: u64)->f32
{
    edit.setSelection(at, at)
    return edit.caretRect().x - edit.scrollPosX
}

// A click puts the caret at the nearer edge of a character, never inside it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 60)
    for flags in [EditBoxFlags.None, EditBoxFlags.RightAligned]
    {
        const Content = "aéW日i"
        let edit = EditBox.create(ref host.root, Content, {0, 0, 260, 26}, null, flags)
        edit.setFocus()

        var begin = 0_u64
        while begin < Content.count
        {
            let end   = begin + Utf8.decodeRune(Content[begin to]).eat
            // A right-aligned caret is painted two pixels before the edge of its character.
            let shift = flags.has(.RightAligned) ? 2.0 : 0.0
            let left  = caretX(edit, begin) + shift
            let right = caretX(edit, end) + shift
            host.click({left + (right - left) * 0.2, 13})
            Swag.require(edit.selEnd == begin)
            host.click({left + (right - left) * 0.8, 13})
            Swag.require(edit.selEnd == end)
            begin = end
        }

        edit.destroy()
    }
}

// A double click selects the word it touches, by either of its ends, or the blanks between two words.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 60)
    let edit = EditBox.create(ref host.root, "one voilà  six", {0, 0, 260, 26})
    edit.setFocus()

    const At:    [..] const u64 = [0, 3, 4, 7, 10, 11, 12, 15]
    const Start: [..] const u64 = [0, 0, 4, 4, 4, 10, 12, 12]
    const End:   [..] const u64 = [3, 3, 10, 10, 10, 12, 15, 15]
    for at, i in At
    {
        host.doubleClick({caretX(edit, at) + 0.5, 13})
        Swag.require(edit.selBeg == Start[i] and edit.selEnd == End[i])
    }
}
