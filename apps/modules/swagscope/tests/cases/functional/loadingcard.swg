#global private

using Core, Gui

// The text column widens for a message that does not fit, ignores a counter that changes a
// little, and narrows only after a while of short messages.
#test
{
    var text: LoadingTextWidth
    Swag.require(text.follow(200, 480, 1000) == 200)
    Swag.require(text.follow(195, 480, 1100) == 200 and text.follow(200, 480, 1200) == 200)

    let wider = text.follow(230, 480, 1300)
    Swag.require(wider == 230 + LoadingTextWidth.Spare)
    Swag.require(text.follow(240, 480, 1400) == wider)

    // One short message, then a long one again: the column does not move.
    Swag.require(text.follow(80, 480, 1500) == wider and text.follow(235, 480, 2900) == wider)
    Swag.require(text.follow(80, 480, 3000) == wider)
    Swag.require(text.follow(90, 480, 2900 + LoadingTextWidth.NarrowAfter) == 90 + LoadingTextWidth.Spare)
    Swag.require(text.follow(900, 480, 9000) == 480, "the column never leaves its room")
}

// The card starts at the size of its first message, then moves to that of a longer one.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true, width: 900, height: 480)
    defer host.shutdown()
    host.app.setMotionPreference(.Full)
    let loading = window.loadingOverlay
    let area    = window.documentPanel.clientRect()
    loading.setFile("map.umap")
    loading.reveal()
    loading.cover(area, at: 1000)
    let first = loading.card.position
    Swag.require(first.width == loading.settled.size.x)

    loading.setProgress({phase: .ReadingModel, detail: "Reading the meshes: 120 read, 512 actors of 15174 placed"})
    loading.cover(area, at: 1100)
    Swag.require(loading.settled.size.x > first.width)
    Swag.require(loading.card.position.width < loading.settled.size.x, "the card moves to its size")
    Swag.require(loading.card.position.right() <= area.right() and loading.card.position.x >= 0)

    let settled = loading.settled.size
    loading.setProgress({phase: .ReadingModel, detail: "Reading the meshes: 121 read, 512 actors of 15174 placed"})
    loading.cover(area, at: 1200)
    Swag.require(loading.settled.size == settled, "a counter does not resize the card")
}
