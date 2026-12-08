#global if #os == Swag.TargetOs.Windows
#global public

using Core, Ogl, Win32

// Owns an unused Windows OpenGL context reserved for a rendering worker.
//
// Move it between threads before opening it with [[Pixel.RenderOgl.openSharedOffscreenContext]].
// Dropping an unopened context releases it. Its share-group owner must outlive the worker.
#[Swag.Opaque, Swag.NoCopy]
struct RenderOglPeerContext
{
    context:     HGLRC
    generation:  TextureGeneration
    reportsReset: bool
}

private impl RenderOglPeerContext
{
    mtd opDrop()
    {
        if .context
        {
            catch Ogl.wglDeleteContext(.context)
        }
    }
}

impl RenderOgl
{
    // Reserves a new context in this renderer's OpenGL share group on Windows.
    //
    // Call on the owner's context thread, after creating its native context. Its current
    // context and drawable are restored before returning. Pass the reservation to
    // [[Pixel.RenderOgl.openSharedOffscreenContext]] on the rendering thread.
    // Fails if this renderer has no live share group or Windows cannot create the context.
    mtd reserveSharedOffscreenContext()->RenderOglPeerContext fail
    {
        if .contexts.isEmpty() or .deviceLost or .exportGeneration.tag
        {
            fail RenderResourceError{"OpenGL texture sharing needs a live owner context"}
        }

        var native: NativeRenderOgl
        let context = try native.createPeerContext(.contexts[0], .native.notifiesReset)
        return {context, .generation, native.notifiesReset}
    }

    // Opens a reserved context on an invisible Windows drawable.
    //
    // Use an unused renderer and call on the thread that will own the drawable. On success
    // the context becomes current and the reservation is consumed. Initialize, draw, and
    // delete it through this renderer's [[Pixel.IRenderer]] interface. Release its textures
    // and targets before deletion, except for textures transferred with
    // [[Pixel.RenderOgl.takeSharedColorTexture]].
    // An expired reservation or an unavailable drawable fails without consuming it.
    mtd openSharedOffscreenContext(peer: *RenderOglPeerContext, width, height: s32)->RenderContext fail
    {
        Swag.assert(not .contextCount and width > 0 and height > 0)
        if not peer.context or not peer.generation.isCurrent()
        {
            fail RenderResourceError{"OpenGL shared offscreen context is no longer available"}
        }

        var generation = try TextureGeneration.claim()
        defer #fail generation.release()
        let ogl = try .native.createWindowContext(null, width, height, cast(maybe *const void, peer.context))
        defer #fail .native.dropContext(ogl)
        try .native.makeCurrent(ogl)
        .offscreen        = true
        .nativeContext    = ogl.hRC
        .generation       = generation
        .exportGeneration = peer.generation
        .native.notifiesReset = peer.reportsReset
        peer.context = null
        return .registerContext(ogl, null)
    }

    // Waits on the peer thread for its submitted drawing to be visible to the owner.
    //
    // Keep this renderer's shared offscreen context current. Call after drawing and
    // before publishing textures to the owner. Returns false on cancellation, device
    // reset, or an OpenGL synchronization failure.
    mtd waitForSharedDrawing()->bool
    {
        Swag.assert(.exportGeneration.tag)
        if .deviceLost or not .exportGeneration.isCurrent() or Swag.isCancelled()
        {
            return false
        }

        let fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        if not fence
        {
            return false
        }

        defer glDeleteSync(fence)
        glFlush()
        while .exportGeneration.isCurrent() and not Swag.isCancelled()
        {
            let result = glClientWaitSync(fence, 0, 1_000_000)
            if result != GL_TIMEOUT_EXPIRED
            {
                return result == GL_ALREADY_SIGNALED or result == GL_CONDITION_SATISFIED
            }
        }

        return false
    }

    // Transfers a render target's color texture to the owner of the share group.
    //
    // Keep the peer context current. The target must belong to it, be unbound and
    // have no pending recording. Wait for the draw with [[Pixel.RenderOgl.waitForSharedDrawing]]
    // before publishing the texture. A successful transfer releases the peer's framebuffer
    // and clears `target`. The owner releases the texture with [[Pixel.IRenderer.removeTexture]].
    // Returns an invalid texture and leaves the target with the peer if either device was reset.
    mtd takeSharedColorTexture(target: *RenderTarget)->Texture
    {
        Swag.assert(.exportGeneration.tag and not .curRT)
        if .deviceLost or not .exportGeneration.isCurrent() or not target.colorBuffer.isValid() or
           target.colorBuffer.generation.tag != .generation.tag
        {
            return {}
        }

        var texture = target.colorBuffer
        .deleteRenderTargetImpl(target, keepColor: true)
        texture.generation = .exportGeneration
        return texture
    }
}
