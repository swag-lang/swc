#global public

using Core

// Selects what a drop does with the payload it carries.
//
// A source publishes the set it allows and a target answers with the single one it commits to,
// so the two values use the same type: [[Gui.DragDropEvent.allowed]] is a set and
// [[Gui.DragDropEvent.effect]] is one of its members. `None` on the target side rejects the drop
// and is what the pointer shows the user while the gesture is over that window.
#[Swag.EnumFlags]
enum DropEffect
{
    None = 0     // No effect; a target answering this rejects the drop.
    Copy         // Duplicates the payload and leaves the source holding its own copy.
    Move         // Transfers the payload, so the source removes it once the drop succeeds.
    Link         // Records a reference to the payload rather than its content.
}

// Describes one file a payload carries by content instead of by a path on disk.
//
// A mail attachment is the shape this exists for: it has a name and it has bytes, and no file on
// any disk holds it. A source offers one so a picture reaches a folder or a message without being
// written to the temporary folder first, and a target reads one so an attachment dragged out of a
// client arrives with its content rather than as nothing at all.
//
// The bytes are produced when a target finally asks for them. A gesture announces what it carries
// long before anything is dropped, and most gestures end over something that never asks.
struct DragContent
{
    // File name the target creates, with no folder part.
    public readonly name: String

    internal
    {
        bytes:    Array!{u8}     // Content, once it exists.
        producer: maybe func||()->Array!{u8}     // Produces the content on the first read.
        produced: bool           // Whether the producer already ran.
    }
}

impl DragContent
{
    // Builds one offered file whose content is already in hand.
    internal func from(name: String, bytes: [..] const u8)->DragContent
    {
        var result: #returntype
        result.name     = name
        result.produced = true
        result.bytes.add(bytes)
        return result
    }

    // Builds one offered file whose content is produced the first time it is read.
    internal func from(name: String, producer: func||()->Array!{u8})->DragContent
    {
        var result: #returntype
        result.name     = name
        result.producer = producer
        return result
    }

    // Returns the content of the file, producing it on the first call.
    //
    // Every later call answers the same bytes, borrowed from this value. A producer that cannot
    // make them answers an empty slice from then on, which is what a target reads as a file it was
    // offered and cannot have.
    mtd data()->[..] const u8
        where ends .bytes
    {
        if not .produced
        {
            .produced = true
            if .producer
            {
                .bytes = .producer()
            }
        }

        return .bytes.toSlice()
    }

    // Reports whether the content is already in hand, without producing it.
    mtd const isReady()->bool => .produced or not .producer
}

// Holds the payload of one drag gesture, in both directions.
//
// A target reads it: the value belongs to the framework and is borrowed for the duration of one
// [[Gui.DragDropEvent]] callback and no longer, so a window that wants to keep a path, a text or
// an image copies it out. Every accessor is safe on a drag that carries nothing of that kind.
//
// A source fills it: [[Gui.DragData.addFile]], [[Gui.DragData.addContent]],
// [[Gui.DragData.setText]] and [[Gui.DragData.setImage]] say what the gesture offers, and
// [[Gui.Wnd.startDrag]] carries it to whatever the pointer is released on. Offering both a file
// and an image is the useful case rather than a redundant one — a folder takes the file, a picture
// editor takes the bitmap.
//
// Nothing is produced before a target asks for it, because a drag hovering a window announces its
// formats long before anything is dropped. [[Gui.DragData.hasImage]] answers without decoding or
// encoding anything and [[Gui.DragData.image]] is what pays for the decode; a content file is the
// same rule spelled out in [[Gui.DragContent]].
struct DragData
{
    public
    {
        // Absolute paths offered by the source, in the order it listed them, empty when it offers none.
        readonly files: Array!{String}

        // Files offered by content rather than by path, in the order the source listed them.
        //
        // A gesture hovering a window carries their names and not their bytes, so a target decides
        // what it will take from the names alone and reads the content from the `Drop` phase on.
        readonly contents: Array!{DragContent}

        // Plain UTF-8 text offered by the source, empty when it offers none.
        readonly text: String
    }

    imageBytes:   Array!{u8}     // Encoded image bytes, as offered or as encoded on demand.
    imageDecoder: maybe func(string, [..] const u8)->Pixel.Image fail
    imageName:    String          // File name whose extension selects the decoder.
    imageValue:   Pixel.Image     // Picture handed in, or the result of the one decode.
    imageDecoded: bool            // Whether the decode was already attempted.
    imageEncoded: bool            // Whether the encode was already attempted.
}

