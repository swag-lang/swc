#global public
#global namespace Ogl

using Swag

/* --------------------------- GL_OVR_multiview ---------------------------- */

const GL_OVR_multiview                                      = 1
const GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_NUM_VIEWS_OVR       = 0x9630
const GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_BASE_VIEW_INDEX_OVR = 0x9632
const GL_MAX_VIEWS_OVR                                      = 0x9631
const GL_FRAMEBUFFER_INCOMPLETE_VIEW_TARGETS_OVR            = 0x9633

// BEGIN GENERATED ogl.ovr.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferTextureMultiviewOVR = func(target: GLenum, attachment: GLenum, texture: GLuint, level: GLint, baseViewIndex: GLint, numViews: GLsizei)
internal var ext_glFramebufferTextureMultiviewOVR: maybe extType_glFramebufferTextureMultiviewOVR
public func glFramebufferTextureMultiviewOVR(target: GLenum, attachment: GLenum, texture: GLuint, level: GLint, baseViewIndex: GLint, numViews: GLsizei)
{
    let exfn_ = unwrap ext_glFramebufferTextureMultiviewOVR
    exfn_(target, attachment, texture, level, baseViewIndex, numViews)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTextureMultiviewOVR = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, baseViewIndex: GLint, numViews: GLsizei)
internal var ext_glNamedFramebufferTextureMultiviewOVR: maybe extType_glNamedFramebufferTextureMultiviewOVR
public func glNamedFramebufferTextureMultiviewOVR(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, baseViewIndex: GLint, numViews: GLsizei)
{
    let exfn_ = unwrap ext_glNamedFramebufferTextureMultiviewOVR
    exfn_(framebuffer, attachment, texture, level, baseViewIndex, numViews)
}
// swc-format on
// END GENERATED

/* --------------------------- GL_OVR_multiview2 --------------------------- */

const GL_OVR_multiview2 = 1
