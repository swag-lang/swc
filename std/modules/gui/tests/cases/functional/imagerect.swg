#global private

using Swag, Core

// Empty and released image lists have zero frame-grid dimensions.
#test
{
    var atlas: ImageList
    Swag.require(not atlas.isValid())
    Swag.require(atlas.columnCount() == 0 and atlas.rowCount() == 0)

    var host: Testing.HeadlessHost
    host.setup(32, 32)
    var texture = host.app.renderer.addImage(Pixel.Image.create(4, 2, .RGBA8))
    atlas.set(texture, frameWidth: 2, frameHeight: 2)
    Swag.require(atlas.columnCount() == 2 and atlas.rowCount() == 1)

    atlas.release(host.app.renderer)
    Swag.require(not atlas.isValid())
    Swag.require(atlas.columnCount() == 0 and atlas.rowCount() == 0)
}

// An empty `ImageRect` is a valid, hit-testable window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let img = ImageRect.create(ref host.root, {20, 20, 120, 120})
    Swag.require(img != null)
    Swag.require(host.wndAt({40, 40}) == img)
    Swag.require(not img.movie.isValid())
}

// Sprite-sheet geometry, exact-duration advancement, seeking, and pausing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let image   = Pixel.Image.create(4, 2, .RGBA8)
    var texture = host.app.renderer.addImage(image)
    defer host.app.renderer.removeTexture(ref texture)
    let atlas = ImageList.create(texture, frameWidth: 2, frameHeight: 2)

    Swag.require(atlas.isValid())
    Swag.require(atlas.columnCount() == 2)
    Swag.require(atlas.rowCount() == 1)
    Swag.require(atlas.frameCount == 2)

    var movie: Movie
    movie.setSpriteSheet(atlas)
    Swag.require(movie.isValid())
    Swag.require(movie.frameIndex == 0)
    var advanced = movie.update(movie.frameDurationSeconds)
    Swag.require(advanced)
    Swag.require(movie.frameIndex == 1)

    movie.setPaused(true)
    advanced = movie.update(movie.frameDurationSeconds)
    Swag.require(not advanced)
    Swag.require(movie.frameIndex == 1)

    movie.setPaused(false)
    movie.setFrameIndex(-10)
    Swag.require(movie.frameIndex == 0)
    movie.setFrameIndex(10)
    Swag.require(movie.frameIndex == 1)

    movie.clear()
    Swag.require(not movie.isValid())
    Swag.require(movie.frameCount == 0)
    Swag.require(movie.cachesFrames)
    Swag.require(movie.loops)
}

// ImageRect owns textures uploaded from Image values and releases them on clear.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let view = ImageRect.create(ref host.root, {20, 20, 120, 120})
    view.setImage(Pixel.Image.create(2, 2, .RGBA8))
    Swag.require(view.movie.isValid())
    Swag.require(view.movie.isPaused)
    Swag.require(view.uploadedTexture.isValid())

    view.clear()
    Swag.require(not view.movie.isValid())
    Swag.require(not view.uploadedTexture.isValid())

    view.setImage(Pixel.Image.create(2, 2, .RGBA8))
    view.setImage({})
    Swag.require(not view.movie.isValid())
    Swag.require(not view.uploadedTexture.isValid())
}

// Image-list content is either a paused image or a playing sprite sheet, by explicit API choice.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let image   = Pixel.Image.create(4, 2, .RGBA8)
    var texture = host.app.renderer.addImage(image)
    defer host.app.renderer.removeTexture(ref texture)
    let atlas = ImageList.create(texture, frameWidth: 2, frameHeight: 2)
    let view  = ImageRect.create(ref host.root, {20, 20, 120, 120})

    view.setImageList(atlas)
    Swag.require(view.movie.frameCount == 2)
    Swag.require(view.movie.frameIndex == 0)
    Swag.require(view.movie.isPaused)

    view.setSpriteSheet(atlas)
    Swag.require(not view.movie.isPaused)
    view.setFrameIndex(50)
    Swag.require(view.movie.frameIndex == 1)
}

// Loading a movie keeps the listeners and the playback settings of the window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 160)
    let view = ImageRect.create(ref host.root, {20, 20, 120, 120})
    var changes: u32
    view.sigFrameChanged += func|ref changes|(_) { changes += 1 }
    view.setLooping(false)
    view.setFrameDuration(0.5)
    expect view.loadMovie(guiTestFixturePath("imageset-animation.webp").toString())
    Swag.require(view.movie.frameCount > 1 and not view.movie.loops)
    Swag.require(view.movie.currentFrameDuration() == 0.5)
    view.setFrameIndex(1)
    Swag.require(changes == 1)
}

// A listener that pauses the movie stops it on the frame it heard of.
#test
{
    var host: Testing.HeadlessHost
    host.setup(32, 32)
    var texture = host.app.renderer.addImage(Pixel.Image.create(8, 2, .RGBA8))
    defer host.app.renderer.removeTexture(ref texture)
    var movie: Movie
    movie.setSpriteSheet(ImageList.create(texture, frameWidth: 2, frameHeight: 2))
    movie.sigFrameChanged += func(movie) { movie.setPaused(true) }
    discard movie.update(movie.frameDurationSeconds * 3)
    Swag.require(movie.frameIndex == 1)
}