impl DragData
{
    // Reports whether the source offers at least one file path.
    mtd const hasFiles()->bool => not .files.isEmpty()

    // Reports whether the source offers at least one file by content.
    mtd const hasContents()->bool => not .contents.isEmpty()

    // Reports whether the source offers text.
    mtd const hasText()->bool => not .text.isEmpty()

    // Reports whether the source offers an image, without decoding or encoding anything.
    mtd const hasImage()->bool => not .imageBytes.isEmpty() or .imageValue.isValid()

    // Returns the only path offered by the source, or `null` unless it offers exactly one.
    //
    // This is what a control accepting a single document asks: a drag of three files is not a
    // drop it can honour, and answering `null` says so without the caller counting first. The
    // returned string borrows the payload.
    mtd const singleFile()->maybe string
    {
        if .files.count != 1
        {
            return null
        }

        return .files[0].toString()
    }

    // Returns the decoded image offered by the source, or `null` when it offers none.
    //
    // The first call decodes and every later one returns the same value. A payload that fails to
    // decode answers `null` from then on. The image belongs to this payload and dies with it.
    mtd image()->maybe *Pixel.Image
        where ends .imageValue
    {
        if not .imageDecoded
        {
            .imageDecoded = true
            if .imageDecoder and not .imageBytes.isEmpty()
            {
                .imageValue = catch .imageDecoder(.imageName.toString(), .imageBytes.toSlice()) orelse {}
            }
        }

        if not .imageValue.isValid()
        {
            return null
        }

        return ref .imageValue
    }

