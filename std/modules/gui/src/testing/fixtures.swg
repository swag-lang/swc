#global #[Swag.StrictSafety]
#global public
#global namespace Testing

using Core, Pixel

// Returns a unique file path in the `swag-tests` folder of the system temp folder.
//
// The folder is created on demand. A dedicated folder keeps test files out of the source
// tree and stays nearly empty, so tests that drive a real file dialog into it only
// enumerate a handful of entries, not the whole system temp folder. The file itself is not
// created.
func tempFilePath(prefix, extension: string)->String
{
    let tempDir = Env.getSpecialDirectory(Env.SpecialDirectory.Temp)
    let folder  = Path.combine(tempDir.toString(), "swag-tests")
    if not Directory.exists(folder)
    {
        catch Directory.create(folder)
    }

    var fileName = String.from(prefix)
    fileName += Guid64.random().toString()
    fileName += extension
    return Path.combine(folder.toString(), fileName.toString())
}

// Returns a copy of the bytes of `text`, with no terminator, which is what a payload carries.
func textBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, text))
    return result
}

// Returns whether `bytes` holds exactly the bytes of `text`.
//
// Slices compare over their content, but bytes and text are different types, so the
// reinterpretation is spelled once here instead of at every call site.
func bytesAre(bytes: [..] const u8, text: string)->bool => bytes == cast([..] const u8, text)

// Returns an owned snapshot of the image sources successfully decoded by an HTML view.
//
// Each source appears once, in first-use order. Failed loads are excluded. The snapshot does
// not load or paint anything; it lets a test check lazy resource loading without a wall clock.
func htmlImageSources(view: *const HtmlView)->Array!{String}
{
    var result: #returntype
    for entry in view.images.entries where entry.loaded
    {
        result.add(entry.source)
    }

    return result
}

// Returns a deterministic BGRA test image of `w` by `h` pixels.
//
// Every pixel derives from its coordinates, so a save/load round-trip can be verified
// byte-for-byte.
func indexedImage(w, h: s32)->Image
{
    var result = Image.create(w, h, .BGRA8)
    result.transformPixels()
    {
        let value = cast(u8, ((1 + x + y * 17) % 251))
        let green = cast(u8, ((cast(u32, value) + 3) % 251))
        let blue  = cast(u8, ((cast(u32, value) + 7) % 251))
        pix[0] = blue
        pix[1] = green
        pix[2] = value
        pix[3] = 255
    }

    return result
}

// Returns the number of non-zero bytes in the pixels of `img`, a cheap probe that something was painted.
func countNonZeroBytes(img: Image)->u64
{
    var count: u64
    for b in img.pixels.toSlice() where b != 0
    {
        count += 1
    }

    return count
}

// Forgets the repaint `surface` has pending, so a test sees only what the next events invalidate.
func clearPendingRepaint(surface: *Surface)
{
    surface.isDirty   = false
    surface.dirtyRect = {Swag.F32.Max, Swag.F32.Max, 0, 0}
}

// Returns whether `surface` has a repaint pending, and the surface region it covers.
func pendingRepaint(surface: *const Surface)->struct {dirty: bool, rect: Math.Rectangle} => {surface.isDirty, surface.dirtyRect}

// Creates empty lens results for `query` and `prefix`.
//
// Results are folded as the lens folds the
// query on screen, so a source can be asked for its rows without a lens.
func lensResults(query: string, prefix = Lens.Prefix.None)->Lens.Results
{
    var result: #returntype
    result.reset(query, prefix)
    return result
}

// Returns an empty command state event for the command `id`.
func commandState(id: WndId)->CommandStateEvent
{
    var evt: CommandStateEvent
    evt.id = id
    return evt
}
