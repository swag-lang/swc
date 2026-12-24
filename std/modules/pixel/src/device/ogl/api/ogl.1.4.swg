#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.1.4.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendColor = func(red: GLclampf, green: GLclampf, blue: GLclampf, alpha: GLclampf)
internal var ext_glBlendColor: maybe extType_glBlendColor
public func glBlendColor(red: GLclampf, green: GLclampf, blue: GLclampf, alpha: GLclampf)
{
    let exfn_ = unwrap ext_glBlendColor
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendEquation = func(mode: GLenum)
internal var ext_glBlendEquation: maybe extType_glBlendEquation
public func glBlendEquation(mode: GLenum)
{
    let exfn_ = unwrap ext_glBlendEquation
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendFuncSeparate = func(sfactorRGB: GLenum, dfactorRGB: GLenum, sfactorAlpha: GLenum, dfactorAlpha: GLenum)
internal var ext_glBlendFuncSeparate: maybe extType_glBlendFuncSeparate
public func glBlendFuncSeparate(sfactorRGB: GLenum, dfactorRGB: GLenum, sfactorAlpha: GLenum, dfactorAlpha: GLenum)
{
    let exfn_ = unwrap ext_glBlendFuncSeparate
    exfn_(sfactorRGB, dfactorRGB, sfactorAlpha, dfactorAlpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoordPointer = func(type: GLenum, stride: GLsizei, pointer: maybe *const void)
internal var ext_glFogCoordPointer: maybe extType_glFogCoordPointer
public func glFogCoordPointer(type: GLenum, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glFogCoordPointer
    exfn_(type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoordd = func(coord: GLdouble)
internal var ext_glFogCoordd: maybe extType_glFogCoordd
public func glFogCoordd(coord: GLdouble)
{
    let exfn_ = unwrap ext_glFogCoordd
    exfn_(coord)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoorddv = func(coord: maybe *const GLdouble)
internal var ext_glFogCoorddv: maybe extType_glFogCoorddv
public func glFogCoorddv(coord: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glFogCoorddv
    exfn_(coord)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoordf = func(coord: GLfloat)
internal var ext_glFogCoordf: maybe extType_glFogCoordf
public func glFogCoordf(coord: GLfloat)
{
    let exfn_ = unwrap ext_glFogCoordf
    exfn_(coord)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogCoordfv = func(coord: maybe *const GLfloat)
internal var ext_glFogCoordfv: maybe extType_glFogCoordfv
public func glFogCoordfv(coord: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glFogCoordfv
    exfn_(coord)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawArrays = func(mode: GLenum, first: maybe *const GLint, count: maybe *const GLsizei, drawcount: GLsizei)
internal var ext_glMultiDrawArrays: maybe extType_glMultiDrawArrays
public func glMultiDrawArrays(mode: GLenum, first: maybe *const GLint, count: maybe *const GLsizei, drawcount: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawArrays
    exfn_(mode, first, count, drawcount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawElements = func(mode: GLenum, count: maybe *const GLsizei, type: GLenum, indices: maybe *const maybe *void, drawcount: GLsizei)
internal var ext_glMultiDrawElements: maybe extType_glMultiDrawElements
public func glMultiDrawElements(mode: GLenum, count: maybe *const GLsizei, type: GLenum, indices: maybe *const maybe *void, drawcount: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawElements
    exfn_(mode, count, type, indices, drawcount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointParameterf = func(pname: GLenum, param: GLfloat)
internal var ext_glPointParameterf: maybe extType_glPointParameterf
public func glPointParameterf(pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glPointParameterf
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointParameterfv = func(pname: GLenum, params: maybe *const GLfloat)
internal var ext_glPointParameterfv: maybe extType_glPointParameterfv
public func glPointParameterfv(pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glPointParameterfv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointParameteri = func(pname: GLenum, param: GLint)
internal var ext_glPointParameteri: maybe extType_glPointParameteri
public func glPointParameteri(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glPointParameteri
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointParameteriv = func(pname: GLenum, params: maybe *const GLint)
internal var ext_glPointParameteriv: maybe extType_glPointParameteriv
public func glPointParameteriv(pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glPointParameteriv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3b = func(red: GLbyte, green: GLbyte, blue: GLbyte)
internal var ext_glSecondaryColor3b: maybe extType_glSecondaryColor3b
public func glSecondaryColor3b(red: GLbyte, green: GLbyte, blue: GLbyte)
{
    let exfn_ = unwrap ext_glSecondaryColor3b
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3bv = func(v: maybe *const GLbyte)
internal var ext_glSecondaryColor3bv: maybe extType_glSecondaryColor3bv
public func glSecondaryColor3bv(v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glSecondaryColor3bv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3d = func(red: GLdouble, green: GLdouble, blue: GLdouble)
internal var ext_glSecondaryColor3d: maybe extType_glSecondaryColor3d
public func glSecondaryColor3d(red: GLdouble, green: GLdouble, blue: GLdouble)
{
    let exfn_ = unwrap ext_glSecondaryColor3d
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3dv = func(v: maybe *const GLdouble)
internal var ext_glSecondaryColor3dv: maybe extType_glSecondaryColor3dv
public func glSecondaryColor3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glSecondaryColor3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3f = func(red: GLfloat, green: GLfloat, blue: GLfloat)
internal var ext_glSecondaryColor3f: maybe extType_glSecondaryColor3f
public func glSecondaryColor3f(red: GLfloat, green: GLfloat, blue: GLfloat)
{
    let exfn_ = unwrap ext_glSecondaryColor3f
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3fv = func(v: maybe *const GLfloat)
internal var ext_glSecondaryColor3fv: maybe extType_glSecondaryColor3fv
public func glSecondaryColor3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glSecondaryColor3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3i = func(red: GLint, green: GLint, blue: GLint)
internal var ext_glSecondaryColor3i: maybe extType_glSecondaryColor3i
public func glSecondaryColor3i(red: GLint, green: GLint, blue: GLint)
{
    let exfn_ = unwrap ext_glSecondaryColor3i
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3iv = func(v: maybe *const GLint)
internal var ext_glSecondaryColor3iv: maybe extType_glSecondaryColor3iv
public func glSecondaryColor3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glSecondaryColor3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3s = func(red: GLshort, green: GLshort, blue: GLshort)
internal var ext_glSecondaryColor3s: maybe extType_glSecondaryColor3s
public func glSecondaryColor3s(red: GLshort, green: GLshort, blue: GLshort)
{
    let exfn_ = unwrap ext_glSecondaryColor3s
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3sv = func(v: maybe *const GLshort)
internal var ext_glSecondaryColor3sv: maybe extType_glSecondaryColor3sv
public func glSecondaryColor3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glSecondaryColor3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3ub = func(red: GLubyte, green: GLubyte, blue: GLubyte)
internal var ext_glSecondaryColor3ub: maybe extType_glSecondaryColor3ub
public func glSecondaryColor3ub(red: GLubyte, green: GLubyte, blue: GLubyte)
{
    let exfn_ = unwrap ext_glSecondaryColor3ub
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3ubv = func(v: maybe *const GLubyte)
internal var ext_glSecondaryColor3ubv: maybe extType_glSecondaryColor3ubv
public func glSecondaryColor3ubv(v: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glSecondaryColor3ubv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3ui = func(red: GLuint, green: GLuint, blue: GLuint)
internal var ext_glSecondaryColor3ui: maybe extType_glSecondaryColor3ui
public func glSecondaryColor3ui(red: GLuint, green: GLuint, blue: GLuint)
{
    let exfn_ = unwrap ext_glSecondaryColor3ui
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3uiv = func(v: maybe *const GLuint)
internal var ext_glSecondaryColor3uiv: maybe extType_glSecondaryColor3uiv
public func glSecondaryColor3uiv(v: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glSecondaryColor3uiv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3us = func(red: GLushort, green: GLushort, blue: GLushort)
internal var ext_glSecondaryColor3us: maybe extType_glSecondaryColor3us
public func glSecondaryColor3us(red: GLushort, green: GLushort, blue: GLushort)
{
    let exfn_ = unwrap ext_glSecondaryColor3us
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColor3usv = func(v: maybe *const GLushort)
internal var ext_glSecondaryColor3usv: maybe extType_glSecondaryColor3usv
public func glSecondaryColor3usv(v: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glSecondaryColor3usv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSecondaryColorPointer = func(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
internal var ext_glSecondaryColorPointer: maybe extType_glSecondaryColorPointer
public func glSecondaryColorPointer(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glSecondaryColorPointer
    exfn_(size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2d = func(x: GLdouble, y: GLdouble)
internal var ext_glWindowPos2d: maybe extType_glWindowPos2d
public func glWindowPos2d(x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glWindowPos2d
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2dv = func(p: maybe *const GLdouble)
internal var ext_glWindowPos2dv: maybe extType_glWindowPos2dv
public func glWindowPos2dv(p: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glWindowPos2dv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2f = func(x: GLfloat, y: GLfloat)
internal var ext_glWindowPos2f: maybe extType_glWindowPos2f
public func glWindowPos2f(x: GLfloat, y: GLfloat)
{
    let exfn_ = unwrap ext_glWindowPos2f
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2fv = func(p: maybe *const GLfloat)
internal var ext_glWindowPos2fv: maybe extType_glWindowPos2fv
public func glWindowPos2fv(p: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glWindowPos2fv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2i = func(x: GLint, y: GLint)
internal var ext_glWindowPos2i: maybe extType_glWindowPos2i
public func glWindowPos2i(x: GLint, y: GLint)
{
    let exfn_ = unwrap ext_glWindowPos2i
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2iv = func(p: maybe *const GLint)
internal var ext_glWindowPos2iv: maybe extType_glWindowPos2iv
public func glWindowPos2iv(p: maybe *const GLint)
{
    let exfn_ = unwrap ext_glWindowPos2iv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2s = func(x: GLshort, y: GLshort)
internal var ext_glWindowPos2s: maybe extType_glWindowPos2s
public func glWindowPos2s(x: GLshort, y: GLshort)
{
    let exfn_ = unwrap ext_glWindowPos2s
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos2sv = func(p: maybe *const GLshort)
internal var ext_glWindowPos2sv: maybe extType_glWindowPos2sv
public func glWindowPos2sv(p: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glWindowPos2sv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3d = func(x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glWindowPos3d: maybe extType_glWindowPos3d
public func glWindowPos3d(x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glWindowPos3d
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3dv = func(p: maybe *const GLdouble)
internal var ext_glWindowPos3dv: maybe extType_glWindowPos3dv
public func glWindowPos3dv(p: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glWindowPos3dv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3f = func(x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glWindowPos3f: maybe extType_glWindowPos3f
public func glWindowPos3f(x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glWindowPos3f
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3fv = func(p: maybe *const GLfloat)
internal var ext_glWindowPos3fv: maybe extType_glWindowPos3fv
public func glWindowPos3fv(p: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glWindowPos3fv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3i = func(x: GLint, y: GLint, z: GLint)
internal var ext_glWindowPos3i: maybe extType_glWindowPos3i
public func glWindowPos3i(x: GLint, y: GLint, z: GLint)
{
    let exfn_ = unwrap ext_glWindowPos3i
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3iv = func(p: maybe *const GLint)
internal var ext_glWindowPos3iv: maybe extType_glWindowPos3iv
public func glWindowPos3iv(p: maybe *const GLint)
{
    let exfn_ = unwrap ext_glWindowPos3iv
    exfn_(p)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3s = func(x: GLshort, y: GLshort, z: GLshort)
internal var ext_glWindowPos3s: maybe extType_glWindowPos3s
public func glWindowPos3s(x: GLshort, y: GLshort, z: GLshort)
{
    let exfn_ = unwrap ext_glWindowPos3s
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowPos3sv = func(p: maybe *const GLshort)
internal var ext_glWindowPos3sv: maybe extType_glWindowPos3sv
public func glWindowPos3sv(p: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glWindowPos3sv
    exfn_(p)
}
// swc-format on
// END GENERATED

const GL_BLEND_DST_RGB                 = 0x80C8
const GL_BLEND_SRC_RGB                 = 0x80C9
const GL_BLEND_DST_ALPHA               = 0x80CA
const GL_BLEND_SRC_ALPHA               = 0x80CB
const GL_POINT_SIZE_MIN                = 0x8126
const GL_POINT_SIZE_MAX                = 0x8127
const GL_POINT_FADE_THRESHOLD_SIZE     = 0x8128
const GL_POINT_DISTANCE_ATTENUATION    = 0x8129
const GL_GENERATE_MIPMAP               = 0x8191
const GL_GENERATE_MIPMAP_HINT          = 0x8192
const GL_DEPTH_COMPONENT16             = 0x81A5
const GL_DEPTH_COMPONENT24             = 0x81A6
const GL_DEPTH_COMPONENT32             = 0x81A7
const GL_MIRRORED_REPEAT               = 0x8370
const GL_FOG_COORDINATE_SOURCE         = 0x8450
const GL_FOG_COORDINATE                = 0x8451
const GL_FRAGMENT_DEPTH                = 0x8452
const GL_CURRENT_FOG_COORDINATE        = 0x8453
const GL_FOG_COORDINATE_ARRAY_TYPE     = 0x8454
const GL_FOG_COORDINATE_ARRAY_STRIDE   = 0x8455
const GL_FOG_COORDINATE_ARRAY_POINTER  = 0x8456
const GL_FOG_COORDINATE_ARRAY          = 0x8457
const GL_COLOR_SUM                     = 0x8458
const GL_CURRENT_SECONDARY_COLOR       = 0x8459
const GL_SECONDARY_COLOR_ARRAY_SIZE    = 0x845A
const GL_SECONDARY_COLOR_ARRAY_TYPE    = 0x845B
const GL_SECONDARY_COLOR_ARRAY_STRIDE  = 0x845C
const GL_SECONDARY_COLOR_ARRAY_POINTER = 0x845D
const GL_SECONDARY_COLOR_ARRAY         = 0x845E
const GL_MAX_TEXTURE_LOD_BIAS          = 0x84FD
const GL_TEXTURE_FILTER_CONTROL        = 0x8500
const GL_TEXTURE_LOD_BIAS              = 0x8501
const GL_INCR_WRAP                     = 0x8507
const GL_DECR_WRAP                     = 0x8508
const GL_TEXTURE_DEPTH_SIZE            = 0x884A
const GL_DEPTH_TEXTURE_MODE            = 0x884B
const GL_TEXTURE_COMPARE_MODE          = 0x884C
const GL_TEXTURE_COMPARE_FUNC          = 0x884D
const GL_COMPARE_R_TO_TEXTURE          = 0x884E
