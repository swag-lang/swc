#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

#[Swag.TestTag("golden")]
#test
{
    let fileName = scopeTestFixturePath("webp/synthetic-review.webp")
    var host: Testing.HeadlessHost
    host.setup(1000, 760)
    var session = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Picture.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    let movie = ref view.imageView.movie
    Swag.require(view.failureReason.isEmpty() and movie.isValid())
    Swag.require(movie.frameCount == 33 and movie.frame.width == 512 and movie.frame.height == 512)
    Swag.require(movie.currentFrameDuration() == 0.062)
    let first = movie.frame
    view.dockStyle = .Center
    session.commands!.hide()
    session.info!.hide()
    host.root.applyLayout()
    view.imageView.setPaused(true)
    view.imageView.setFrameIndex(32)
    Swag.require(movie.frameIndex == 32 and movie.isPaused and movie.failureReason.isEmpty())
    Swag.require(not Slice.equals(first.pixels.toSlice(), movie.frame.pixels.toSlice()))
    view.imageView.setFrameIndex(0)
    Swag.require(movie.frameIndex == 0 and movie.isPaused)
    view.dockStyle = .Center
    session.commands.hide()
    session.info.hide()
    host.root.applyLayout()
    var image = host.render(ref host.root)
    assertScopeImageGolden(ref image, "viewer.synthetic-review")
}
