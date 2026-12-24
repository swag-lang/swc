#global public
#global namespace Ogl

using Swag

/* ---------------------- GL_MESA_framebuffer_flip_x ----------------------- */

const GL_MESA_framebuffer_flip_x = 1
const GL_FRAMEBUFFER_FLIP_X_MESA = 0x8BBC

/* ---------------------- GL_MESA_framebuffer_flip_y ----------------------- */

const GL_MESA_framebuffer_flip_y = 1
const GL_FRAMEBUFFER_FLIP_Y_MESA = 0x8BBB

// BEGIN GENERATED ogl.mesa.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferParameteriMESA = func(target: GLenum, pname: GLenum, param: GLint)
internal var ext_glFramebufferParameteriMESA: maybe extType_glFramebufferParameteriMESA
public func glFramebufferParameteriMESA(target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glFramebufferParameteriMESA
    exfn_(target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFramebufferParameterivMESA = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetFramebufferParameterivMESA: maybe extType_glGetFramebufferParameterivMESA
public func glGetFramebufferParameterivMESA(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetFramebufferParameterivMESA
    exfn_(target, pname, params)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_MESA_framebuffer_swap_xy ---------------------- */

const GL_MESA_framebuffer_swap_xy = 1
const GL_FRAMEBUFFER_SWAP_XY_MESA = 0x8BBD
