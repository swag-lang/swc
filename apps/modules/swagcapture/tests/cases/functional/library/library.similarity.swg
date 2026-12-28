#global private

using Core, Gui, Pixel, Threading

// Orders `features` the plain way: every image is compared exactly with all those left.
func orderPlainly(features: [..] *const ImageStatistics.HaarFeatures)->Array!{u64}
{
    var result:    #returntype
    var remaining: Array!{u64}
    for index in features.count
    {
        remaining.add(index)
    }

    var last = Swag.U64.Max
    while not remaining.isEmpty()
    {
        var best:     f32
        var bestSlot: u64
        if last != Swag.U64.Max and features[last].size != 0
        {
            for index, slot in remaining where features[index].size == features[last].size
            {
                let similarity = ImageStatistics.quickCompareHaarCoefficients(deref features[last], deref features[index])
                if similarity > best
                {
                    best     = similarity
                    bestSlot = slot
                }
            }
        }

        last = remaining[bestSlot]
        result.add(last)
        remaining.removeAtOrdered(bestSlot)
    }

    return result
}

// Images are ruled out without comparing them in full, and the order stays the one of the full
// comparisons: near variants, copies, black images, which resemble only each other,
// captures without a preview, and features of another size.
#test
{
    var random = 12345_u32

    func next(state: *u32, count: u32)->u32
    {
        deref state = deref state * #wrap 1664525_u32 + #wrap 1013904223_u32
        return (deref state >> 9) % count
    }

    var images: Array!{ImageStatistics.HaarFeatures}
    for index in 320
    {
        if index % 40 == 7
        {
            images.add({})
            continue
        }

        // Copies, and the same picture under another light: all tie at a similarity of one.
        if index % 40 >= 11 and index % 40 < 20
        {
            var copied = images[index - index % 40 + 2]
            for at in copied.coefficients.count
            {
                copied.coefficients[at] *= 1 + cast(f32, (index * 7) % 5) * 0.37
            }

            // Close enough to pass for a copy in the quick comparisons.
            if index % 3 == 0
            {
                copied.coefficients[700] += copied.coefficients[0] * 0.005
            }

            images.add(copied)
            continue
        }

        let black = index % 40 == 23
        let side  = index % 40 == 31 ? 64_u32 : 32_u32
        var image = Image.create(64, 64, .BGRA8)
        let base  = black ? 0_u8 : cast(u8, 40 + index % 5 * 40)
        image.fill(Color.fromArgb(255, base, base, base))
        for _ in black ? 0 : 1 + index % 6
        {
            let left  = next(ref random, 56)
            let top   = next(ref random, 56)
            let right = Math.min(left + 4 + next(ref random, 40), 64)
            let value = cast(u8, next(ref random, 256))
            for y in top until Math.min(top + 2 + next(ref random, 20), 64)
            {
                let row = image.pixels.storage() + cast(u64, y) * cast(u64, image.rowStride)
                for x in left until right
                {
                    row[x * 4], row[x * 4 + 1], row[x * 4 + 2] = value
                }
            }
        }

        images.add(ImageStatistics.quickExtractHaarFeatures(image, side))
    }

    var features: Array!{*const ImageStatistics.HaarFeatures}
    for index in images.count
    {
        features.add(ref images[index])
    }

    let order = orderBySimilarity(features.toSlice())
    Swag.require(order.count == images.count)
    Swag.require(Slice.equals(order.toSlice(), orderPlainly(features.toSlice()).toSlice()))
    Swag.require(orderBySimilarity([]).isEmpty())
}

// Fills `view` with `count` captures in shades and slopes that differ, sorted by size.
func addShades(view: *LibraryView, count: u64)
{
    for index in count
    {
        let shade = cast(u8, (index * 37) % 200)
        let slope = cast(u8, (index * 91) % 256)
        var image = Image.create(32, 32, .BGRA8)
        image.fillGradient(Color.fromRgb(shade, shade, shade),
                           Color.fromRgb(slope, slope, slope),
                           Color.fromRgb(slope, shade, slope),
                           Color.fromRgb(shade, slope, shade))
        let item = testAddLibraryItem(view, Format.toString("shade-%.scc", index), count - index, 1)
        item.haar = ImageStatistics.quickExtractHaarFeatures(image, 32)
    }
}