    // Empties the payload so the same storage can carry the next gesture.
    mtd clear()
    {
        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    // Appends `path` to the files the payload offers by path.
    //
    // A source offers its files in the order it adds them, and that is the order the target
    // reads them back in.
    mtd addFile(path: String)
        where ends .files
    {
        .files.add(path)
    }

    // Appends one file the payload carries by content, with the content already in hand.
    //
    // `name` is the file name the target creates, with no folder part, and `bytes` is copied.
    mtd addContent(name: String, bytes: [..] const u8)
        where ends .contents
    {
        .contents.add(DragContent.from(name, bytes))
    }

    // Appends one file the payload carries by content, with the content produced on demand.
    //
    // This is what keeps a cancelled gesture from costing anything: `producer` runs when a target
    // asks for the bytes and never otherwise, so a drag released over nothing writes, encodes and
    // allocates nothing. It has to stay valid for the whole gesture, which a closure over the
    // frame that calls [[Gui.Wnd.startDrag]] does by construction, since that call blocks until
    // the gesture ends.
    mtd addContent(name: String, producer: func||()->Array!{u8})
        where ends .contents
    {
        .contents.add(DragContent.from(name, producer))
    }

    // Returns the content of the offered file at `index`, producing it if that has not happened.
    //
    // The slice borrows the payload. See [[Gui.DragContent.data]].
    mtd contentData(index: u64)->[..] const u8
        where ends .contents => .contents[index].data()

    // Replaces the text of the payload.
    mtd setText(value: String)
        where ends .text
    {
        .text = value
    }

    // Replaces the image of the payload with one already encoded.
    //
    // `name` only has to carry the extension that names the encoding, `"drag.png"` for PNG bytes
    // or `"drag.bmp"` for a device-independent bitmap. Nothing is decoded here.
    mtd setImage(name: string, bytes: [..] const u8)
        where ends .imageValue
    {
        .setImage(name, bytes, func(fileName: string, input: [..] const u8)->Pixel.Image fail => try Pixel.Image.decode(fileName, input))
    }

    internal mtd setImage(name: string, bytes: [..] const u8, decoder: func(string, [..] const u8)->Pixel.Image fail)
    {
        .imageBytes.clear()
        .imageBytes.add(bytes)
        .imageDecoder = decoder
        .imageName    = name
        .imageDecoded = false
        .imageEncoded = true
        .imageValue   = {}
    }

    // Replaces the image of the payload with a picture, encoded when a target asks for it.
    //
    // Nothing is compressed here: a gesture that ends over a folder never asks for the encoded
    // form, and one that ends over nothing asks for nothing at all. The picture itself is what
    // the platform layer derives the bitmap forms from, so those cost nothing either.
    mtd setImage(image: Pixel.Image)
        where ends .imageValue
    {
        .imageBytes.clear()
        .imageDecoder = null
        .imageName    = "drag.png"
        .imageDecoded = true
        .imageEncoded = false
        .imageValue   = image
    }

    // Returns the payload image in its encoded form, compressing it on the first call.
    //
    // This is what a source hands a target that asked for the picture as a file rather than as a
    // bitmap. A picture that fails to encode answers an empty slice from then on.
    internal mtd encodedImage()->[..] const u8
    {
        if not .imageEncoded
        {
            .imageEncoded = true

            var opt: Pixel.Png.EncodeOptions
            opt.compressionLevel = .BestSpeed
            .imageBytes = catch Pixel.Png.encodeToBytes(.imageValue, opt) orelse {}
        }

        return .imageBytes.toSlice()
    }
}

// Carries one phase of a drag and drop gesture over a window.
//
// The event is routed to the window under the pointer and bubbles to its ancestors the way every
// other input event does, so a control that ignores drops costs nothing and a container can
// answer for the whole of its content. A target commits to a drop by setting
// [[Gui.DragDropEvent.effect]] to one member of [[Gui.DragDropEvent.allowed]]; leaving it at
// `None` rejects the gesture and lets it bubble further.
//
// `Enter` and `Leave` bracket the time the pointer spends over one window and are what a control
// showing a drop highlight turns on and off. `Leave` is also delivered when the user cancels the
// drag or drops it elsewhere, so a highlight is never left behind.
//
// A target that shows the gesture repaints itself, the way it does for a mouse event: nothing is
// invalidated on its behalf, so a control that draws nothing costs nothing per pointer move.
struct DragDropEvent
{
    public
    {
        // Identifies the phase of a drag and drop gesture.
        enum Kind
        {
            Enter     // The pointer entered this window carrying a payload.
            Over      // The pointer moved inside this window carrying a payload.
            Leave     // The pointer left this window, or the gesture ended elsewhere.
            Drop      // The payload was released over this window.
        }

        using base: Event                         // Routing state shared by every GUI event.
        kind:       Kind                          // Gesture phase being reported.
        #[Swag.View]
        late data:  *DragData                     // Payload being dragged, borrowed for this call.
        surfacePos: Math.Point                    // Pointer position in logical surface coordinates.
        modifiers:  Input.KeyModifiers = None     // Modifiers held during the gesture.
        allowed:    DropEffect         = None     // Effects the source permits.
        effect:     DropEffect         = None     // Effect this target commits to; `None` rejects.
        nextTarget: maybe *Wnd                    // On `Leave`, the window that receives the drag next, or null when none does.
    }
}

impl IEvent for DragDropEvent {}

// What the mouse buttons ask of a running drag.
internal enum DragStep
{
    Continue
    Drop
    Cancel
}

// Reads the mouse buttons over a drag. The one that started it drops when it is released, and the
// other one gives up.
internal struct DragButtons
{
    started:    bool
    withRight:  bool     // The drag was started by the right button.
    cancelling: bool     // The other button is down; its release ends the drag.
}

internal impl DragButtons
{
    mtd update(left, right: bool)->DragStep
    {
        if not .started
        {
            .started   = true
            .withRight = right and not left
        }

        // End on the release: the window under the pointer would take it for a click of its own.
        let other = .withRight ? left : right
        if other
        {
            .cancelling = true
            return .Continue
        }

        if .cancelling
        {
            return .Cancel
        }

        return (.withRight ? right : left) ? .Continue : .Drop
    }
}

// Returns the effect the desktop convention asks for, restricted to what the source allows.
//
// This is the answer a target gives unless it has a reason of its own: `Control` copies, `Shift`
// moves, both together link, and nothing held takes the first of copy, move, and link the source
// offers. A modifier naming an effect the source refuses falls back the same way, so the returned
// value is always a member of `allowed` or `None`.
func pickDropEffect(allowed: DropEffect, modifiers: Input.KeyModifiers)->DropEffect
{
    if allowed == .None
    {
        return .None
    }

    let wantsLink = modifiers.has(.Control) and modifiers.has(.Shift)
    if wantsLink and allowed.has(.Link)
    {
        return .Link
    }

    if not wantsLink and modifiers.has(.Shift) and allowed.has(.Move)
    {
        return .Move
    }

    if not wantsLink and modifiers.has(.Control) and allowed.has(.Copy)
    {
        return .Copy
    }

    if allowed.has(.Copy)
    {
        return .Copy
    }

    if allowed.has(.Move)
    {
        return .Move
    }

    if allowed.has(.Link)
    {
        return .Link
    }

    return .None
}

impl Application
{
    // Sends one drag phase to `target` and returns the effect it committed to.
    //
    // The event bubbles like every other input event, so the effect is the answer of the first
    // ancestor that claimed the gesture.
    private mtd sendDragEvent(target: *Wnd, kind: DragDropEvent.Kind, screenPos: Math.Point, data: *DragData, allowed: DropEffect, modifiers: Input.KeyModifiers, nextTarget: maybe *Wnd = null)->DropEffect
    {
        var evt = DragDropEvent{kind: kind}
        evt.nextTarget = nextTarget
        evt.data       = data
        evt.surfacePos = target.screenToSurface(screenPos)
        evt.modifiers  = modifiers
        evt.allowed    = allowed
        evt.target     = target
        .sendEventPrivate(ref evt, null)
        return evt.effect
    }

