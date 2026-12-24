#global public
#global namespace Ogl

using Swag

/* ------------------ GL_NV_bindless_multi_draw_indirect ------------------- */

const GL_NV_bindless_multi_draw_indirect = 1

// BEGIN GENERATED ogl.nv.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawArraysIndirectBindlessNV = func(mode: GLenum, indirect: maybe *const void, drawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
internal var ext_glMultiDrawArraysIndirectBindlessNV: maybe extType_glMultiDrawArraysIndirectBindlessNV
public func glMultiDrawArraysIndirectBindlessNV(mode: GLenum, indirect: maybe *const void, drawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
{
    let exfn_ = unwrap ext_glMultiDrawArraysIndirectBindlessNV
    exfn_(mode, indirect, drawCount, stride, vertexBufferCount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawElementsIndirectBindlessNV = func(mode: GLenum, type: GLenum, indirect: maybe *const void, drawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
internal var ext_glMultiDrawElementsIndirectBindlessNV: maybe extType_glMultiDrawElementsIndirectBindlessNV
public func glMultiDrawElementsIndirectBindlessNV(mode: GLenum, type: GLenum, indirect: maybe *const void, drawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
{
    let exfn_ = unwrap ext_glMultiDrawElementsIndirectBindlessNV
    exfn_(mode, type, indirect, drawCount, stride, vertexBufferCount)
}
// swc-format on
// END GENERATED

/* --------------- GL_NV_bindless_multi_draw_indirect_count ---------------- */

const GL_NV_bindless_multi_draw_indirect_count = 1

// BEGIN GENERATED ogl.nv.swg 1
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawArraysIndirectBindlessCountNV = func(mode: GLenum, indirect: maybe *const void, drawCount: GLsizei, maxDrawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
internal var ext_glMultiDrawArraysIndirectBindlessCountNV: maybe extType_glMultiDrawArraysIndirectBindlessCountNV
public func glMultiDrawArraysIndirectBindlessCountNV(mode: GLenum, indirect: maybe *const void, drawCount: GLsizei, maxDrawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
{
    let exfn_ = unwrap ext_glMultiDrawArraysIndirectBindlessCountNV
    exfn_(mode, indirect, drawCount, maxDrawCount, stride, vertexBufferCount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawElementsIndirectBindlessCountNV = func(mode: GLenum, type: GLenum, indirect: maybe *const void, drawCount: GLsizei, maxDrawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
internal var ext_glMultiDrawElementsIndirectBindlessCountNV: maybe extType_glMultiDrawElementsIndirectBindlessCountNV
public func glMultiDrawElementsIndirectBindlessCountNV(mode: GLenum, type: GLenum, indirect: maybe *const void, drawCount: GLsizei, maxDrawCount: GLsizei, stride: GLsizei, vertexBufferCount: GLint)
{
    let exfn_ = unwrap ext_glMultiDrawElementsIndirectBindlessCountNV
    exfn_(mode, type, indirect, drawCount, maxDrawCount, stride, vertexBufferCount)
}
// swc-format on
// END GENERATED

/* ------------------------ GL_NV_bindless_texture ------------------------- */

const GL_NV_bindless_texture = 1

// BEGIN GENERATED ogl.nv.swg 2
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetImageHandleNV = func(texture: GLuint, level: GLint, layered: GLboolean, layer: GLint, format: GLenum)->GLuint64
internal var ext_glGetImageHandleNV: maybe extType_glGetImageHandleNV
public func glGetImageHandleNV(texture: GLuint, level: GLint, layered: GLboolean, layer: GLint, format: GLenum)->GLuint64
{
    let exfn_ = unwrap ext_glGetImageHandleNV
    return exfn_(texture, level, layered, layer, format)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureHandleNV = func(texture: GLuint)->GLuint64
internal var ext_glGetTextureHandleNV: maybe extType_glGetTextureHandleNV
public func glGetTextureHandleNV(texture: GLuint)->GLuint64
{
    let exfn_ = unwrap ext_glGetTextureHandleNV
    return exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureSamplerHandleNV = func(texture: GLuint, sampler: GLuint)->GLuint64
internal var ext_glGetTextureSamplerHandleNV: maybe extType_glGetTextureSamplerHandleNV
public func glGetTextureSamplerHandleNV(texture: GLuint, sampler: GLuint)->GLuint64
{
    let exfn_ = unwrap ext_glGetTextureSamplerHandleNV
    return exfn_(texture, sampler)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsImageHandleResidentNV = func(handle: GLuint64)->GLboolean
internal var ext_glIsImageHandleResidentNV: maybe extType_glIsImageHandleResidentNV
public func glIsImageHandleResidentNV(handle: GLuint64)->GLboolean
{
    let exfn_ = unwrap ext_glIsImageHandleResidentNV
    return exfn_(handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsTextureHandleResidentNV = func(handle: GLuint64)->GLboolean
internal var ext_glIsTextureHandleResidentNV: maybe extType_glIsTextureHandleResidentNV
public func glIsTextureHandleResidentNV(handle: GLuint64)->GLboolean
{
    let exfn_ = unwrap ext_glIsTextureHandleResidentNV
    return exfn_(handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeImageHandleNonResidentNV = func(handle: GLuint64)
internal var ext_glMakeImageHandleNonResidentNV: maybe extType_glMakeImageHandleNonResidentNV
public func glMakeImageHandleNonResidentNV(handle: GLuint64)
{
    let exfn_ = unwrap ext_glMakeImageHandleNonResidentNV
    exfn_(handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeImageHandleResidentNV = func(handle: GLuint64, access: GLenum)
internal var ext_glMakeImageHandleResidentNV: maybe extType_glMakeImageHandleResidentNV
public func glMakeImageHandleResidentNV(handle: GLuint64, access: GLenum)
{
    let exfn_ = unwrap ext_glMakeImageHandleResidentNV
    exfn_(handle, access)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeTextureHandleNonResidentNV = func(handle: GLuint64)
internal var ext_glMakeTextureHandleNonResidentNV: maybe extType_glMakeTextureHandleNonResidentNV
public func glMakeTextureHandleNonResidentNV(handle: GLuint64)
{
    let exfn_ = unwrap ext_glMakeTextureHandleNonResidentNV
    exfn_(handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeTextureHandleResidentNV = func(handle: GLuint64)
internal var ext_glMakeTextureHandleResidentNV: maybe extType_glMakeTextureHandleResidentNV
public func glMakeTextureHandleResidentNV(handle: GLuint64)
{
    let exfn_ = unwrap ext_glMakeTextureHandleResidentNV
    exfn_(handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformHandleui64NV = func(program: GLuint, location: GLint, value: GLuint64)
internal var ext_glProgramUniformHandleui64NV: maybe extType_glProgramUniformHandleui64NV
public func glProgramUniformHandleui64NV(program: GLuint, location: GLint, value: GLuint64)
{
    let exfn_ = unwrap ext_glProgramUniformHandleui64NV
    exfn_(program, location, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformHandleui64vNV = func(program: GLuint, location: GLint, count: GLsizei, values: maybe *const GLuint64)
internal var ext_glProgramUniformHandleui64vNV: maybe extType_glProgramUniformHandleui64vNV
public func glProgramUniformHandleui64vNV(program: GLuint, location: GLint, count: GLsizei, values: maybe *const GLuint64)
{
    let exfn_ = unwrap ext_glProgramUniformHandleui64vNV
    exfn_(program, location, count, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformHandleui64NV = func(location: GLint, value: GLuint64)
internal var ext_glUniformHandleui64NV: maybe extType_glUniformHandleui64NV
public func glUniformHandleui64NV(location: GLint, value: GLuint64)
{
    let exfn_ = unwrap ext_glUniformHandleui64NV
    exfn_(location, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformHandleui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64)
internal var ext_glUniformHandleui64vNV: maybe extType_glUniformHandleui64vNV
public func glUniformHandleui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64)
{
    let exfn_ = unwrap ext_glUniformHandleui64vNV
    exfn_(location, count, value)
}
// swc-format on
// END GENERATED

/* --------------------- GL_NV_blend_equation_advanced --------------------- */

const GL_NV_blend_equation_advanced = 1
const GL_BLEND_OVERLAP_NV           = 0x9281
const GL_BLEND_PREMULTIPLIED_SRC_NV = 0x9280
const GL_BLUE_NV                    = 0x1905
const GL_COLORBURN_NV               = 0x929A
const GL_COLORDODGE_NV              = 0x9299
const GL_CONJOINT_NV                = 0x9284
const GL_CONTRAST_NV                = 0x92A1
const GL_DARKEN_NV                  = 0x9297
const GL_DIFFERENCE_NV              = 0x929E
const GL_DISJOINT_NV                = 0x9283
const GL_DST_ATOP_NV                = 0x928F
const GL_DST_IN_NV                  = 0x928B
const GL_DST_NV                     = 0x9287
const GL_DST_OUT_NV                 = 0x928D
const GL_DST_OVER_NV                = 0x9289
const GL_EXCLUSION_NV               = 0x92A0
const GL_GREEN_NV                   = 0x1904
const GL_HARDLIGHT_NV               = 0x929B
const GL_HARDMIX_NV                 = 0x92A9
const GL_HSL_COLOR_NV               = 0x92AF
const GL_HSL_HUE_NV                 = 0x92AD
const GL_HSL_LUMINOSITY_NV          = 0x92B0
const GL_HSL_SATURATION_NV          = 0x92AE
const GL_INVERT_OVG_NV              = 0x92B4
const GL_INVERT_RGB_NV              = 0x92A3
const GL_LIGHTEN_NV                 = 0x9298
const GL_LINEARBURN_NV              = 0x92A5
const GL_LINEARDODGE_NV             = 0x92A4
const GL_LINEARLIGHT_NV             = 0x92A7
const GL_MINUS_CLAMPED_NV           = 0x92B3
const GL_MINUS_NV                   = 0x929F
const GL_MULTIPLY_NV                = 0x9294
const GL_OVERLAY_NV                 = 0x9296
const GL_PINLIGHT_NV                = 0x92A8
const GL_PLUS_CLAMPED_ALPHA_NV      = 0x92B2
const GL_PLUS_CLAMPED_NV            = 0x92B1
const GL_PLUS_DARKER_NV             = 0x9292
const GL_PLUS_NV                    = 0x9291
const GL_RED_NV                     = 0x1903
const GL_SCREEN_NV                  = 0x9295
const GL_SOFTLIGHT_NV               = 0x929C
const GL_SRC_ATOP_NV                = 0x928E
const GL_SRC_IN_NV                  = 0x928A
const GL_SRC_NV                     = 0x9286
const GL_SRC_OUT_NV                 = 0x928C
const GL_SRC_OVER_NV                = 0x9288
const GL_UNCORRELATED_NV            = 0x9282
const GL_VIVIDLIGHT_NV              = 0x92A6
const GL_XOR_NV                     = 0x1506

// BEGIN GENERATED ogl.nv.swg 3
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendBarrierNV = func()
internal var ext_glBlendBarrierNV: maybe extType_glBlendBarrierNV
public func glBlendBarrierNV()
{
    let exfn_ = unwrap ext_glBlendBarrierNV
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendParameteriNV = func(pname: GLenum, value: GLint)
internal var ext_glBlendParameteriNV: maybe extType_glBlendParameteriNV
public func glBlendParameteriNV(pname: GLenum, value: GLint)
{
    let exfn_ = unwrap ext_glBlendParameteriNV
    exfn_(pname, value)
}
// swc-format on
// END GENERATED

/* ---------------- GL_NV_blend_equation_advanced_coherent ----------------- */

const GL_NV_blend_equation_advanced_coherent = 1
const GL_BLEND_ADVANCED_COHERENT_NV = 0x9285

/* ----------------------- GL_NV_blend_minmax_factor ----------------------- */

const GL_NV_blend_minmax_factor = 1
const GL_FACTOR_MIN_AMD         = 0x901C
const GL_FACTOR_MAX_AMD         = 0x901D

/* ---------------------- GL_NV_clip_space_w_scaling ----------------------- */

const GL_NV_clip_space_w_scaling              = 1
const GL_VIEWPORT_POSITION_W_SCALE_NV         = 0x937C
const GL_VIEWPORT_POSITION_W_SCALE_X_COEFF_NV = 0x937D
const GL_VIEWPORT_POSITION_W_SCALE_Y_COEFF_NV = 0x937E

// BEGIN GENERATED ogl.nv.swg 4
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glViewportPositionWScaleNV = func(index: GLuint, xcoeff: GLfloat, ycoeff: GLfloat)
internal var ext_glViewportPositionWScaleNV: maybe extType_glViewportPositionWScaleNV
public func glViewportPositionWScaleNV(index: GLuint, xcoeff: GLfloat, ycoeff: GLfloat)
{
    let exfn_ = unwrap ext_glViewportPositionWScaleNV
    exfn_(index, xcoeff, ycoeff)
}
// swc-format on
// END GENERATED

/* -------------------------- GL_NV_command_list --------------------------- */

const GL_NV_command_list                    = 1
const GL_TERMINATE_SEQUENCE_COMMAND_NV      = 0x0000
const GL_NOP_COMMAND_NV                     = 0x0001
const GL_DRAW_ELEMENTS_COMMAND_NV           = 0x0002
const GL_DRAW_ARRAYS_COMMAND_NV             = 0x0003
const GL_DRAW_ELEMENTS_STRIP_COMMAND_NV     = 0x0004
const GL_DRAW_ARRAYS_STRIP_COMMAND_NV       = 0x0005
const GL_DRAW_ELEMENTS_INSTANCED_COMMAND_NV = 0x0006
const GL_DRAW_ARRAYS_INSTANCED_COMMAND_NV   = 0x0007
const GL_ELEMENT_ADDRESS_COMMAND_NV         = 0x0008
const GL_ATTRIBUTE_ADDRESS_COMMAND_NV       = 0x0009
const GL_UNIFORM_ADDRESS_COMMAND_NV         = 0x000A
const GL_BLEND_COLOR_COMMAND_NV             = 0x000B
const GL_STENCIL_REF_COMMAND_NV             = 0x000C
const GL_LINE_WIDTH_COMMAND_NV              = 0x000D
const GL_POLYGON_OFFSET_COMMAND_NV          = 0x000E
const GL_ALPHA_REF_COMMAND_NV               = 0x000F
const GL_VIEWPORT_COMMAND_NV                = 0x0010
const GL_SCISSOR_COMMAND_NV                 = 0x0011
const GL_FRONT_FACE_COMMAND_NV              = 0x0012

// BEGIN GENERATED ogl.nv.swg 5
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glCallCommandListNV = func(list: GLuint)
internal var ext_glCallCommandListNV: maybe extType_glCallCommandListNV
public func glCallCommandListNV(list: GLuint)
{
    let exfn_ = unwrap ext_glCallCommandListNV
    exfn_(list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCommandListSegmentsNV = func(list: GLuint, segments: GLuint)
internal var ext_glCommandListSegmentsNV: maybe extType_glCommandListSegmentsNV
public func glCommandListSegmentsNV(list: GLuint, segments: GLuint)
{
    let exfn_ = unwrap ext_glCommandListSegmentsNV
    exfn_(list, segments)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompileCommandListNV = func(list: GLuint)
internal var ext_glCompileCommandListNV: maybe extType_glCompileCommandListNV
public func glCompileCommandListNV(list: GLuint)
{
    let exfn_ = unwrap ext_glCompileCommandListNV
    exfn_(list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateCommandListsNV = func(n: GLsizei, lists: maybe *GLuint)
internal var ext_glCreateCommandListsNV: maybe extType_glCreateCommandListsNV
public func glCreateCommandListsNV(n: GLsizei, lists: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateCommandListsNV
    exfn_(n, lists)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateStatesNV = func(n: GLsizei, states: maybe *GLuint)
internal var ext_glCreateStatesNV: maybe extType_glCreateStatesNV
public func glCreateStatesNV(n: GLsizei, states: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateStatesNV
    exfn_(n, states)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteCommandListsNV = func(n: GLsizei, lists: maybe *const GLuint)
internal var ext_glDeleteCommandListsNV: maybe extType_glDeleteCommandListsNV
public func glDeleteCommandListsNV(n: GLsizei, lists: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteCommandListsNV
    exfn_(n, lists)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteStatesNV = func(n: GLsizei, states: maybe *const GLuint)
internal var ext_glDeleteStatesNV: maybe extType_glDeleteStatesNV
public func glDeleteStatesNV(n: GLsizei, states: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteStatesNV
    exfn_(n, states)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawCommandsAddressNV = func(primitiveMode: GLenum, indirects: maybe *const GLuint64, sizes: maybe *const GLsizei, count: GLuint)
internal var ext_glDrawCommandsAddressNV: maybe extType_glDrawCommandsAddressNV
public func glDrawCommandsAddressNV(primitiveMode: GLenum, indirects: maybe *const GLuint64, sizes: maybe *const GLsizei, count: GLuint)
{
    let exfn_ = unwrap ext_glDrawCommandsAddressNV
    exfn_(primitiveMode, indirects, sizes, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawCommandsNV = func(primitiveMode: GLenum, buffer: GLuint, indirects: maybe *const GLintptr, sizes: maybe *const GLsizei, count: GLuint)
internal var ext_glDrawCommandsNV: maybe extType_glDrawCommandsNV
public func glDrawCommandsNV(primitiveMode: GLenum, buffer: GLuint, indirects: maybe *const GLintptr, sizes: maybe *const GLsizei, count: GLuint)
{
    let exfn_ = unwrap ext_glDrawCommandsNV
    exfn_(primitiveMode, buffer, indirects, sizes, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawCommandsStatesAddressNV = func(indirects: maybe *const GLuint64, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
internal var ext_glDrawCommandsStatesAddressNV: maybe extType_glDrawCommandsStatesAddressNV
public func glDrawCommandsStatesAddressNV(indirects: maybe *const GLuint64, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
{
    let exfn_ = unwrap ext_glDrawCommandsStatesAddressNV
    exfn_(indirects, sizes, states, fbos, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawCommandsStatesNV = func(buffer: GLuint, indirects: maybe *const GLintptr, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
internal var ext_glDrawCommandsStatesNV: maybe extType_glDrawCommandsStatesNV
public func glDrawCommandsStatesNV(buffer: GLuint, indirects: maybe *const GLintptr, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
{
    let exfn_ = unwrap ext_glDrawCommandsStatesNV
    exfn_(buffer, indirects, sizes, states, fbos, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCommandHeaderNV = func(tokenID: GLenum, size: GLuint)->GLuint
internal var ext_glGetCommandHeaderNV: maybe extType_glGetCommandHeaderNV
public func glGetCommandHeaderNV(tokenID: GLenum, size: GLuint)->GLuint
{
    let exfn_ = unwrap ext_glGetCommandHeaderNV
    return exfn_(tokenID, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetStageIndexNV = func(shadertype: GLenum)->GLushort
internal var ext_glGetStageIndexNV: maybe extType_glGetStageIndexNV
public func glGetStageIndexNV(shadertype: GLenum)->GLushort
{
    let exfn_ = unwrap ext_glGetStageIndexNV
    return exfn_(shadertype)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsCommandListNV = func(list: GLuint)->GLboolean
internal var ext_glIsCommandListNV: maybe extType_glIsCommandListNV
public func glIsCommandListNV(list: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsCommandListNV
    return exfn_(list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsStateNV = func(state: GLuint)->GLboolean
internal var ext_glIsStateNV: maybe extType_glIsStateNV
public func glIsStateNV(state: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsStateNV
    return exfn_(state)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glListDrawCommandsStatesClientNV = func(list: GLuint, segment: GLuint, indirects: maybe *maybe *const void, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
internal var ext_glListDrawCommandsStatesClientNV: maybe extType_glListDrawCommandsStatesClientNV
public func glListDrawCommandsStatesClientNV(list: GLuint, segment: GLuint, indirects: maybe *maybe *const void, sizes: maybe *const GLsizei, states: maybe *const GLuint, fbos: maybe *const GLuint, count: GLuint)
{
    let exfn_ = unwrap ext_glListDrawCommandsStatesClientNV
    exfn_(list, segment, indirects, sizes, states, fbos, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStateCaptureNV = func(state: GLuint, mode: GLenum)
internal var ext_glStateCaptureNV: maybe extType_glStateCaptureNV
public func glStateCaptureNV(state: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glStateCaptureNV
    exfn_(state, mode)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_compute_shader_derivatives -------------------- */

const GL_NV_compute_shader_derivatives = 1

/* ----------------------- GL_NV_conditional_render ------------------------ */

const GL_NV_conditional_render      = 1
const GL_QUERY_WAIT_NV              = 0x8E13
const GL_QUERY_NO_WAIT_NV           = 0x8E14
const GL_QUERY_BY_REGION_WAIT_NV    = 0x8E15
const GL_QUERY_BY_REGION_NO_WAIT_NV = 0x8E16

// BEGIN GENERATED ogl.nv.swg 6
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginConditionalRenderNV = func(id: GLuint, mode: GLenum)
internal var ext_glBeginConditionalRenderNV: maybe extType_glBeginConditionalRenderNV
public func glBeginConditionalRenderNV(id: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glBeginConditionalRenderNV
    exfn_(id, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndConditionalRenderNV = func()
internal var ext_glEndConditionalRenderNV: maybe extType_glEndConditionalRenderNV
public func glEndConditionalRenderNV()
{
    let exfn_ = unwrap ext_glEndConditionalRenderNV
    exfn_()
}
// swc-format on
// END GENERATED

/* ----------------------- GL_NV_conservative_raster ----------------------- */

const GL_NV_conservative_raster              = 1
const GL_CONSERVATIVE_RASTERIZATION_NV       = 0x9346
const GL_SUBPIXEL_PRECISION_BIAS_X_BITS_NV   = 0x9347
const GL_SUBPIXEL_PRECISION_BIAS_Y_BITS_NV   = 0x9348
const GL_MAX_SUBPIXEL_PRECISION_BIAS_BITS_NV = 0x9349

// BEGIN GENERATED ogl.nv.swg 7
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glSubpixelPrecisionBiasNV = func(xbits: GLuint, ybits: GLuint)
internal var ext_glSubpixelPrecisionBiasNV: maybe extType_glSubpixelPrecisionBiasNV
public func glSubpixelPrecisionBiasNV(xbits: GLuint, ybits: GLuint)
{
    let exfn_ = unwrap ext_glSubpixelPrecisionBiasNV
    exfn_(xbits, ybits)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_conservative_raster_dilate -------------------- */

const GL_NV_conservative_raster_dilate             = 1
const GL_CONSERVATIVE_RASTER_DILATE_NV             = 0x9379
const GL_CONSERVATIVE_RASTER_DILATE_RANGE_NV       = 0x937A
const GL_CONSERVATIVE_RASTER_DILATE_GRANULARITY_NV = 0x937B

// BEGIN GENERATED ogl.nv.swg 8
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glConservativeRasterParameterfNV = func(pname: GLenum, value: GLfloat)
internal var ext_glConservativeRasterParameterfNV: maybe extType_glConservativeRasterParameterfNV
public func glConservativeRasterParameterfNV(pname: GLenum, value: GLfloat)
{
    let exfn_ = unwrap ext_glConservativeRasterParameterfNV
    exfn_(pname, value)
}
// swc-format on
// END GENERATED

/* ------------------ GL_NV_conservative_raster_pre_snap ------------------- */

const GL_NV_conservative_raster_pre_snap      = 1
const GL_CONSERVATIVE_RASTER_MODE_PRE_SNAP_NV = 0x9550

/* ------------- GL_NV_conservative_raster_pre_snap_triangles -------------- */

const GL_NV_conservative_raster_pre_snap_triangles      = 1
const GL_CONSERVATIVE_RASTER_MODE_NV = 0x954D
const GL_CONSERVATIVE_RASTER_MODE_POST_SNAP_NV          = 0x954E
const GL_CONSERVATIVE_RASTER_MODE_PRE_SNAP_TRIANGLES_NV = 0x954F

// BEGIN GENERATED ogl.nv.swg 9
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glConservativeRasterParameteriNV = func(pname: GLenum, param: GLint)
internal var ext_glConservativeRasterParameteriNV: maybe extType_glConservativeRasterParameteriNV
public func glConservativeRasterParameteriNV(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glConservativeRasterParameteriNV
    exfn_(pname, param)
}
// swc-format on
// END GENERATED

/* --------------- GL_NV_conservative_raster_underestimation --------------- */

const GL_NV_conservative_raster_underestimation = 1

/* ----------------------- GL_NV_depth_buffer_float ------------------------ */

const GL_NV_depth_buffer_float             = 1
const GL_DEPTH_COMPONENT32F_NV             = 0x8DAB
const GL_DEPTH32F_STENCIL8_NV              = 0x8DAC
const GL_FLOAT_32_UNSIGNED_INT_24_8_REV_NV = 0x8DAD
const GL_DEPTH_BUFFER_FLOAT_MODE_NV        = 0x8DAF

// BEGIN GENERATED ogl.nv.swg 10
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glClearDepthdNV = func(depth: GLdouble)
internal var ext_glClearDepthdNV: maybe extType_glClearDepthdNV
public func glClearDepthdNV(depth: GLdouble)
{
    let exfn_ = unwrap ext_glClearDepthdNV
    exfn_(depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthBoundsdNV = func(zmin: GLdouble, zmax: GLdouble)
internal var ext_glDepthBoundsdNV: maybe extType_glDepthBoundsdNV
public func glDepthBoundsdNV(zmin: GLdouble, zmax: GLdouble)
{
    let exfn_ = unwrap ext_glDepthBoundsdNV
    exfn_(zmin, zmax)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthRangedNV = func(zNear: GLdouble, zFar: GLdouble)
internal var ext_glDepthRangedNV: maybe extType_glDepthRangedNV
public func glDepthRangedNV(zNear: GLdouble, zFar: GLdouble)
{
    let exfn_ = unwrap ext_glDepthRangedNV
    exfn_(zNear, zFar)
}
// swc-format on
// END GENERATED

/* ------------------------ GL_NV_draw_vulkan_image ------------------------ */

alias GLVULKANPROCNV = maybe *void

const GL_NV_draw_vulkan_image = 1

// BEGIN GENERATED ogl.nv.swg 11
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawVkImageNV = func(vkImage: GLuint64, sampler: GLuint, x0: GLfloat, y0: GLfloat, x1: GLfloat, y1: GLfloat, z: GLfloat, s0: GLfloat, t0: GLfloat, s1: GLfloat, t1: GLfloat)
internal var ext_glDrawVkImageNV: maybe extType_glDrawVkImageNV
public func glDrawVkImageNV(vkImage: GLuint64, sampler: GLuint, x0: GLfloat, y0: GLfloat, x1: GLfloat, y1: GLfloat, z: GLfloat, s0: GLfloat, t0: GLfloat, s1: GLfloat, t1: GLfloat)
{
    let exfn_ = unwrap ext_glDrawVkImageNV
    exfn_(vkImage, sampler, x0, y0, x1, y1, z, s0, t0, s1, t1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVkProcAddrNV = func(name: maybe *const GLchar)->GLVULKANPROCNV
internal var ext_glGetVkProcAddrNV: maybe extType_glGetVkProcAddrNV
public func glGetVkProcAddrNV(name: maybe *const GLchar)->GLVULKANPROCNV
{
    let exfn_ = unwrap ext_glGetVkProcAddrNV
    return exfn_(name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSignalVkFenceNV = func(vkFence: GLuint64)
internal var ext_glSignalVkFenceNV: maybe extType_glSignalVkFenceNV
public func glSignalVkFenceNV(vkFence: GLuint64)
{
    let exfn_ = unwrap ext_glSignalVkFenceNV
    exfn_(vkFence)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSignalVkSemaphoreNV = func(vkSemaphore: GLuint64)
internal var ext_glSignalVkSemaphoreNV: maybe extType_glSignalVkSemaphoreNV
public func glSignalVkSemaphoreNV(vkSemaphore: GLuint64)
{
    let exfn_ = unwrap ext_glSignalVkSemaphoreNV
    exfn_(vkSemaphore)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWaitVkSemaphoreNV = func(vkSemaphore: GLuint64)
internal var ext_glWaitVkSemaphoreNV: maybe extType_glWaitVkSemaphoreNV
public func glWaitVkSemaphoreNV(vkSemaphore: GLuint64)
{
    let exfn_ = unwrap ext_glWaitVkSemaphoreNV
    exfn_(vkSemaphore)
}
// swc-format on
// END GENERATED

/* ------------------------- GL_NV_fill_rectangle -------------------------- */

const GL_NV_fill_rectangle = 1
const GL_FILL_RECTANGLE_NV = 0x933C

/* ------------------- GL_NV_fragment_coverage_to_color -------------------- */

const GL_NV_fragment_coverage_to_color = 1
const GL_FRAGMENT_COVERAGE_TO_COLOR_NV = 0x92DD
const GL_FRAGMENT_COVERAGE_COLOR_NV    = 0x92DE

// BEGIN GENERATED ogl.nv.swg 12
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFragmentCoverageColorNV = func(color: GLuint)
internal var ext_glFragmentCoverageColorNV: maybe extType_glFragmentCoverageColorNV
public func glFragmentCoverageColorNV(color: GLuint)
{
    let exfn_ = unwrap ext_glFragmentCoverageColorNV
    exfn_(color)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_fragment_shader_barycentric ------------------- */

const GL_NV_fragment_shader_barycentric = 1

/* -------------------- GL_NV_fragment_shader_interlock -------------------- */

const GL_NV_fragment_shader_interlock = 1

/* -------------------- GL_NV_framebuffer_mixed_samples -------------------- */

const GL_NV_framebuffer_mixed_samples       = 1
const GL_COVERAGE_MODULATION_TABLE_NV       = 0x9331
const GL_COLOR_SAMPLES_NV                   = 0x8E20
const GL_DEPTH_SAMPLES_NV                   = 0x932D
const GL_STENCIL_SAMPLES_NV                 = 0x932E
const GL_MIXED_DEPTH_SAMPLES_SUPPORTED_NV   = 0x932F
const GL_MIXED_STENCIL_SAMPLES_SUPPORTED_NV = 0x9330
const GL_COVERAGE_MODULATION_NV             = 0x9332
const GL_COVERAGE_MODULATION_TABLE_SIZE_NV  = 0x9333

// BEGIN GENERATED ogl.nv.swg 13
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverageModulationNV = func(components: GLenum)
internal var ext_glCoverageModulationNV: maybe extType_glCoverageModulationNV
public func glCoverageModulationNV(components: GLenum)
{
    let exfn_ = unwrap ext_glCoverageModulationNV
    exfn_(components)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverageModulationTableNV = func(n: GLsizei, v: maybe *const GLfloat)
internal var ext_glCoverageModulationTableNV: maybe extType_glCoverageModulationTableNV
public func glCoverageModulationTableNV(n: GLsizei, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glCoverageModulationTableNV
    exfn_(n, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCoverageModulationTableNV = func(bufSize: GLsizei, v: maybe *GLfloat)
internal var ext_glGetCoverageModulationTableNV: maybe extType_glGetCoverageModulationTableNV
public func glGetCoverageModulationTableNV(bufSize: GLsizei, v: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetCoverageModulationTableNV
    exfn_(bufSize, v)
}
// swc-format on
// END GENERATED

/* ---------------- GL_NV_framebuffer_multisample_coverage ----------------- */

const GL_NV_framebuffer_multisample_coverage = 1
const GL_RENDERBUFFER_COVERAGE_SAMPLES_NV    = 0x8CAB
const GL_RENDERBUFFER_COLOR_SAMPLES_NV       = 0x8E10
const GL_MAX_MULTISAMPLE_COVERAGE_MODES_NV   = 0x8E11
const GL_MULTISAMPLE_COVERAGE_MODES_NV       = 0x8E12

// BEGIN GENERATED ogl.nv.swg 14
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glRenderbufferStorageMultisampleCoverageNV = func(target: GLenum, coverageSamples: GLsizei, colorSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glRenderbufferStorageMultisampleCoverageNV: maybe extType_glRenderbufferStorageMultisampleCoverageNV
public func glRenderbufferStorageMultisampleCoverageNV(target: GLenum, coverageSamples: GLsizei, colorSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glRenderbufferStorageMultisampleCoverageNV
    exfn_(target, coverageSamples, colorSamples, internalformat, width, height)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_geometry_shader_passthrough ------------------- */

const GL_NV_geometry_shader_passthrough = 1

/* --------------------------- GL_NV_gpu_shader5 --------------------------- */

alias GLint64EXT = s64

const GL_NV_gpu_shader5         = 1
const GL_INT64_NV               = 0x140E
const GL_UNSIGNED_INT64_NV      = 0x140F
const GL_INT8_NV                = 0x8FE0
const GL_INT8_VEC2_NV           = 0x8FE1
const GL_INT8_VEC3_NV           = 0x8FE2
const GL_INT8_VEC4_NV           = 0x8FE3
const GL_INT16_NV               = 0x8FE4
const GL_INT16_VEC2_NV          = 0x8FE5
const GL_INT16_VEC3_NV          = 0x8FE6
const GL_INT16_VEC4_NV          = 0x8FE7
const GL_INT64_VEC2_NV          = 0x8FE9
const GL_INT64_VEC3_NV          = 0x8FEA
const GL_INT64_VEC4_NV          = 0x8FEB
const GL_UNSIGNED_INT8_NV       = 0x8FEC
const GL_UNSIGNED_INT8_VEC2_NV  = 0x8FED
const GL_UNSIGNED_INT8_VEC3_NV  = 0x8FEE
const GL_UNSIGNED_INT8_VEC4_NV  = 0x8FEF
const GL_UNSIGNED_INT16_NV      = 0x8FF0
const GL_UNSIGNED_INT16_VEC2_NV = 0x8FF1
const GL_UNSIGNED_INT16_VEC3_NV = 0x8FF2
const GL_UNSIGNED_INT16_VEC4_NV = 0x8FF3
const GL_UNSIGNED_INT64_VEC2_NV = 0x8FF5
const GL_UNSIGNED_INT64_VEC3_NV = 0x8FF6
const GL_UNSIGNED_INT64_VEC4_NV = 0x8FF7
const GL_FLOAT16_NV             = 0x8FF8
const GL_FLOAT16_VEC2_NV        = 0x8FF9
const GL_FLOAT16_VEC3_NV        = 0x8FFA
const GL_FLOAT16_VEC4_NV        = 0x8FFB

// BEGIN GENERATED ogl.nv.swg 15
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformi64vNV = func(program: GLuint, location: GLint, params: maybe *GLint64EXT)
internal var ext_glGetUniformi64vNV: maybe extType_glGetUniformi64vNV
public func glGetUniformi64vNV(program: GLuint, location: GLint, params: maybe *GLint64EXT)
{
    let exfn_ = unwrap ext_glGetUniformi64vNV
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1i64NV = func(program: GLuint, location: GLint, x: GLint64EXT)
internal var ext_glProgramUniform1i64NV: maybe extType_glProgramUniform1i64NV
public func glProgramUniform1i64NV(program: GLuint, location: GLint, x: GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform1i64NV
    exfn_(program, location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1i64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glProgramUniform1i64vNV: maybe extType_glProgramUniform1i64vNV
public func glProgramUniform1i64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform1i64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1ui64NV = func(program: GLuint, location: GLint, x: GLuint64EXT)
internal var ext_glProgramUniform1ui64NV: maybe extType_glProgramUniform1ui64NV
public func glProgramUniform1ui64NV(program: GLuint, location: GLint, x: GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform1ui64NV
    exfn_(program, location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1ui64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glProgramUniform1ui64vNV: maybe extType_glProgramUniform1ui64vNV
public func glProgramUniform1ui64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform1ui64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2i64NV = func(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT)
internal var ext_glProgramUniform2i64NV: maybe extType_glProgramUniform2i64NV
public func glProgramUniform2i64NV(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform2i64NV
    exfn_(program, location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2i64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glProgramUniform2i64vNV: maybe extType_glProgramUniform2i64vNV
public func glProgramUniform2i64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform2i64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2ui64NV = func(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT)
internal var ext_glProgramUniform2ui64NV: maybe extType_glProgramUniform2ui64NV
public func glProgramUniform2ui64NV(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform2ui64NV
    exfn_(program, location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2ui64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glProgramUniform2ui64vNV: maybe extType_glProgramUniform2ui64vNV
public func glProgramUniform2ui64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform2ui64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3i64NV = func(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
internal var ext_glProgramUniform3i64NV: maybe extType_glProgramUniform3i64NV
public func glProgramUniform3i64NV(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform3i64NV
    exfn_(program, location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3i64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glProgramUniform3i64vNV: maybe extType_glProgramUniform3i64vNV
public func glProgramUniform3i64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform3i64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3ui64NV = func(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
internal var ext_glProgramUniform3ui64NV: maybe extType_glProgramUniform3ui64NV
public func glProgramUniform3ui64NV(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform3ui64NV
    exfn_(program, location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3ui64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glProgramUniform3ui64vNV: maybe extType_glProgramUniform3ui64vNV
public func glProgramUniform3ui64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform3ui64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4i64NV = func(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
internal var ext_glProgramUniform4i64NV: maybe extType_glProgramUniform4i64NV
public func glProgramUniform4i64NV(program: GLuint, location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform4i64NV
    exfn_(program, location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4i64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glProgramUniform4i64vNV: maybe extType_glProgramUniform4i64vNV
public func glProgramUniform4i64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform4i64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4ui64NV = func(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
internal var ext_glProgramUniform4ui64NV: maybe extType_glProgramUniform4ui64NV
public func glProgramUniform4ui64NV(program: GLuint, location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform4ui64NV
    exfn_(program, location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4ui64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glProgramUniform4ui64vNV: maybe extType_glProgramUniform4ui64vNV
public func glProgramUniform4ui64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniform4ui64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1i64NV = func(location: GLint, x: GLint64EXT)
internal var ext_glUniform1i64NV: maybe extType_glUniform1i64NV
public func glUniform1i64NV(location: GLint, x: GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform1i64NV
    exfn_(location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1i64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glUniform1i64vNV: maybe extType_glUniform1i64vNV
public func glUniform1i64vNV(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform1i64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1ui64NV = func(location: GLint, x: GLuint64EXT)
internal var ext_glUniform1ui64NV: maybe extType_glUniform1ui64NV
public func glUniform1ui64NV(location: GLint, x: GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform1ui64NV
    exfn_(location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1ui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glUniform1ui64vNV: maybe extType_glUniform1ui64vNV
public func glUniform1ui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform1ui64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2i64NV = func(location: GLint, x: GLint64EXT, y: GLint64EXT)
internal var ext_glUniform2i64NV: maybe extType_glUniform2i64NV
public func glUniform2i64NV(location: GLint, x: GLint64EXT, y: GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform2i64NV
    exfn_(location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2i64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glUniform2i64vNV: maybe extType_glUniform2i64vNV
public func glUniform2i64vNV(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform2i64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2ui64NV = func(location: GLint, x: GLuint64EXT, y: GLuint64EXT)
internal var ext_glUniform2ui64NV: maybe extType_glUniform2ui64NV
public func glUniform2ui64NV(location: GLint, x: GLuint64EXT, y: GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform2ui64NV
    exfn_(location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2ui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glUniform2ui64vNV: maybe extType_glUniform2ui64vNV
public func glUniform2ui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform2ui64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3i64NV = func(location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
internal var ext_glUniform3i64NV: maybe extType_glUniform3i64NV
public func glUniform3i64NV(location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform3i64NV
    exfn_(location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3i64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glUniform3i64vNV: maybe extType_glUniform3i64vNV
public func glUniform3i64vNV(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform3i64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3ui64NV = func(location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
internal var ext_glUniform3ui64NV: maybe extType_glUniform3ui64NV
public func glUniform3ui64NV(location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform3ui64NV
    exfn_(location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3ui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glUniform3ui64vNV: maybe extType_glUniform3ui64vNV
public func glUniform3ui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform3ui64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4i64NV = func(location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
internal var ext_glUniform4i64NV: maybe extType_glUniform4i64NV
public func glUniform4i64NV(location: GLint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform4i64NV
    exfn_(location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4i64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
internal var ext_glUniform4i64vNV: maybe extType_glUniform4i64vNV
public func glUniform4i64vNV(location: GLint, count: GLsizei, value: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glUniform4i64vNV
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4ui64NV = func(location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
internal var ext_glUniform4ui64NV: maybe extType_glUniform4ui64NV
public func glUniform4ui64NV(location: GLint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform4ui64NV
    exfn_(location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4ui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glUniform4ui64vNV: maybe extType_glUniform4ui64vNV
public func glUniform4ui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniform4ui64vNV
    exfn_(location, count, value)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_internalformat_sample_query ------------------- */

const GL_NV_internalformat_sample_query = 1
const GL_MULTISAMPLES_NV                = 0x9371
const GL_SUPERSAMPLE_SCALE_X_NV         = 0x9372
const GL_SUPERSAMPLE_SCALE_Y_NV         = 0x9373
const GL_CONFORMANT_NV                  = 0x9374

// BEGIN GENERATED ogl.nv.swg 16
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetInternalformatSampleivNV = func(target: GLenum, internalformat: GLenum, samples: GLsizei, pname: GLenum, count: GLsizei, params: maybe *GLint)
internal var ext_glGetInternalformatSampleivNV: maybe extType_glGetInternalformatSampleivNV
public func glGetInternalformatSampleivNV(target: GLenum, internalformat: GLenum, samples: GLsizei, pname: GLenum, count: GLsizei, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetInternalformatSampleivNV
    exfn_(target, internalformat, samples, pname, count, params)
}
// swc-format on
// END GENERATED

/* ------------------------ GL_NV_memory_attachment ------------------------ */

const GL_NV_memory_attachment           = 1
const GL_ATTACHED_MEMORY_OBJECT_NV      = 0x95A4
const GL_ATTACHED_MEMORY_OFFSET_NV      = 0x95A5
const GL_MEMORY_ATTACHABLE_ALIGNMENT_NV = 0x95A6
const GL_MEMORY_ATTACHABLE_SIZE_NV      = 0x95A7
const GL_MEMORY_ATTACHABLE_NV           = 0x95A8
const GL_DETACHED_MEMORY_INCARNATION_NV = 0x95A9
const GL_DETACHED_TEXTURES_NV           = 0x95AA
const GL_DETACHED_BUFFERS_NV            = 0x95AB
const GL_MAX_DETACHED_TEXTURES_NV       = 0x95AC
const GL_MAX_DETACHED_BUFFERS_NV        = 0x95AD

// BEGIN GENERATED ogl.nv.swg 17
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferAttachMemoryNV = func(target: GLenum, memory: GLuint, offset: GLuint64)
internal var ext_glBufferAttachMemoryNV: maybe extType_glBufferAttachMemoryNV
public func glBufferAttachMemoryNV(target: GLenum, memory: GLuint, offset: GLuint64)
{
    let exfn_ = unwrap ext_glBufferAttachMemoryNV
    exfn_(target, memory, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMemoryObjectDetachedResourcesuivNV = func(memory: GLuint, pname: GLenum, first: GLint, count: GLsizei, params: maybe *GLuint)
internal var ext_glGetMemoryObjectDetachedResourcesuivNV: maybe extType_glGetMemoryObjectDetachedResourcesuivNV
public func glGetMemoryObjectDetachedResourcesuivNV(memory: GLuint, pname: GLenum, first: GLint, count: GLsizei, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetMemoryObjectDetachedResourcesuivNV
    exfn_(memory, pname, first, count, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferAttachMemoryNV = func(buffer: GLuint, memory: GLuint, offset: GLuint64)
internal var ext_glNamedBufferAttachMemoryNV: maybe extType_glNamedBufferAttachMemoryNV
public func glNamedBufferAttachMemoryNV(buffer: GLuint, memory: GLuint, offset: GLuint64)
{
    let exfn_ = unwrap ext_glNamedBufferAttachMemoryNV
    exfn_(buffer, memory, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glResetMemoryObjectParameterNV = func(memory: GLuint, pname: GLenum)
internal var ext_glResetMemoryObjectParameterNV: maybe extType_glResetMemoryObjectParameterNV
public func glResetMemoryObjectParameterNV(memory: GLuint, pname: GLenum)
{
    let exfn_ = unwrap ext_glResetMemoryObjectParameterNV
    exfn_(memory, pname)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexAttachMemoryNV = func(target: GLenum, memory: GLuint, offset: GLuint64)
internal var ext_glTexAttachMemoryNV: maybe extType_glTexAttachMemoryNV
public func glTexAttachMemoryNV(target: GLenum, memory: GLuint, offset: GLuint64)
{
    let exfn_ = unwrap ext_glTexAttachMemoryNV
    exfn_(target, memory, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureAttachMemoryNV = func(texture: GLuint, memory: GLuint, offset: GLuint64)
internal var ext_glTextureAttachMemoryNV: maybe extType_glTextureAttachMemoryNV
public func glTextureAttachMemoryNV(texture: GLuint, memory: GLuint, offset: GLuint64)
{
    let exfn_ = unwrap ext_glTextureAttachMemoryNV
    exfn_(texture, memory, offset)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_NV_memory_object_sparse ----------------------- */

const GL_NV_memory_object_sparse = 1

// BEGIN GENERATED ogl.nv.swg 18
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferPageCommitmentMemNV = func(target: GLenum, offset: GLintptr, size: GLsizeiptr, memory: GLuint, memOffset: GLuint64, commit: GLboolean)
internal var ext_glBufferPageCommitmentMemNV: maybe extType_glBufferPageCommitmentMemNV
public func glBufferPageCommitmentMemNV(target: GLenum, offset: GLintptr, size: GLsizeiptr, memory: GLuint, memOffset: GLuint64, commit: GLboolean)
{
    let exfn_ = unwrap ext_glBufferPageCommitmentMemNV
    exfn_(target, offset, size, memory, memOffset, commit)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferPageCommitmentMemNV = func(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, memory: GLuint, memOffset: GLuint64, commit: GLboolean)
internal var ext_glNamedBufferPageCommitmentMemNV: maybe extType_glNamedBufferPageCommitmentMemNV
public func glNamedBufferPageCommitmentMemNV(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, memory: GLuint, memOffset: GLuint64, commit: GLboolean)
{
    let exfn_ = unwrap ext_glNamedBufferPageCommitmentMemNV
    exfn_(buffer, offset, size, memory, memOffset, commit)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexPageCommitmentMemNV = func(target: GLenum, layer: GLint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, memory: GLuint, offset: GLuint64, commit: GLboolean)
internal var ext_glTexPageCommitmentMemNV: maybe extType_glTexPageCommitmentMemNV
public func glTexPageCommitmentMemNV(target: GLenum, layer: GLint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, memory: GLuint, offset: GLuint64, commit: GLboolean)
{
    let exfn_ = unwrap ext_glTexPageCommitmentMemNV
    exfn_(target, layer, level, xoffset, yoffset, zoffset, width, height, depth, memory, offset, commit)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexturePageCommitmentMemNV = func(texture: GLuint, layer: GLint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, memory: GLuint, offset: GLuint64, commit: GLboolean)
internal var ext_glTexturePageCommitmentMemNV: maybe extType_glTexturePageCommitmentMemNV
public func glTexturePageCommitmentMemNV(texture: GLuint, layer: GLint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, memory: GLuint, offset: GLuint64, commit: GLboolean)
{
    let exfn_ = unwrap ext_glTexturePageCommitmentMemNV
    exfn_(texture, layer, level, xoffset, yoffset, zoffset, width, height, depth, memory, offset, commit)
}
// swc-format on
// END GENERATED

/* --------------------------- GL_NV_mesh_shader --------------------------- */

const GL_NV_mesh_shader                                     = 1
const GL_MESH_SHADER_NV                                     = 0x9559
const GL_TASK_SHADER_NV                                     = 0x955A
const GL_MAX_MESH_UNIFORM_BLOCKS_NV                         = 0x8E60
const GL_MAX_MESH_TEXTURE_IMAGE_UNITS_NV                    = 0x8E61
const GL_MAX_MESH_IMAGE_UNIFORMS_NV                         = 0x8E62
const GL_MAX_MESH_UNIFORM_COMPONENTS_NV                     = 0x8E63
const GL_MAX_MESH_ATOMIC_COUNTER_BUFFERS_NV                 = 0x8E64
const GL_MAX_MESH_ATOMIC_COUNTERS_NV                        = 0x8E65
const GL_MAX_MESH_SHADER_STORAGE_BLOCKS_NV                  = 0x8E66
const GL_MAX_COMBINED_MESH_UNIFORM_COMPONENTS_NV            = 0x8E67
const GL_MAX_TASK_UNIFORM_BLOCKS_NV                         = 0x8E68
const GL_MAX_TASK_TEXTURE_IMAGE_UNITS_NV                    = 0x8E69
const GL_MAX_TASK_IMAGE_UNIFORMS_NV                         = 0x8E6A
const GL_MAX_TASK_UNIFORM_COMPONENTS_NV                     = 0x8E6B
const GL_MAX_TASK_ATOMIC_COUNTER_BUFFERS_NV                 = 0x8E6C
const GL_MAX_TASK_ATOMIC_COUNTERS_NV                        = 0x8E6D
const GL_MAX_TASK_SHADER_STORAGE_BLOCKS_NV                  = 0x8E6E
const GL_MAX_COMBINED_TASK_UNIFORM_COMPONENTS_NV            = 0x8E6F
const GL_MAX_MESH_WORK_GROUP_INVOCATIONS_NV                 = 0x95A2
const GL_MAX_TASK_WORK_GROUP_INVOCATIONS_NV                 = 0x95A3
const GL_MAX_MESH_TOTAL_MEMORY_SIZE_NV                      = 0x9536
const GL_MAX_TASK_TOTAL_MEMORY_SIZE_NV                      = 0x9537
const GL_MAX_MESH_OUTPUT_VERTICES_NV                        = 0x9538
const GL_MAX_MESH_OUTPUT_PRIMITIVES_NV                      = 0x9539
const GL_MAX_TASK_OUTPUT_COUNT_NV                           = 0x953A
const GL_MAX_DRAW_MESH_TASKS_COUNT_NV                       = 0x953D
const GL_MAX_MESH_VIEWS_NV                                  = 0x9557
const GL_MESH_OUTPUT_PER_VERTEX_GRANULARITY_NV              = 0x92DF
const GL_MESH_OUTPUT_PER_PRIMITIVE_GRANULARITY_NV           = 0x9543
const GL_MAX_MESH_WORK_GROUP_SIZE_NV                        = 0x953B
const GL_MAX_TASK_WORK_GROUP_SIZE_NV                        = 0x953C
const GL_MESH_WORK_GROUP_SIZE_NV                            = 0x953E
const GL_TASK_WORK_GROUP_SIZE_NV                            = 0x953F
const GL_MESH_VERTICES_OUT_NV                               = 0x9579
const GL_MESH_PRIMITIVES_OUT_NV                             = 0x957A
const GL_MESH_OUTPUT_TYPE_NV                                = 0x957B
const GL_UNIFORM_BLOCK_REFERENCED_BY_MESH_SHADER_NV         = 0x959C
const GL_UNIFORM_BLOCK_REFERENCED_BY_TASK_SHADER_NV         = 0x959D
const GL_REFERENCED_BY_MESH_SHADER_NV                       = 0x95A0
const GL_REFERENCED_BY_TASK_SHADER_NV                       = 0x95A1
const GL_MESH_SHADER_BIT_NV                                 = 0x00000040
const GL_TASK_SHADER_BIT_NV                                 = 0x00000080
const GL_MESH_SUBROUTINE_NV                                 = 0x957C
const GL_TASK_SUBROUTINE_NV                                 = 0x957D
const GL_MESH_SUBROUTINE_UNIFORM_NV                         = 0x957E
const GL_TASK_SUBROUTINE_UNIFORM_NV                         = 0x957F
const GL_ATOMIC_COUNTER_BUFFER_REFERENCED_BY_MESH_SHADER_NV = 0x959E
const GL_ATOMIC_COUNTER_BUFFER_REFERENCED_BY_TASK_SHADER_NV = 0x959F

// BEGIN GENERATED ogl.nv.swg 19
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawMeshTasksIndirectNV = func(indirect: GLintptr)
internal var ext_glDrawMeshTasksIndirectNV: maybe extType_glDrawMeshTasksIndirectNV
public func glDrawMeshTasksIndirectNV(indirect: GLintptr)
{
    let exfn_ = unwrap ext_glDrawMeshTasksIndirectNV
    exfn_(indirect)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawMeshTasksNV = func(first: GLuint, count: GLuint)
internal var ext_glDrawMeshTasksNV: maybe extType_glDrawMeshTasksNV
public func glDrawMeshTasksNV(first: GLuint, count: GLuint)
{
    let exfn_ = unwrap ext_glDrawMeshTasksNV
    exfn_(first, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawMeshTasksIndirectCountNV = func(indirect: GLintptr, drawcount: GLintptr, maxdrawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawMeshTasksIndirectCountNV: maybe extType_glMultiDrawMeshTasksIndirectCountNV
public func glMultiDrawMeshTasksIndirectCountNV(indirect: GLintptr, drawcount: GLintptr, maxdrawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawMeshTasksIndirectCountNV
    exfn_(indirect, drawcount, maxdrawcount, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawMeshTasksIndirectNV = func(indirect: GLintptr, drawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawMeshTasksIndirectNV: maybe extType_glMultiDrawMeshTasksIndirectNV
public func glMultiDrawMeshTasksIndirectNV(indirect: GLintptr, drawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawMeshTasksIndirectNV
    exfn_(indirect, drawcount, stride)
}
// swc-format on
// END GENERATED

/* ------------------------- GL_NV_path_rendering -------------------------- */

const GL_NV_path_rendering                       = 1
const GL_PATH_FORMAT_SVG_NV                      = 0x9070
const GL_PATH_FORMAT_PS_NV                       = 0x9071
const GL_STANDARD_FONT_NAME_NV                   = 0x9072
const GL_SYSTEM_FONT_NAME_NV                     = 0x9073
const GL_FILE_NAME_NV                            = 0x9074
const GL_PATH_STROKE_WIDTH_NV                    = 0x9075
const GL_PATH_END_CAPS_NV                        = 0x9076
const GL_PATH_INITIAL_END_CAP_NV                 = 0x9077
const GL_PATH_TERMINAL_END_CAP_NV                = 0x9078
const GL_PATH_JOIN_STYLE_NV                      = 0x9079
const GL_PATH_MITER_LIMIT_NV                     = 0x907A
const GL_PATH_DASH_CAPS_NV                       = 0x907B
const GL_PATH_INITIAL_DASH_CAP_NV                = 0x907C
const GL_PATH_TERMINAL_DASH_CAP_NV               = 0x907D
const GL_PATH_DASH_OFFSET_NV                     = 0x907E
const GL_PATH_CLIENT_LENGTH_NV                   = 0x907F
const GL_PATH_FILL_MODE_NV                       = 0x9080
const GL_PATH_FILL_MASK_NV                       = 0x9081
const GL_PATH_FILL_COVER_MODE_NV                 = 0x9082
const GL_PATH_STROKE_COVER_MODE_NV               = 0x9083
const GL_PATH_STROKE_MASK_NV                     = 0x9084
const GL_COUNT_UP_NV                             = 0x9088
const GL_COUNT_DOWN_NV                           = 0x9089
const GL_PATH_OBJECT_BOUNDING_BOX_NV             = 0x908A
const GL_CONVEX_HULL_NV                          = 0x908B
const GL_BOUNDING_BOX_NV                         = 0x908D
const GL_TRANSLATE_X_NV                          = 0x908E
const GL_TRANSLATE_Y_NV                          = 0x908F
const GL_TRANSLATE_2D_NV                         = 0x9090
const GL_TRANSLATE_3D_NV                         = 0x9091
const GL_AFFINE_2D_NV                            = 0x9092
const GL_AFFINE_3D_NV                            = 0x9094
const GL_TRANSPOSE_AFFINE_2D_NV                  = 0x9096
const GL_TRANSPOSE_AFFINE_3D_NV                  = 0x9098
const GL_UTF8_NV                                 = 0x909A
const GL_UTF16_NV                                = 0x909B
const GL_BOUNDING_BOX_OF_BOUNDING_BOXES_NV       = 0x909C
const GL_PATH_COMMAND_COUNT_NV                   = 0x909D
const GL_PATH_COORD_COUNT_NV                     = 0x909E
const GL_PATH_DASH_ARRAY_COUNT_NV                = 0x909F
const GL_PATH_COMPUTED_LENGTH_NV                 = 0x90A0
const GL_PATH_FILL_BOUNDING_BOX_NV               = 0x90A1
const GL_PATH_STROKE_BOUNDING_BOX_NV             = 0x90A2
const GL_SQUARE_NV                               = 0x90A3
const GL_ROUND_NV                                = 0x90A4
const GL_TRIANGULAR_NV                           = 0x90A5
const GL_BEVEL_NV                                = 0x90A6
const GL_MITER_REVERT_NV                         = 0x90A7
const GL_MITER_TRUNCATE_NV                       = 0x90A8
const GL_SKIP_MISSING_GLYPH_NV                   = 0x90A9
const GL_USE_MISSING_GLYPH_NV                    = 0x90AA
const GL_PATH_ERROR_POSITION_NV                  = 0x90AB
const GL_ACCUM_ADJACENT_PAIRS_NV                 = 0x90AD
const GL_ADJACENT_PAIRS_NV                       = 0x90AE
const GL_FIRST_TO_REST_NV                        = 0x90AF
const GL_PATH_GEN_MODE_NV                        = 0x90B0
const GL_PATH_GEN_COEFF_NV                       = 0x90B1
const GL_PATH_GEN_COMPONENTS_NV                  = 0x90B3
const GL_PATH_STENCIL_FUNC_NV                    = 0x90B7
const GL_PATH_STENCIL_REF_NV                     = 0x90B8
const GL_PATH_STENCIL_VALUE_MASK_NV              = 0x90B9
const GL_PATH_STENCIL_DEPTH_OFFSET_FACTOR_NV     = 0x90BD
const GL_PATH_STENCIL_DEPTH_OFFSET_UNITS_NV      = 0x90BE
const GL_PATH_COVER_DEPTH_FUNC_NV                = 0x90BF
const GL_PATH_DASH_OFFSET_RESET_NV               = 0x90B4
const GL_MOVE_TO_RESETS_NV                       = 0x90B5
const GL_MOVE_TO_CONTINUES_NV                    = 0x90B6
const GL_CLOSE_PATH_NV                           = 0x00
const GL_MOVE_TO_NV                              = 0x02
const GL_RELATIVE_MOVE_TO_NV                     = 0x03
const GL_LINE_TO_NV                              = 0x04
const GL_RELATIVE_LINE_TO_NV                     = 0x05
const GL_HORIZONTAL_LINE_TO_NV                   = 0x06
const GL_RELATIVE_HORIZONTAL_LINE_TO_NV          = 0x07
const GL_VERTICAL_LINE_TO_NV                     = 0x08
const GL_RELATIVE_VERTICAL_LINE_TO_NV            = 0x09
const GL_QUADRATIC_CURVE_TO_NV                   = 0x0A
const GL_RELATIVE_QUADRATIC_CURVE_TO_NV          = 0x0B
const GL_CUBIC_CURVE_TO_NV                       = 0x0C
const GL_RELATIVE_CUBIC_CURVE_TO_NV              = 0x0D
const GL_SMOOTH_QUADRATIC_CURVE_TO_NV            = 0x0E
const GL_RELATIVE_SMOOTH_QUADRATIC_CURVE_TO_NV   = 0x0F
const GL_SMOOTH_CUBIC_CURVE_TO_NV                = 0x10
const GL_RELATIVE_SMOOTH_CUBIC_CURVE_TO_NV       = 0x11
const GL_SMALL_CCW_ARC_TO_NV                     = 0x12
const GL_RELATIVE_SMALL_CCW_ARC_TO_NV            = 0x13
const GL_SMALL_CW_ARC_TO_NV                      = 0x14
const GL_RELATIVE_SMALL_CW_ARC_TO_NV             = 0x15
const GL_LARGE_CCW_ARC_TO_NV                     = 0x16
const GL_RELATIVE_LARGE_CCW_ARC_TO_NV            = 0x17
const GL_LARGE_CW_ARC_TO_NV                      = 0x18
const GL_RELATIVE_LARGE_CW_ARC_TO_NV             = 0x19
const GL_RESTART_PATH_NV                         = 0xF0
const GL_DUP_FIRST_CUBIC_CURVE_TO_NV             = 0xF2
const GL_DUP_LAST_CUBIC_CURVE_TO_NV              = 0xF4
const GL_RECT_NV                                 = 0xF6
const GL_CIRCULAR_CCW_ARC_TO_NV                  = 0xF8
const GL_CIRCULAR_CW_ARC_TO_NV                   = 0xFA
const GL_CIRCULAR_TANGENT_ARC_TO_NV              = 0xFC
const GL_ARC_TO_NV                               = 0xFE
const GL_RELATIVE_ARC_TO_NV                      = 0xFF
const GL_BOLD_BIT_NV                             = 0x01
const GL_ITALIC_BIT_NV                           = 0x02
const GL_GLYPH_WIDTH_BIT_NV                      = 0x01
const GL_GLYPH_HEIGHT_BIT_NV                     = 0x02
const GL_GLYPH_HORIZONTAL_BEARING_X_BIT_NV       = 0x04
const GL_GLYPH_HORIZONTAL_BEARING_Y_BIT_NV       = 0x08
const GL_GLYPH_HORIZONTAL_BEARING_ADVANCE_BIT_NV = 0x10
const GL_GLYPH_VERTICAL_BEARING_X_BIT_NV         = 0x20
const GL_GLYPH_VERTICAL_BEARING_Y_BIT_NV         = 0x40
const GL_GLYPH_VERTICAL_BEARING_ADVANCE_BIT_NV   = 0x80
const GL_GLYPH_HAS_KERNING_BIT_NV                = 0x100
const GL_FONT_X_MIN_BOUNDS_BIT_NV                = 0x00010000
const GL_FONT_Y_MIN_BOUNDS_BIT_NV                = 0x00020000
const GL_FONT_X_MAX_BOUNDS_BIT_NV                = 0x00040000
const GL_FONT_Y_MAX_BOUNDS_BIT_NV                = 0x00080000
const GL_FONT_UNITS_PER_EM_BIT_NV                = 0x00100000
const GL_FONT_ASCENDER_BIT_NV                    = 0x00200000
const GL_FONT_DESCENDER_BIT_NV                   = 0x00400000
const GL_FONT_HEIGHT_BIT_NV                      = 0x00800000
const GL_FONT_MAX_ADVANCE_WIDTH_BIT_NV           = 0x01000000
const GL_FONT_MAX_ADVANCE_HEIGHT_BIT_NV          = 0x02000000
const GL_FONT_UNDERLINE_POSITION_BIT_NV          = 0x04000000
const GL_FONT_UNDERLINE_THICKNESS_BIT_NV         = 0x08000000
const GL_FONT_HAS_KERNING_BIT_NV                 = 0x10000000
const GL_ROUNDED_RECT_NV                         = 0xE8
const GL_RELATIVE_ROUNDED_RECT_NV                = 0xE9
const GL_ROUNDED_RECT2_NV                        = 0xEA
const GL_RELATIVE_ROUNDED_RECT2_NV               = 0xEB
const GL_ROUNDED_RECT4_NV                        = 0xEC
const GL_RELATIVE_ROUNDED_RECT4_NV               = 0xED
const GL_ROUNDED_RECT8_NV                        = 0xEE
const GL_RELATIVE_ROUNDED_RECT8_NV               = 0xEF
const GL_RELATIVE_RECT_NV                        = 0xF7
const GL_FONT_GLYPHS_AVAILABLE_NV                = 0x9368
const GL_FONT_TARGET_UNAVAILABLE_NV              = 0x9369
const GL_FONT_UNAVAILABLE_NV                     = 0x936A
const GL_FONT_UNINTELLIGIBLE_NV                  = 0x936B
const GL_CONIC_CURVE_TO_NV                       = 0x1A
const GL_RELATIVE_CONIC_CURVE_TO_NV              = 0x1B
const GL_FONT_NUM_GLYPH_INDICES_BIT_NV           = 0x20000000
const GL_STANDARD_FONT_FORMAT_NV                 = 0x936C
const GL_PATH_PROJECTION_NV                      = 0x1701
const GL_PATH_MODELVIEW_NV                       = 0x1700
const GL_PATH_MODELVIEW_STACK_DEPTH_NV           = 0x0BA3
const GL_PATH_MODELVIEW_MATRIX_NV                = 0x0BA6
const GL_PATH_MAX_MODELVIEW_STACK_DEPTH_NV       = 0x0D36
const GL_PATH_TRANSPOSE_MODELVIEW_MATRIX_NV      = 0x84E3
const GL_PATH_PROJECTION_STACK_DEPTH_NV          = 0x0BA4
const GL_PATH_PROJECTION_MATRIX_NV               = 0x0BA7
const GL_PATH_MAX_PROJECTION_STACK_DEPTH_NV      = 0x0D38
const GL_PATH_TRANSPOSE_PROJECTION_MATRIX_NV     = 0x84E4
const GL_FRAGMENT_INPUT_NV                       = 0x936D

// BEGIN GENERATED ogl.nv.swg 20
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyPathNV = func(resultPath: GLuint, srcPath: GLuint)
internal var ext_glCopyPathNV: maybe extType_glCopyPathNV
public func glCopyPathNV(resultPath: GLuint, srcPath: GLuint)
{
    let exfn_ = unwrap ext_glCopyPathNV
    exfn_(resultPath, srcPath)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverFillPathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glCoverFillPathInstancedNV: maybe extType_glCoverFillPathInstancedNV
public func glCoverFillPathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glCoverFillPathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, coverMode, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverFillPathNV = func(path: GLuint, coverMode: GLenum)
internal var ext_glCoverFillPathNV: maybe extType_glCoverFillPathNV
public func glCoverFillPathNV(path: GLuint, coverMode: GLenum)
{
    let exfn_ = unwrap ext_glCoverFillPathNV
    exfn_(path, coverMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverStrokePathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glCoverStrokePathInstancedNV: maybe extType_glCoverStrokePathInstancedNV
public func glCoverStrokePathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glCoverStrokePathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, coverMode, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCoverStrokePathNV = func(path: GLuint, coverMode: GLenum)
internal var ext_glCoverStrokePathNV: maybe extType_glCoverStrokePathNV
public func glCoverStrokePathNV(path: GLuint, coverMode: GLenum)
{
    let exfn_ = unwrap ext_glCoverStrokePathNV
    exfn_(path, coverMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeletePathsNV = func(path: GLuint, range: GLsizei)
internal var ext_glDeletePathsNV: maybe extType_glDeletePathsNV
public func glDeletePathsNV(path: GLuint, range: GLsizei)
{
    let exfn_ = unwrap ext_glDeletePathsNV
    exfn_(path, range)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenPathsNV = func(range: GLsizei)->GLuint
internal var ext_glGenPathsNV: maybe extType_glGenPathsNV
public func glGenPathsNV(range: GLsizei)->GLuint
{
    let exfn_ = unwrap ext_glGenPathsNV
    return exfn_(range)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathCommandsNV = func(path: GLuint, commands: maybe *GLubyte)
internal var ext_glGetPathCommandsNV: maybe extType_glGetPathCommandsNV
public func glGetPathCommandsNV(path: GLuint, commands: maybe *GLubyte)
{
    let exfn_ = unwrap ext_glGetPathCommandsNV
    exfn_(path, commands)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathCoordsNV = func(path: GLuint, coords: maybe *GLfloat)
internal var ext_glGetPathCoordsNV: maybe extType_glGetPathCoordsNV
public func glGetPathCoordsNV(path: GLuint, coords: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathCoordsNV
    exfn_(path, coords)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathDashArrayNV = func(path: GLuint, dashArray: maybe *GLfloat)
internal var ext_glGetPathDashArrayNV: maybe extType_glGetPathDashArrayNV
public func glGetPathDashArrayNV(path: GLuint, dashArray: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathDashArrayNV
    exfn_(path, dashArray)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathLengthNV = func(path: GLuint, startSegment: GLsizei, numSegments: GLsizei)->GLfloat
internal var ext_glGetPathLengthNV: maybe extType_glGetPathLengthNV
public func glGetPathLengthNV(path: GLuint, startSegment: GLsizei, numSegments: GLsizei)->GLfloat
{
    let exfn_ = unwrap ext_glGetPathLengthNV
    return exfn_(path, startSegment, numSegments)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathMetricRangeNV = func(metricQueryMask: GLbitfield, firstPathName: GLuint, numPaths: GLsizei, stride: GLsizei, metrics: maybe *GLfloat)
internal var ext_glGetPathMetricRangeNV: maybe extType_glGetPathMetricRangeNV
public func glGetPathMetricRangeNV(metricQueryMask: GLbitfield, firstPathName: GLuint, numPaths: GLsizei, stride: GLsizei, metrics: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathMetricRangeNV
    exfn_(metricQueryMask, firstPathName, numPaths, stride, metrics)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathMetricsNV = func(metricQueryMask: GLbitfield, numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, stride: GLsizei, metrics: maybe *GLfloat)
internal var ext_glGetPathMetricsNV: maybe extType_glGetPathMetricsNV
public func glGetPathMetricsNV(metricQueryMask: GLbitfield, numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, stride: GLsizei, metrics: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathMetricsNV
    exfn_(metricQueryMask, numPaths, pathNameType, paths, pathBase, stride, metrics)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathParameterfvNV = func(path: GLuint, pname: GLenum, value: maybe *GLfloat)
internal var ext_glGetPathParameterfvNV: maybe extType_glGetPathParameterfvNV
public func glGetPathParameterfvNV(path: GLuint, pname: GLenum, value: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathParameterfvNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathParameterivNV = func(path: GLuint, pname: GLenum, value: maybe *GLint)
internal var ext_glGetPathParameterivNV: maybe extType_glGetPathParameterivNV
public func glGetPathParameterivNV(path: GLuint, pname: GLenum, value: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetPathParameterivNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPathSpacingNV = func(pathListMode: GLenum, numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, advanceScale: GLfloat, kerningScale: GLfloat, transformType: GLenum, returnedSpacing: maybe *GLfloat)
internal var ext_glGetPathSpacingNV: maybe extType_glGetPathSpacingNV
public func glGetPathSpacingNV(pathListMode: GLenum, numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, advanceScale: GLfloat, kerningScale: GLfloat, transformType: GLenum, returnedSpacing: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPathSpacingNV
    exfn_(pathListMode, numPaths, pathNameType, paths, pathBase, advanceScale, kerningScale, transformType, returnedSpacing)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourcefvNV = func(program: GLuint, programInterface: GLenum, index: GLuint, propCount: GLsizei, props: maybe *const GLenum, count: GLsizei, length: maybe *GLsizei, params: maybe *GLfloat)
internal var ext_glGetProgramResourcefvNV: maybe extType_glGetProgramResourcefvNV
public func glGetProgramResourcefvNV(program: GLuint, programInterface: GLenum, index: GLuint, propCount: GLsizei, props: maybe *const GLenum, count: GLsizei, length: maybe *GLsizei, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetProgramResourcefvNV
    exfn_(program, programInterface, index, propCount, props, count, length, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInterpolatePathsNV = func(resultPath: GLuint, pathA: GLuint, pathB: GLuint, weight: GLfloat)
internal var ext_glInterpolatePathsNV: maybe extType_glInterpolatePathsNV
public func glInterpolatePathsNV(resultPath: GLuint, pathA: GLuint, pathB: GLuint, weight: GLfloat)
{
    let exfn_ = unwrap ext_glInterpolatePathsNV
    exfn_(resultPath, pathA, pathB, weight)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsPathNV = func(path: GLuint)->GLboolean
internal var ext_glIsPathNV: maybe extType_glIsPathNV
public func glIsPathNV(path: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsPathNV
    return exfn_(path)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsPointInFillPathNV = func(path: GLuint, mask: GLuint, x: GLfloat, y: GLfloat)->GLboolean
internal var ext_glIsPointInFillPathNV: maybe extType_glIsPointInFillPathNV
public func glIsPointInFillPathNV(path: GLuint, mask: GLuint, x: GLfloat, y: GLfloat)->GLboolean
{
    let exfn_ = unwrap ext_glIsPointInFillPathNV
    return exfn_(path, mask, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsPointInStrokePathNV = func(path: GLuint, x: GLfloat, y: GLfloat)->GLboolean
internal var ext_glIsPointInStrokePathNV: maybe extType_glIsPointInStrokePathNV
public func glIsPointInStrokePathNV(path: GLuint, x: GLfloat, y: GLfloat)->GLboolean
{
    let exfn_ = unwrap ext_glIsPointInStrokePathNV
    return exfn_(path, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoad3x2fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixLoad3x2fNV: maybe extType_glMatrixLoad3x2fNV
public func glMatrixLoad3x2fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixLoad3x2fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoad3x3fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixLoad3x3fNV: maybe extType_glMatrixLoad3x3fNV
public func glMatrixLoad3x3fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixLoad3x3fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoadTranspose3x3fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixLoadTranspose3x3fNV: maybe extType_glMatrixLoadTranspose3x3fNV
public func glMatrixLoadTranspose3x3fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixLoadTranspose3x3fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMult3x2fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixMult3x2fNV: maybe extType_glMatrixMult3x2fNV
public func glMatrixMult3x2fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixMult3x2fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMult3x3fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixMult3x3fNV: maybe extType_glMatrixMult3x3fNV
public func glMatrixMult3x3fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixMult3x3fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMultTranspose3x3fNV = func(matrixMode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixMultTranspose3x3fNV: maybe extType_glMatrixMultTranspose3x3fNV
public func glMatrixMultTranspose3x3fNV(matrixMode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixMultTranspose3x3fNV
    exfn_(matrixMode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathCommandsNV = func(path: GLuint, numCommands: GLsizei, commands: maybe *const GLubyte, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
internal var ext_glPathCommandsNV: maybe extType_glPathCommandsNV
public func glPathCommandsNV(path: GLuint, numCommands: GLsizei, commands: maybe *const GLubyte, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
{
    let exfn_ = unwrap ext_glPathCommandsNV
    exfn_(path, numCommands, commands, numCoords, coordType, coords)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathCoordsNV = func(path: GLuint, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
internal var ext_glPathCoordsNV: maybe extType_glPathCoordsNV
public func glPathCoordsNV(path: GLuint, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
{
    let exfn_ = unwrap ext_glPathCoordsNV
    exfn_(path, numCoords, coordType, coords)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathCoverDepthFuncNV = func(funcValue: GLenum)
internal var ext_glPathCoverDepthFuncNV: maybe extType_glPathCoverDepthFuncNV
public func glPathCoverDepthFuncNV(funcValue: GLenum)
{
    let exfn_ = unwrap ext_glPathCoverDepthFuncNV
    exfn_(funcValue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathDashArrayNV = func(path: GLuint, dashCount: GLsizei, dashArray: maybe *const GLfloat)
internal var ext_glPathDashArrayNV: maybe extType_glPathDashArrayNV
public func glPathDashArrayNV(path: GLuint, dashCount: GLsizei, dashArray: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glPathDashArrayNV
    exfn_(path, dashCount, dashArray)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathGlyphIndexArrayNV = func(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, firstGlyphIndex: GLuint, numGlyphs: GLsizei, pathParameterTemplate: GLuint, emScale: GLfloat)->GLenum
internal var ext_glPathGlyphIndexArrayNV: maybe extType_glPathGlyphIndexArrayNV
public func glPathGlyphIndexArrayNV(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, firstGlyphIndex: GLuint, numGlyphs: GLsizei, pathParameterTemplate: GLuint, emScale: GLfloat)->GLenum
{
    let exfn_ = unwrap ext_glPathGlyphIndexArrayNV
    return exfn_(firstPathName, fontTarget, fontName, fontStyle, firstGlyphIndex, numGlyphs, pathParameterTemplate, emScale)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathGlyphIndexRangeNV = func(fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, pathParameterTemplate: GLuint, emScale: GLfloat, baseAndCount: maybe *GLuint)->GLenum
internal var ext_glPathGlyphIndexRangeNV: maybe extType_glPathGlyphIndexRangeNV
public func glPathGlyphIndexRangeNV(fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, pathParameterTemplate: GLuint, emScale: GLfloat, baseAndCount: maybe *GLuint)->GLenum
{
    let exfn_ = unwrap ext_glPathGlyphIndexRangeNV
    return exfn_(fontTarget, fontName, fontStyle, pathParameterTemplate, emScale, baseAndCount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathGlyphRangeNV = func(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, firstGlyph: GLuint, numGlyphs: GLsizei, handleMissingGlyphs: GLenum, pathParameterTemplate: GLuint, emScale: GLfloat)
internal var ext_glPathGlyphRangeNV: maybe extType_glPathGlyphRangeNV
public func glPathGlyphRangeNV(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, firstGlyph: GLuint, numGlyphs: GLsizei, handleMissingGlyphs: GLenum, pathParameterTemplate: GLuint, emScale: GLfloat)
{
    let exfn_ = unwrap ext_glPathGlyphRangeNV
    exfn_(firstPathName, fontTarget, fontName, fontStyle, firstGlyph, numGlyphs, handleMissingGlyphs, pathParameterTemplate, emScale)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathGlyphsNV = func(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, numGlyphs: GLsizei, type: GLenum, charcodes: maybe *const void, handleMissingGlyphs: GLenum, pathParameterTemplate: GLuint, emScale: GLfloat)
internal var ext_glPathGlyphsNV: maybe extType_glPathGlyphsNV
public func glPathGlyphsNV(firstPathName: GLuint, fontTarget: GLenum, fontName: maybe *const void, fontStyle: GLbitfield, numGlyphs: GLsizei, type: GLenum, charcodes: maybe *const void, handleMissingGlyphs: GLenum, pathParameterTemplate: GLuint, emScale: GLfloat)
{
    let exfn_ = unwrap ext_glPathGlyphsNV
    exfn_(firstPathName, fontTarget, fontName, fontStyle, numGlyphs, type, charcodes, handleMissingGlyphs, pathParameterTemplate, emScale)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathMemoryGlyphIndexArrayNV = func(firstPathName: GLuint, fontTarget: GLenum, fontSize: GLsizeiptr, fontData: maybe *const void, faceIndex: GLsizei, firstGlyphIndex: GLuint, numGlyphs: GLsizei, pathParameterTemplate: GLuint, emScale: GLfloat)->GLenum
internal var ext_glPathMemoryGlyphIndexArrayNV: maybe extType_glPathMemoryGlyphIndexArrayNV
public func glPathMemoryGlyphIndexArrayNV(firstPathName: GLuint, fontTarget: GLenum, fontSize: GLsizeiptr, fontData: maybe *const void, faceIndex: GLsizei, firstGlyphIndex: GLuint, numGlyphs: GLsizei, pathParameterTemplate: GLuint, emScale: GLfloat)->GLenum
{
    let exfn_ = unwrap ext_glPathMemoryGlyphIndexArrayNV
    return exfn_(firstPathName, fontTarget, fontSize, fontData, faceIndex, firstGlyphIndex, numGlyphs, pathParameterTemplate, emScale)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathParameterfNV = func(path: GLuint, pname: GLenum, value: GLfloat)
internal var ext_glPathParameterfNV: maybe extType_glPathParameterfNV
public func glPathParameterfNV(path: GLuint, pname: GLenum, value: GLfloat)
{
    let exfn_ = unwrap ext_glPathParameterfNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathParameterfvNV = func(path: GLuint, pname: GLenum, value: maybe *const GLfloat)
internal var ext_glPathParameterfvNV: maybe extType_glPathParameterfvNV
public func glPathParameterfvNV(path: GLuint, pname: GLenum, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glPathParameterfvNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathParameteriNV = func(path: GLuint, pname: GLenum, value: GLint)
internal var ext_glPathParameteriNV: maybe extType_glPathParameteriNV
public func glPathParameteriNV(path: GLuint, pname: GLenum, value: GLint)
{
    let exfn_ = unwrap ext_glPathParameteriNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathParameterivNV = func(path: GLuint, pname: GLenum, value: maybe *const GLint)
internal var ext_glPathParameterivNV: maybe extType_glPathParameterivNV
public func glPathParameterivNV(path: GLuint, pname: GLenum, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glPathParameterivNV
    exfn_(path, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathStencilDepthOffsetNV = func(factor: GLfloat, units: GLfloat)
internal var ext_glPathStencilDepthOffsetNV: maybe extType_glPathStencilDepthOffsetNV
public func glPathStencilDepthOffsetNV(factor: GLfloat, units: GLfloat)
{
    let exfn_ = unwrap ext_glPathStencilDepthOffsetNV
    exfn_(factor, units)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathStencilFuncNV = func(funcValue: GLenum, refValue: GLint, mask: GLuint)
internal var ext_glPathStencilFuncNV: maybe extType_glPathStencilFuncNV
public func glPathStencilFuncNV(funcValue: GLenum, refValue: GLint, mask: GLuint)
{
    let exfn_ = unwrap ext_glPathStencilFuncNV
    exfn_(funcValue, refValue, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathStringNV = func(path: GLuint, format: GLenum, length: GLsizei, pathString: maybe *const void)
internal var ext_glPathStringNV: maybe extType_glPathStringNV
public func glPathStringNV(path: GLuint, format: GLenum, length: GLsizei, pathString: maybe *const void)
{
    let exfn_ = unwrap ext_glPathStringNV
    exfn_(path, format, length, pathString)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathSubCommandsNV = func(path: GLuint, commandStart: GLsizei, commandsToDelete: GLsizei, numCommands: GLsizei, commands: maybe *const GLubyte, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
internal var ext_glPathSubCommandsNV: maybe extType_glPathSubCommandsNV
public func glPathSubCommandsNV(path: GLuint, commandStart: GLsizei, commandsToDelete: GLsizei, numCommands: GLsizei, commands: maybe *const GLubyte, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
{
    let exfn_ = unwrap ext_glPathSubCommandsNV
    exfn_(path, commandStart, commandsToDelete, numCommands, commands, numCoords, coordType, coords)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPathSubCoordsNV = func(path: GLuint, coordStart: GLsizei, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
internal var ext_glPathSubCoordsNV: maybe extType_glPathSubCoordsNV
public func glPathSubCoordsNV(path: GLuint, coordStart: GLsizei, numCoords: GLsizei, coordType: GLenum, coords: maybe *const void)
{
    let exfn_ = unwrap ext_glPathSubCoordsNV
    exfn_(path, coordStart, numCoords, coordType, coords)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointAlongPathNV = func(path: GLuint, startSegment: GLsizei, numSegments: GLsizei, distance: GLfloat, x: maybe *GLfloat, y: maybe *GLfloat, tangentX: maybe *GLfloat, tangentY: maybe *GLfloat)->GLboolean
internal var ext_glPointAlongPathNV: maybe extType_glPointAlongPathNV
public func glPointAlongPathNV(path: GLuint, startSegment: GLsizei, numSegments: GLsizei, distance: GLfloat, x: maybe *GLfloat, y: maybe *GLfloat, tangentX: maybe *GLfloat, tangentY: maybe *GLfloat)->GLboolean
{
    let exfn_ = unwrap ext_glPointAlongPathNV
    return exfn_(path, startSegment, numSegments, distance, x, y, tangentX, tangentY)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramPathFragmentInputGenNV = func(program: GLuint, location: GLint, genMode: GLenum, components: GLint, coeffs: maybe *const GLfloat)
internal var ext_glProgramPathFragmentInputGenNV: maybe extType_glProgramPathFragmentInputGenNV
public func glProgramPathFragmentInputGenNV(program: GLuint, location: GLint, genMode: GLenum, components: GLint, coeffs: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramPathFragmentInputGenNV
    exfn_(program, location, genMode, components, coeffs)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilFillPathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, fillMode: GLenum, mask: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glStencilFillPathInstancedNV: maybe extType_glStencilFillPathInstancedNV
public func glStencilFillPathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, fillMode: GLenum, mask: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glStencilFillPathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, fillMode, mask, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilFillPathNV = func(path: GLuint, fillMode: GLenum, mask: GLuint)
internal var ext_glStencilFillPathNV: maybe extType_glStencilFillPathNV
public func glStencilFillPathNV(path: GLuint, fillMode: GLenum, mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilFillPathNV
    exfn_(path, fillMode, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilStrokePathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, reference: GLint, mask: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glStencilStrokePathInstancedNV: maybe extType_glStencilStrokePathInstancedNV
public func glStencilStrokePathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, reference: GLint, mask: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glStencilStrokePathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, reference, mask, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilStrokePathNV = func(path: GLuint, reference: GLint, mask: GLuint)
internal var ext_glStencilStrokePathNV: maybe extType_glStencilStrokePathNV
public func glStencilStrokePathNV(path: GLuint, reference: GLint, mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilStrokePathNV
    exfn_(path, reference, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilThenCoverFillPathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, fillMode: GLenum, mask: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glStencilThenCoverFillPathInstancedNV: maybe extType_glStencilThenCoverFillPathInstancedNV
public func glStencilThenCoverFillPathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, fillMode: GLenum, mask: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glStencilThenCoverFillPathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, fillMode, mask, coverMode, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilThenCoverFillPathNV = func(path: GLuint, fillMode: GLenum, mask: GLuint, coverMode: GLenum)
internal var ext_glStencilThenCoverFillPathNV: maybe extType_glStencilThenCoverFillPathNV
public func glStencilThenCoverFillPathNV(path: GLuint, fillMode: GLenum, mask: GLuint, coverMode: GLenum)
{
    let exfn_ = unwrap ext_glStencilThenCoverFillPathNV
    exfn_(path, fillMode, mask, coverMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilThenCoverStrokePathInstancedNV = func(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, reference: GLint, mask: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glStencilThenCoverStrokePathInstancedNV: maybe extType_glStencilThenCoverStrokePathInstancedNV
public func glStencilThenCoverStrokePathInstancedNV(numPaths: GLsizei, pathNameType: GLenum, paths: maybe *const void, pathBase: GLuint, reference: GLint, mask: GLuint, coverMode: GLenum, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glStencilThenCoverStrokePathInstancedNV
    exfn_(numPaths, pathNameType, paths, pathBase, reference, mask, coverMode, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilThenCoverStrokePathNV = func(path: GLuint, reference: GLint, mask: GLuint, coverMode: GLenum)
internal var ext_glStencilThenCoverStrokePathNV: maybe extType_glStencilThenCoverStrokePathNV
public func glStencilThenCoverStrokePathNV(path: GLuint, reference: GLint, mask: GLuint, coverMode: GLenum)
{
    let exfn_ = unwrap ext_glStencilThenCoverStrokePathNV
    exfn_(path, reference, mask, coverMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTransformPathNV = func(resultPath: GLuint, srcPath: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
internal var ext_glTransformPathNV: maybe extType_glTransformPathNV
public func glTransformPathNV(resultPath: GLuint, srcPath: GLuint, transformType: GLenum, transformValues: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTransformPathNV
    exfn_(resultPath, srcPath, transformType, transformValues)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWeightPathsNV = func(resultPath: GLuint, numPaths: GLsizei, paths: maybe *const GLuint, weights: maybe *const GLfloat)
internal var ext_glWeightPathsNV: maybe extType_glWeightPathsNV
public func glWeightPathsNV(resultPath: GLuint, numPaths: GLsizei, paths: maybe *const GLuint, weights: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glWeightPathsNV
    exfn_(resultPath, numPaths, paths, weights)
}
// swc-format on
// END GENERATED

/* ------------------- GL_NV_path_rendering_shared_edge -------------------- */

const GL_NV_path_rendering_shared_edge = 1
const GL_SHARED_EDGE_NV = 0xC0

/* --------------------- GL_NV_primitive_shading_rate ---------------------- */

const GL_NV_primitive_shading_rate = 1
const GL_SHADING_RATE_IMAGE_PER_PRIMITIVE_NV = 0x95B1
const GL_SHADING_RATE_IMAGE_PALETTE_COUNT_NV = 0x95B2

/* ------------------ GL_NV_representative_fragment_test ------------------- */

const GL_NV_representative_fragment_test = 1
const GL_REPRESENTATIVE_FRAGMENT_TEST_NV = 0x937F

/* ------------------------ GL_NV_sample_locations ------------------------- */

const GL_NV_sample_locations                          = 1
const GL_SAMPLE_LOCATION_SUBPIXEL_BITS_NV             = 0x933D
const GL_SAMPLE_LOCATION_PIXEL_GRID_WIDTH_NV          = 0x933E
const GL_SAMPLE_LOCATION_PIXEL_GRID_HEIGHT_NV         = 0x933F
const GL_PROGRAMMABLE_SAMPLE_LOCATION_TABLE_SIZE_NV   = 0x9340
const GL_SAMPLE_LOCATION_NV                           = 0x8E50
const GL_PROGRAMMABLE_SAMPLE_LOCATION_NV              = 0x9341
const GL_FRAMEBUFFER_PROGRAMMABLE_SAMPLE_LOCATIONS_NV = 0x9342
const GL_FRAMEBUFFER_SAMPLE_LOCATION_PIXEL_GRID_NV    = 0x9343

// BEGIN GENERATED ogl.nv.swg 21
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferSampleLocationsfvNV = func(target: GLenum, start: GLuint, count: GLsizei, v: maybe *const GLfloat)
internal var ext_glFramebufferSampleLocationsfvNV: maybe extType_glFramebufferSampleLocationsfvNV
public func glFramebufferSampleLocationsfvNV(target: GLenum, start: GLuint, count: GLsizei, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glFramebufferSampleLocationsfvNV
    exfn_(target, start, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferSampleLocationsfvNV = func(framebuffer: GLuint, start: GLuint, count: GLsizei, v: maybe *const GLfloat)
internal var ext_glNamedFramebufferSampleLocationsfvNV: maybe extType_glNamedFramebufferSampleLocationsfvNV
public func glNamedFramebufferSampleLocationsfvNV(framebuffer: GLuint, start: GLuint, count: GLsizei, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glNamedFramebufferSampleLocationsfvNV
    exfn_(framebuffer, start, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glResolveDepthValuesNV = func()
internal var ext_glResolveDepthValuesNV: maybe extType_glResolveDepthValuesNV
public func glResolveDepthValuesNV()
{
    let exfn_ = unwrap ext_glResolveDepthValuesNV
    exfn_()
}
// swc-format on
// END GENERATED

/* ------------------ GL_NV_sample_mask_override_coverage ------------------ */

const GL_NV_sample_mask_override_coverage = 1

/* ------------------------ GL_NV_scissor_exclusive ------------------------ */

const GL_NV_scissor_exclusive      = 1
const GL_SCISSOR_TEST_EXCLUSIVE_NV = 0x9555
const GL_SCISSOR_BOX_EXCLUSIVE_NV  = 0x9556

// BEGIN GENERATED ogl.nv.swg 22
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glScissorExclusiveArrayvNV = func(first: GLuint, count: GLsizei, v: maybe *const GLint)
internal var ext_glScissorExclusiveArrayvNV: maybe extType_glScissorExclusiveArrayvNV
public func glScissorExclusiveArrayvNV(first: GLuint, count: GLsizei, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glScissorExclusiveArrayvNV
    exfn_(first, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScissorExclusiveNV = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glScissorExclusiveNV: maybe extType_glScissorExclusiveNV
public func glScissorExclusiveNV(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glScissorExclusiveNV
    exfn_(x, y, width, height)
}
// swc-format on
// END GENERATED

/* --------------------- GL_NV_shader_atomic_counters ---------------------- */

const GL_NV_shader_atomic_counters = 1

/* ----------------------- GL_NV_shader_atomic_float ----------------------- */

const GL_NV_shader_atomic_float = 1

/* ---------------------- GL_NV_shader_atomic_float64 ---------------------- */

const GL_NV_shader_atomic_float64 = 1

/* -------------------- GL_NV_shader_atomic_fp16_vector -------------------- */

const GL_NV_shader_atomic_fp16_vector = 1

/* ----------------------- GL_NV_shader_atomic_int64 ----------------------- */

const GL_NV_shader_atomic_int64 = 1

/* ----------------------- GL_NV_shader_buffer_load ------------------------ */

const GL_NV_shader_buffer_load        = 1
const GL_BUFFER_GPU_ADDRESS_NV        = 0x8F1D
const GL_GPU_ADDRESS_NV               = 0x8F34
const GL_MAX_SHADER_BUFFER_ADDRESS_NV = 0x8F35

// BEGIN GENERATED ogl.nv.swg 23
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBufferParameterui64vNV = func(target: GLenum, pname: GLenum, params: maybe *GLuint64EXT)
internal var ext_glGetBufferParameterui64vNV: maybe extType_glGetBufferParameterui64vNV
public func glGetBufferParameterui64vNV(target: GLenum, pname: GLenum, params: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetBufferParameterui64vNV
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetIntegerui64vNV = func(value: GLenum, result: maybe *GLuint64EXT)
internal var ext_glGetIntegerui64vNV: maybe extType_glGetIntegerui64vNV
public func glGetIntegerui64vNV(value: GLenum, result: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetIntegerui64vNV
    exfn_(value, result)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferParameterui64vNV = func(buffer: GLuint, pname: GLenum, params: maybe *GLuint64EXT)
internal var ext_glGetNamedBufferParameterui64vNV: maybe extType_glGetNamedBufferParameterui64vNV
public func glGetNamedBufferParameterui64vNV(buffer: GLuint, pname: GLenum, params: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetNamedBufferParameterui64vNV
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformui64vNV = func(program: GLuint, location: GLint, params: maybe *GLuint64EXT)
internal var ext_glGetUniformui64vNV: maybe extType_glGetUniformui64vNV
public func glGetUniformui64vNV(program: GLuint, location: GLint, params: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetUniformui64vNV
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsBufferResidentNV = func(target: GLenum)->GLboolean
internal var ext_glIsBufferResidentNV: maybe extType_glIsBufferResidentNV
public func glIsBufferResidentNV(target: GLenum)->GLboolean
{
    let exfn_ = unwrap ext_glIsBufferResidentNV
    return exfn_(target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsNamedBufferResidentNV = func(buffer: GLuint)->GLboolean
internal var ext_glIsNamedBufferResidentNV: maybe extType_glIsNamedBufferResidentNV
public func glIsNamedBufferResidentNV(buffer: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsNamedBufferResidentNV
    return exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeBufferNonResidentNV = func(target: GLenum)
internal var ext_glMakeBufferNonResidentNV: maybe extType_glMakeBufferNonResidentNV
public func glMakeBufferNonResidentNV(target: GLenum)
{
    let exfn_ = unwrap ext_glMakeBufferNonResidentNV
    exfn_(target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeBufferResidentNV = func(target: GLenum, access: GLenum)
internal var ext_glMakeBufferResidentNV: maybe extType_glMakeBufferResidentNV
public func glMakeBufferResidentNV(target: GLenum, access: GLenum)
{
    let exfn_ = unwrap ext_glMakeBufferResidentNV
    exfn_(target, access)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeNamedBufferNonResidentNV = func(buffer: GLuint)
internal var ext_glMakeNamedBufferNonResidentNV: maybe extType_glMakeNamedBufferNonResidentNV
public func glMakeNamedBufferNonResidentNV(buffer: GLuint)
{
    let exfn_ = unwrap ext_glMakeNamedBufferNonResidentNV
    exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMakeNamedBufferResidentNV = func(buffer: GLuint, access: GLenum)
internal var ext_glMakeNamedBufferResidentNV: maybe extType_glMakeNamedBufferResidentNV
public func glMakeNamedBufferResidentNV(buffer: GLuint, access: GLenum)
{
    let exfn_ = unwrap ext_glMakeNamedBufferResidentNV
    exfn_(buffer, access)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformui64NV = func(program: GLuint, location: GLint, value: GLuint64EXT)
internal var ext_glProgramUniformui64NV: maybe extType_glProgramUniformui64NV
public func glProgramUniformui64NV(program: GLuint, location: GLint, value: GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniformui64NV
    exfn_(program, location, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformui64vNV = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glProgramUniformui64vNV: maybe extType_glProgramUniformui64vNV
public func glProgramUniformui64vNV(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glProgramUniformui64vNV
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformui64NV = func(location: GLint, value: GLuint64EXT)
internal var ext_glUniformui64NV: maybe extType_glUniformui64NV
public func glUniformui64NV(location: GLint, value: GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniformui64NV
    exfn_(location, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformui64vNV = func(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
internal var ext_glUniformui64vNV: maybe extType_glUniformui64vNV
public func glUniformui64vNV(location: GLint, count: GLsizei, value: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glUniformui64vNV
    exfn_(location, count, value)
}
// swc-format on
// END GENERATED

/* ----------------------- GL_NV_shader_buffer_store ----------------------- */

const GL_NV_shader_buffer_store = 1
const GL_SHADER_GLOBAL_ACCESS_BARRIER_BIT_NV = 0x00000010

/* ------------------- GL_NV_shader_subgroup_partitioned ------------------- */

const GL_NV_shader_subgroup_partitioned      = 1
const GL_SUBGROUP_FEATURE_PARTITIONED_BIT_NV = 0x00000100

/* -------------------- GL_NV_shader_texture_footprint --------------------- */

const GL_NV_shader_texture_footprint = 1

/* ----------------------- GL_NV_shader_thread_group ----------------------- */

const GL_NV_shader_thread_group = 1
const GL_WARP_SIZE_NV           = 0x9339
const GL_WARPS_PER_SM_NV        = 0x933A
const GL_SM_COUNT_NV            = 0x933B

/* ---------------------- GL_NV_shader_thread_shuffle ---------------------- */

const GL_NV_shader_thread_shuffle = 1

/* ----------------------- GL_NV_shading_rate_image ------------------------ */

const GL_NV_shading_rate_image                       = 1
const GL_SHADING_RATE_IMAGE_NV                       = 0x9563
const GL_SHADING_RATE_NO_INVOCATIONS_NV              = 0x9564
const GL_SHADING_RATE_1_INVOCATION_PER_PIXEL_NV      = 0x9565
const GL_SHADING_RATE_1_INVOCATION_PER_1X2_PIXELS_NV = 0x9566
const GL_SHADING_RATE_1_INVOCATION_PER_2X1_PIXELS_NV = 0x9567
const GL_SHADING_RATE_1_INVOCATION_PER_2X2_PIXELS_NV = 0x9568
const GL_SHADING_RATE_1_INVOCATION_PER_2X4_PIXELS_NV = 0x9569
const GL_SHADING_RATE_1_INVOCATION_PER_4X2_PIXELS_NV = 0x956A
const GL_SHADING_RATE_1_INVOCATION_PER_4X4_PIXELS_NV = 0x956B
const GL_SHADING_RATE_2_INVOCATIONS_PER_PIXEL_NV     = 0x956C
const GL_SHADING_RATE_4_INVOCATIONS_PER_PIXEL_NV     = 0x956D
const GL_SHADING_RATE_8_INVOCATIONS_PER_PIXEL_NV     = 0x956E
const GL_SHADING_RATE_16_INVOCATIONS_PER_PIXEL_NV    = 0x956F
const GL_SHADING_RATE_IMAGE_BINDING_NV               = 0x955B
const GL_SHADING_RATE_IMAGE_TEXEL_WIDTH_NV           = 0x955C
const GL_SHADING_RATE_IMAGE_TEXEL_HEIGHT_NV          = 0x955D
const GL_SHADING_RATE_IMAGE_PALETTE_SIZE_NV          = 0x955E
const GL_MAX_COARSE_FRAGMENT_SAMPLES_NV              = 0x955F
const GL_SHADING_RATE_SAMPLE_ORDER_DEFAULT_NV        = 0x95AE
const GL_SHADING_RATE_SAMPLE_ORDER_PIXEL_MAJOR_NV    = 0x95AF
const GL_SHADING_RATE_SAMPLE_ORDER_SAMPLE_MAJOR_NV   = 0x95B0

// BEGIN GENERATED ogl.nv.swg 24
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindShadingRateImageNV = func(texture: GLuint)
internal var ext_glBindShadingRateImageNV: maybe extType_glBindShadingRateImageNV
public func glBindShadingRateImageNV(texture: GLuint)
{
    let exfn_ = unwrap ext_glBindShadingRateImageNV
    exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShadingRateImagePaletteNV = func(viewport: GLuint, entry: GLuint, rate: maybe *GLenum)
internal var ext_glGetShadingRateImagePaletteNV: maybe extType_glGetShadingRateImagePaletteNV
public func glGetShadingRateImagePaletteNV(viewport: GLuint, entry: GLuint, rate: maybe *GLenum)
{
    let exfn_ = unwrap ext_glGetShadingRateImagePaletteNV
    exfn_(viewport, entry, rate)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShadingRateSampleLocationivNV = func(rate: GLenum, samples: GLuint, index: GLuint, location: maybe *GLint)
internal var ext_glGetShadingRateSampleLocationivNV: maybe extType_glGetShadingRateSampleLocationivNV
public func glGetShadingRateSampleLocationivNV(rate: GLenum, samples: GLuint, index: GLuint, location: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetShadingRateSampleLocationivNV
    exfn_(rate, samples, index, location)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateImageBarrierNV = func(synchronize: GLboolean)
internal var ext_glShadingRateImageBarrierNV: maybe extType_glShadingRateImageBarrierNV
public func glShadingRateImageBarrierNV(synchronize: GLboolean)
{
    let exfn_ = unwrap ext_glShadingRateImageBarrierNV
    exfn_(synchronize)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateImagePaletteNV = func(viewport: GLuint, first: GLuint, count: GLsizei, rates: maybe *const GLenum)
internal var ext_glShadingRateImagePaletteNV: maybe extType_glShadingRateImagePaletteNV
public func glShadingRateImagePaletteNV(viewport: GLuint, first: GLuint, count: GLsizei, rates: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glShadingRateImagePaletteNV
    exfn_(viewport, first, count, rates)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateSampleOrderCustomNV = func(rate: GLenum, samples: GLuint, locations: maybe *const GLint)
internal var ext_glShadingRateSampleOrderCustomNV: maybe extType_glShadingRateSampleOrderCustomNV
public func glShadingRateSampleOrderCustomNV(rate: GLenum, samples: GLuint, locations: maybe *const GLint)
{
    let exfn_ = unwrap ext_glShadingRateSampleOrderCustomNV
    exfn_(rate, samples, locations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateSampleOrderNV = func(order: GLenum)
internal var ext_glShadingRateSampleOrderNV: maybe extType_glShadingRateSampleOrderNV
public func glShadingRateSampleOrderNV(order: GLenum)
{
    let exfn_ = unwrap ext_glShadingRateSampleOrderNV
    exfn_(order)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_NV_stereo_view_rendering ---------------------- */

const GL_NV_stereo_view_rendering = 1

/* ------------------------- GL_NV_texture_barrier ------------------------- */

const GL_NV_texture_barrier = 1

// BEGIN GENERATED ogl.nv.swg 25
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBarrierNV = func()
internal var ext_glTextureBarrierNV: maybe extType_glTextureBarrierNV
public func glTextureBarrierNV()
{
    let exfn_ = unwrap ext_glTextureBarrierNV
    exfn_()
}
// swc-format on
// END GENERATED

/* ------------------ GL_NV_texture_rectangle_compressed ------------------- */

const GL_NV_texture_rectangle_compressed = 1

/* ------------------ GL_NV_uniform_buffer_std430_layout ------------------- */

const GL_NV_uniform_buffer_std430_layout = 1

/* ------------------ GL_NV_uniform_buffer_unified_memory ------------------ */

const GL_NV_uniform_buffer_unified_memory = 1
const GL_UNIFORM_BUFFER_UNIFIED_NV        = 0x936E
const GL_UNIFORM_BUFFER_ADDRESS_NV        = 0x936F
const GL_UNIFORM_BUFFER_LENGTH_NV         = 0x9370

/* ------------------- GL_NV_vertex_attrib_integer_64bit ------------------- */

const GL_NV_vertex_attrib_integer_64bit = 1

// BEGIN GENERATED ogl.nv.swg 26
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribLi64vNV = func(index: GLuint, pname: GLenum, params: maybe *GLint64EXT)
internal var ext_glGetVertexAttribLi64vNV: maybe extType_glGetVertexAttribLi64vNV
public func glGetVertexAttribLi64vNV(index: GLuint, pname: GLenum, params: maybe *GLint64EXT)
{
    let exfn_ = unwrap ext_glGetVertexAttribLi64vNV
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribLui64vNV = func(index: GLuint, pname: GLenum, params: maybe *GLuint64EXT)
internal var ext_glGetVertexAttribLui64vNV: maybe extType_glGetVertexAttribLui64vNV
public func glGetVertexAttribLui64vNV(index: GLuint, pname: GLenum, params: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetVertexAttribLui64vNV
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1i64NV = func(index: GLuint, x: GLint64EXT)
internal var ext_glVertexAttribL1i64NV: maybe extType_glVertexAttribL1i64NV
public func glVertexAttribL1i64NV(index: GLuint, x: GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL1i64NV
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1i64vNV = func(index: GLuint, v: maybe *const GLint64EXT)
internal var ext_glVertexAttribL1i64vNV: maybe extType_glVertexAttribL1i64vNV
public func glVertexAttribL1i64vNV(index: GLuint, v: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL1i64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1ui64NV = func(index: GLuint, x: GLuint64EXT)
internal var ext_glVertexAttribL1ui64NV: maybe extType_glVertexAttribL1ui64NV
public func glVertexAttribL1ui64NV(index: GLuint, x: GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL1ui64NV
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1ui64vNV = func(index: GLuint, v: maybe *const GLuint64EXT)
internal var ext_glVertexAttribL1ui64vNV: maybe extType_glVertexAttribL1ui64vNV
public func glVertexAttribL1ui64vNV(index: GLuint, v: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL1ui64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2i64NV = func(index: GLuint, x: GLint64EXT, y: GLint64EXT)
internal var ext_glVertexAttribL2i64NV: maybe extType_glVertexAttribL2i64NV
public func glVertexAttribL2i64NV(index: GLuint, x: GLint64EXT, y: GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL2i64NV
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2i64vNV = func(index: GLuint, v: maybe *const GLint64EXT)
internal var ext_glVertexAttribL2i64vNV: maybe extType_glVertexAttribL2i64vNV
public func glVertexAttribL2i64vNV(index: GLuint, v: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL2i64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2ui64NV = func(index: GLuint, x: GLuint64EXT, y: GLuint64EXT)
internal var ext_glVertexAttribL2ui64NV: maybe extType_glVertexAttribL2ui64NV
public func glVertexAttribL2ui64NV(index: GLuint, x: GLuint64EXT, y: GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL2ui64NV
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2ui64vNV = func(index: GLuint, v: maybe *const GLuint64EXT)
internal var ext_glVertexAttribL2ui64vNV: maybe extType_glVertexAttribL2ui64vNV
public func glVertexAttribL2ui64vNV(index: GLuint, v: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL2ui64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3i64NV = func(index: GLuint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
internal var ext_glVertexAttribL3i64NV: maybe extType_glVertexAttribL3i64NV
public func glVertexAttribL3i64NV(index: GLuint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL3i64NV
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3i64vNV = func(index: GLuint, v: maybe *const GLint64EXT)
internal var ext_glVertexAttribL3i64vNV: maybe extType_glVertexAttribL3i64vNV
public func glVertexAttribL3i64vNV(index: GLuint, v: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL3i64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3ui64NV = func(index: GLuint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
internal var ext_glVertexAttribL3ui64NV: maybe extType_glVertexAttribL3ui64NV
public func glVertexAttribL3ui64NV(index: GLuint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL3ui64NV
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3ui64vNV = func(index: GLuint, v: maybe *const GLuint64EXT)
internal var ext_glVertexAttribL3ui64vNV: maybe extType_glVertexAttribL3ui64vNV
public func glVertexAttribL3ui64vNV(index: GLuint, v: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL3ui64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4i64NV = func(index: GLuint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
internal var ext_glVertexAttribL4i64NV: maybe extType_glVertexAttribL4i64NV
public func glVertexAttribL4i64NV(index: GLuint, x: GLint64EXT, y: GLint64EXT, z: GLint64EXT, w: GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL4i64NV
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4i64vNV = func(index: GLuint, v: maybe *const GLint64EXT)
internal var ext_glVertexAttribL4i64vNV: maybe extType_glVertexAttribL4i64vNV
public func glVertexAttribL4i64vNV(index: GLuint, v: maybe *const GLint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL4i64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4ui64NV = func(index: GLuint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
internal var ext_glVertexAttribL4ui64NV: maybe extType_glVertexAttribL4ui64NV
public func glVertexAttribL4ui64NV(index: GLuint, x: GLuint64EXT, y: GLuint64EXT, z: GLuint64EXT, w: GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL4ui64NV
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4ui64vNV = func(index: GLuint, v: maybe *const GLuint64EXT)
internal var ext_glVertexAttribL4ui64vNV: maybe extType_glVertexAttribL4ui64vNV
public func glVertexAttribL4ui64vNV(index: GLuint, v: maybe *const GLuint64EXT)
{
    let exfn_ = unwrap ext_glVertexAttribL4ui64vNV
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribLFormatNV = func(index: GLuint, size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glVertexAttribLFormatNV: maybe extType_glVertexAttribLFormatNV
public func glVertexAttribLFormatNV(index: GLuint, size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexAttribLFormatNV
    exfn_(index, size, type, stride)
}
// swc-format on
// END GENERATED

/* ------------------ GL_NV_vertex_buffer_unified_memory ------------------- */

const GL_NV_vertex_buffer_unified_memory  = 1
const GL_VERTEX_ATTRIB_ARRAY_UNIFIED_NV   = 0x8F1E
const GL_ELEMENT_ARRAY_UNIFIED_NV         = 0x8F1F
const GL_VERTEX_ATTRIB_ARRAY_ADDRESS_NV   = 0x8F20
const GL_VERTEX_ARRAY_ADDRESS_NV          = 0x8F21
const GL_NORMAL_ARRAY_ADDRESS_NV          = 0x8F22
const GL_COLOR_ARRAY_ADDRESS_NV           = 0x8F23
const GL_INDEX_ARRAY_ADDRESS_NV           = 0x8F24
const GL_TEXTURE_COORD_ARRAY_ADDRESS_NV   = 0x8F25
const GL_EDGE_FLAG_ARRAY_ADDRESS_NV       = 0x8F26
const GL_SECONDARY_COLOR_ARRAY_ADDRESS_NV = 0x8F27
const GL_FOG_COORD_ARRAY_ADDRESS_NV       = 0x8F28
const GL_ELEMENT_ARRAY_ADDRESS_NV         = 0x8F29
const GL_VERTEX_ATTRIB_ARRAY_LENGTH_NV    = 0x8F2A
const GL_VERTEX_ARRAY_LENGTH_NV           = 0x8F2B
const GL_NORMAL_ARRAY_LENGTH_NV           = 0x8F2C
const GL_COLOR_ARRAY_LENGTH_NV            = 0x8F2D
const GL_INDEX_ARRAY_LENGTH_NV            = 0x8F2E
const GL_TEXTURE_COORD_ARRAY_LENGTH_NV    = 0x8F2F
const GL_EDGE_FLAG_ARRAY_LENGTH_NV        = 0x8F30
const GL_SECONDARY_COLOR_ARRAY_LENGTH_NV  = 0x8F31
const GL_FOG_COORD_ARRAY_LENGTH_NV        = 0x8F32
const GL_ELEMENT_ARRAY_LENGTH_NV          = 0x8F33
const GL_DRAW_INDIRECT_UNIFIED_NV         = 0x8F40
const GL_DRAW_INDIRECT_ADDRESS_NV         = 0x8F41
const GL_DRAW_INDIRECT_LENGTH_NV          = 0x8F42

// BEGIN GENERATED ogl.nv.swg 27
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferAddressRangeNV = func(pname: GLenum, index: GLuint, address: GLuint64EXT, length: GLsizeiptr)
internal var ext_glBufferAddressRangeNV: maybe extType_glBufferAddressRangeNV
public func glBufferAddressRangeNV(pname: GLenum, index: GLuint, address: GLuint64EXT, length: GLsizeiptr)
{
    let exfn_ = unwrap ext_glBufferAddressRangeNV
    exfn_(pname, index, address, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColorFormatNV = func(size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glColorFormatNV: maybe extType_glColorFormatNV
public func glColorFormatNV(size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glColorFormatNV
    exfn_(size, type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEdgeFlagFormatNV = func(stride: GLsizei)
internal var ext_glEdgeFlagFormatNV: maybe extType_glEdgeFlagFormatNV
public func glEdgeFlagFormatNV(stride: GLsizei)
{
    let exfn_ = unwrap ext_glEdgeFlagFormatNV
    exfn_(stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoordFormatNV = func(type: GLenum, stride: GLsizei)
internal var ext_glFogCoordFormatNV: maybe extType_glFogCoordFormatNV
public func glFogCoordFormatNV(type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glFogCoordFormatNV
    exfn_(type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetIntegerui64i_vNV = func(value: GLenum, index: GLuint, result: maybe *GLuint64EXT)
internal var ext_glGetIntegerui64i_vNV: maybe extType_glGetIntegerui64i_vNV
public func glGetIntegerui64i_vNV(value: GLenum, index: GLuint, result: maybe *GLuint64EXT)
{
    let exfn_ = unwrap ext_glGetIntegerui64i_vNV
    exfn_(value, index, result)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexFormatNV = func(type: GLenum, stride: GLsizei)
internal var ext_glIndexFormatNV: maybe extType_glIndexFormatNV
public func glIndexFormatNV(type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glIndexFormatNV
    exfn_(type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormalFormatNV = func(type: GLenum, stride: GLsizei)
internal var ext_glNormalFormatNV: maybe extType_glNormalFormatNV
public func glNormalFormatNV(type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glNormalFormatNV
    exfn_(type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColorFormatNV = func(size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glSecondaryColorFormatNV: maybe extType_glSecondaryColorFormatNV
public func glSecondaryColorFormatNV(size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glSecondaryColorFormatNV
    exfn_(size, type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoordFormatNV = func(size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glTexCoordFormatNV: maybe extType_glTexCoordFormatNV
public func glTexCoordFormatNV(size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glTexCoordFormatNV
    exfn_(size, type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribFormatNV = func(index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei)
internal var ext_glVertexAttribFormatNV: maybe extType_glVertexAttribFormatNV
public func glVertexAttribFormatNV(index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexAttribFormatNV
    exfn_(index, size, type, normalized, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribIFormatNV = func(index: GLuint, size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glVertexAttribIFormatNV: maybe extType_glVertexAttribIFormatNV
public func glVertexAttribIFormatNV(index: GLuint, size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexAttribIFormatNV
    exfn_(index, size, type, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexFormatNV = func(size: GLint, type: GLenum, stride: GLsizei)
internal var ext_glVertexFormatNV: maybe extType_glVertexFormatNV
public func glVertexFormatNV(size: GLint, type: GLenum, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexFormatNV
    exfn_(size, type, stride)
}
// swc-format on
// END GENERATED

/* ------------------------- GL_NV_viewport_array2 ------------------------- */

const GL_NV_viewport_array2 = 1

/* ------------------------ GL_NV_viewport_swizzle ------------------------- */

const GL_NV_viewport_swizzle            = 1
const GL_VIEWPORT_SWIZZLE_POSITIVE_X_NV = 0x9350
const GL_VIEWPORT_SWIZZLE_NEGATIVE_X_NV = 0x9351
const GL_VIEWPORT_SWIZZLE_POSITIVE_Y_NV = 0x9352
const GL_VIEWPORT_SWIZZLE_NEGATIVE_Y_NV = 0x9353
const GL_VIEWPORT_SWIZZLE_POSITIVE_Z_NV = 0x9354
const GL_VIEWPORT_SWIZZLE_NEGATIVE_Z_NV = 0x9355
const GL_VIEWPORT_SWIZZLE_POSITIVE_W_NV = 0x9356
const GL_VIEWPORT_SWIZZLE_NEGATIVE_W_NV = 0x9357
const GL_VIEWPORT_SWIZZLE_X_NV          = 0x9358
const GL_VIEWPORT_SWIZZLE_Y_NV          = 0x9359
const GL_VIEWPORT_SWIZZLE_Z_NV          = 0x935A
const GL_VIEWPORT_SWIZZLE_W_NV          = 0x935B

// BEGIN GENERATED ogl.nv.swg 28
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glViewportSwizzleNV = func(index: GLuint, swizzlex: GLenum, swizzley: GLenum, swizzlez: GLenum, swizzlew: GLenum)
internal var ext_glViewportSwizzleNV: maybe extType_glViewportSwizzleNV
public func glViewportSwizzleNV(index: GLuint, swizzlex: GLenum, swizzley: GLenum, swizzlez: GLenum, swizzlew: GLenum)
{
    let exfn_ = unwrap ext_glViewportSwizzleNV
    exfn_(index, swizzlex, swizzley, swizzlez, swizzlew)
}
// swc-format on
// END GENERATED