// A large library is ordered by similarity on a worker. The page keeps its order, its selection and
// its searches meanwhile, and the refresh that follows the end of the worker shows the new order.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib  = f.main.libWnd
    let view = lib.view
    addShades(view, SimilarInlineLimit + 44)

    var features: Array!{*const ImageStatistics.HaarFeatures}
    for item in view.items
    {
        features.add(ref item.haar)
    }

    let order    = orderBySimilarity(features.toSlice())
    let before   = view.items
    let selected = before[7]
    view.selModel.select(7)

    // Only the end of the worker asks for the refresh this test paints.
    g_DirtyList.store(0)
    lib.setSortMethod(.Similar)
    Swag.require(view.rankThread.isValid() and view.isBusy())
    Threading.waitUntil("the end of the ranking to ask for a refresh", func()->bool => g_DirtyList.load() != 0)

    // The page learns from `rankDone` alone that the worker is over: without it, the worker still ranks for the page, whatever the
    // speed of the machine.
    Swag.require(view.rankDone.isRaised())
    view.rankDone.reset()
    Swag.require(view.items[0] == before[0] and view.items[1] == before[1])
    lib.setSearch("shade-7")
    Swag.require(view.rankThread.isValid() and view.isBusy())
    Swag.require(view.items.count == 11 and view.items[0] == before[7])
    lib.setSearch("")
    Swag.require(view.items.count == before.count)
    for item, rank in view.items
    {
        Swag.require(item == before[rank])
    }

    view.selModel.clear()
    view.selModel.select(7)

    // The worker ends as it does by itself.
    view.rankDone.raise()
    g_DirtyList.store(1)

    f.gui.pump()
    f.gui.paint(f.main)
    Swag.require(not view.isBusy())
    for place, rank in order
    {
        Swag.require(view.items[rank] == before[place])
        Swag.require(view.selModel.isSelected(cast(u32, rank)) == (view.items[rank] == selected))
    }

    // The ranks serve every later refresh, without another worker.
    lib.setSortMethod(.FileSize)
    lib.setSortMethod(.Similar)
    Swag.require(not view.rankThread.isValid())
    Swag.require(view.items[1] == before[order[1]])
}

// Leaving the order and removing captures stop the worker first.
#test
{
    var stopped: Thread
    stopped.safeForceEnd()
    let blank = ImageStatistics.HaarFeatures{}
    var features: Array!{*const ImageStatistics.HaarFeatures}
    features.add(ref blank)
    Swag.require(orderBySimilarity(features.toSlice(), ref stopped).isEmpty())

    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib  = f.main.libWnd
    let view = lib.view
    addShades(view, SimilarInlineLimit + 44)

    lib.setSortMethod(.Similar)
    Swag.require(view.rankThread.isValid())
    lib.setSortMethod(.FileSize)
    Swag.require(not view.rankThread.isValid())
    Swag.require(view.items[0].fi.size > view.items[1].fi.size)

    lib.setSortMethod(.Similar)
    Swag.require(view.rankThread.isValid())
    view.removeFiles([String.from("shade-3.scc")])
    Swag.require(not view.rankThread.isValid())
    Swag.require(view.items.count == SimilarInlineLimit + 43)
}

// Destroying a view joins the worker that ranks its captures.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let view = f.setupLibraryWnd().view
    view.imgSpin = Spinner.create(f.main)
    addShades(view, SimilarInlineLimit + 44)

    view.libWnd.setSortMethod(.Similar)
    Swag.require(view.rankThread.isValid())
    view.destroyNow()
    Swag.require(not view.rankThread.isValid())
}