    // Moves the drag to the window under `screenPos` and returns the effect that window commits to.
    //
    // The platform layer calls this for both the first notification of a gesture and every later
    // move: entering and leaving are derived here, so a window is told exactly once when the
    // pointer arrives and exactly once when it goes. `surface` is the one whose drop target the
    // platform called, and `screenPos` is in physical screen pixels, like every other position
    // crossing the platform boundary.
    internal mtd dragUpdate(surface: *Surface, screenPos: Math.Point, data: *DragData, allowed: DropEffect, modifiers: Input.KeyModifiers)->DropEffect
        where .dragEnterWnd keeps surface
        where .dragEnterWnd keeps surface.wnd => .dragUpdateTo(skipDisabled(surface.windowAt(screenPos)), screenPos, data, allowed, modifiers)

    // Moves the drag to `target`, already resolved, and returns the effect it commits to.
    //
    // A harness driving a gesture without a desktop under it says which window the pointer is
    // over instead of hit-testing a surface it never registered.
    internal mtd dragUpdateTo(target: maybe *Wnd, screenPos: Math.Point, data: *DragData, allowed: DropEffect, modifiers: Input.KeyModifiers)->DropEffect
        where .dragEnterWnd keeps target
    {
        .dragScreenPos = screenPos

        if target != .dragEnterWnd
        {
            if .dragEnterWnd
            {
                discard .sendDragEvent(.dragEnterWnd, .Leave, screenPos, data, .None, modifiers, target)
            }

            .dragEnterWnd = target
            if target
            {
                discard .sendDragEvent(target, .Enter, screenPos, data, allowed, modifiers)
            }
        }

        if not target
        {
            return .None
        }

        return .sendDragEvent(target, .Over, screenPos, data, allowed, modifiers)
    }

    // Ends the gesture without a drop, telling the window the pointer was over that it left.
    internal mtd dragLeave(data: *DragData)
    {
        let target = .dragEnterWnd
        .dragEnterWnd = null
        if not target
        {
            return
        }

        discard .sendDragEvent(target, .Leave, .dragScreenPos, data, .None, .None)
    }

    // Releases the payload over the window under `screenPos` and returns the effect it performed.
    //
    // The window is told the gesture left it whatever it answers, so a drop highlight is cleared
    // by the same path as a cancelled drag.
    internal mtd dragDrop(surface: *Surface, screenPos: Math.Point, data: *DragData, allowed: DropEffect, modifiers: Input.KeyModifiers)->DropEffect => .dragDropTo(skipDisabled(surface.windowAt(screenPos)), screenPos, data, allowed, modifiers)

    // Releases the payload over `target`, already resolved, and returns the effect it performed.
    //
    // See [[Gui.Application.dragUpdateTo]] for why a harness resolves the target itself.
    internal mtd dragDropTo(target: maybe *Wnd, screenPos: Math.Point, data: *DragData, allowed: DropEffect, modifiers: Input.KeyModifiers)->DropEffect
    {
        .dragScreenPos = screenPos

        if .dragEnterWnd and .dragEnterWnd != target
        {
            discard .sendDragEvent(.dragEnterWnd, .Leave, screenPos, data, .None, modifiers, target)
        }

        .dragEnterWnd = null

        if not target
        {
            return .None
        }

        let effect = .sendDragEvent(target, .Drop, screenPos, data, allowed, modifiers)
        discard .sendDragEvent(target, .Leave, screenPos, data, .None, modifiers)
        return effect
    }
}
