#global public
#global if #os == Swag.TargetOs.Linux
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.1.1.linux.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glAccum = func(op: GLenum, value: GLfloat)
internal var ext_glAccum: maybe extType_glAccum
public func glAccum(op: GLenum, value: GLfloat)
{
    let exfn_ = unwrap ext_glAccum
    exfn_(op, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glAlphaFunc = func(fc: GLenum, refr: GLclampf)
internal var ext_glAlphaFunc: maybe extType_glAlphaFunc
public func glAlphaFunc(fc: GLenum, refr: GLclampf)
{
    let exfn_ = unwrap ext_glAlphaFunc
    exfn_(fc, refr)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glAreTexturesResident = func(n: GLsizei, textures: maybe *const GLuint, residences: maybe *GLboolean)->GLboolean
internal var ext_glAreTexturesResident: maybe extType_glAreTexturesResident
public func glAreTexturesResident(n: GLsizei, textures: maybe *const GLuint, residences: maybe *GLboolean)->GLboolean
{
    let exfn_ = unwrap ext_glAreTexturesResident
    return exfn_(n, textures, residences)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glArrayElement = func(i: GLint)
internal var ext_glArrayElement: maybe extType_glArrayElement
public func glArrayElement(i: GLint)
{
    let exfn_ = unwrap ext_glArrayElement
    exfn_(i)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBegin = func(mode: GLenum)
internal var ext_glBegin: maybe extType_glBegin
public func glBegin(mode: GLenum)
{
    let exfn_ = unwrap ext_glBegin
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindTexture = func(target: GLenum, texture: GLuint)
internal var ext_glBindTexture: maybe extType_glBindTexture
public func glBindTexture(target: GLenum, texture: GLuint)
{
    let exfn_ = unwrap ext_glBindTexture
    exfn_(target, texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBitmap = func(width: GLsizei, height: GLsizei, xorig: GLfloat, yorig: GLfloat, xmove: GLfloat, ymove: GLfloat, bitmap: maybe *const GLubyte)
internal var ext_glBitmap: maybe extType_glBitmap
public func glBitmap(width: GLsizei, height: GLsizei, xorig: GLfloat, yorig: GLfloat, xmove: GLfloat, ymove: GLfloat, bitmap: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glBitmap
    exfn_(width, height, xorig, yorig, xmove, ymove, bitmap)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendFunc = func(sfactor: GLenum, dfactor: GLenum)
internal var ext_glBlendFunc: maybe extType_glBlendFunc
public func glBlendFunc(sfactor: GLenum, dfactor: GLenum)
{
    let exfn_ = unwrap ext_glBlendFunc
    exfn_(sfactor, dfactor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCallList = func(list: GLuint)
internal var ext_glCallList: maybe extType_glCallList
public func glCallList(list: GLuint)
{
    let exfn_ = unwrap ext_glCallList
    exfn_(list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCallLists = func(n: GLsizei, type: GLenum, lists: maybe *const GLvoid)
internal var ext_glCallLists: maybe extType_glCallLists
public func glCallLists(n: GLsizei, type: GLenum, lists: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glCallLists
    exfn_(n, type, lists)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClear = func(mask: GLbitfield)
internal var ext_glClear: maybe extType_glClear
public func glClear(mask: GLbitfield)
{
    let exfn_ = unwrap ext_glClear
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearAccum = func(red: GLfloat, green: GLfloat, blue: GLfloat, alpha: GLfloat)
internal var ext_glClearAccum: maybe extType_glClearAccum
public func glClearAccum(red: GLfloat, green: GLfloat, blue: GLfloat, alpha: GLfloat)
{
    let exfn_ = unwrap ext_glClearAccum
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearColor = func(red: GLclampf, green: GLclampf, blue: GLclampf, alpha: GLclampf)
internal var ext_glClearColor: maybe extType_glClearColor
public func glClearColor(red: GLclampf, green: GLclampf, blue: GLclampf, alpha: GLclampf)
{
    let exfn_ = unwrap ext_glClearColor
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearDepth = func(depth: GLclampd)
internal var ext_glClearDepth: maybe extType_glClearDepth
public func glClearDepth(depth: GLclampd)
{
    let exfn_ = unwrap ext_glClearDepth
    exfn_(depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearIndex = func(c: GLfloat)
internal var ext_glClearIndex: maybe extType_glClearIndex
public func glClearIndex(c: GLfloat)
{
    let exfn_ = unwrap ext_glClearIndex
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearStencil = func(s: GLint)
internal var ext_glClearStencil: maybe extType_glClearStencil
public func glClearStencil(s: GLint)
{
    let exfn_ = unwrap ext_glClearStencil
    exfn_(s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClipPlane = func(plane: GLenum, equation: maybe *const GLdouble)
internal var ext_glClipPlane: maybe extType_glClipPlane
public func glClipPlane(plane: GLenum, equation: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glClipPlane
    exfn_(plane, equation)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3b = func(red: GLbyte, green: GLbyte, blue: GLbyte)
internal var ext_glColor3b: maybe extType_glColor3b
public func glColor3b(red: GLbyte, green: GLbyte, blue: GLbyte)
{
    let exfn_ = unwrap ext_glColor3b
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3bv = func(v: maybe *const GLbyte)
internal var ext_glColor3bv: maybe extType_glColor3bv
public func glColor3bv(v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glColor3bv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3d = func(red: GLdouble, green: GLdouble, blue: GLdouble)
internal var ext_glColor3d: maybe extType_glColor3d
public func glColor3d(red: GLdouble, green: GLdouble, blue: GLdouble)
{
    let exfn_ = unwrap ext_glColor3d
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3dv = func(v: maybe *const GLdouble)
internal var ext_glColor3dv: maybe extType_glColor3dv
public func glColor3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glColor3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3f = func(red: GLfloat, green: GLfloat, blue: GLfloat)
internal var ext_glColor3f: maybe extType_glColor3f
public func glColor3f(red: GLfloat, green: GLfloat, blue: GLfloat)
{
    let exfn_ = unwrap ext_glColor3f
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3fv = func(v: maybe *const GLfloat)
internal var ext_glColor3fv: maybe extType_glColor3fv
public func glColor3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glColor3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3i = func(red: GLint, green: GLint, blue: GLint)
internal var ext_glColor3i: maybe extType_glColor3i
public func glColor3i(red: GLint, green: GLint, blue: GLint)
{
    let exfn_ = unwrap ext_glColor3i
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3iv = func(v: maybe *const GLint)
internal var ext_glColor3iv: maybe extType_glColor3iv
public func glColor3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glColor3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3s = func(red: GLshort, green: GLshort, blue: GLshort)
internal var ext_glColor3s: maybe extType_glColor3s
public func glColor3s(red: GLshort, green: GLshort, blue: GLshort)
{
    let exfn_ = unwrap ext_glColor3s
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3sv = func(v: maybe *const GLshort)
internal var ext_glColor3sv: maybe extType_glColor3sv
public func glColor3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glColor3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3ub = func(red: GLubyte, green: GLubyte, blue: GLubyte)
internal var ext_glColor3ub: maybe extType_glColor3ub
public func glColor3ub(red: GLubyte, green: GLubyte, blue: GLubyte)
{
    let exfn_ = unwrap ext_glColor3ub
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3ubv = func(v: maybe *const GLubyte)
internal var ext_glColor3ubv: maybe extType_glColor3ubv
public func glColor3ubv(v: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glColor3ubv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3ui = func(red: GLuint, green: GLuint, blue: GLuint)
internal var ext_glColor3ui: maybe extType_glColor3ui
public func glColor3ui(red: GLuint, green: GLuint, blue: GLuint)
{
    let exfn_ = unwrap ext_glColor3ui
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3uiv = func(v: maybe *const GLuint)
internal var ext_glColor3uiv: maybe extType_glColor3uiv
public func glColor3uiv(v: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glColor3uiv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3us = func(red: GLushort, green: GLushort, blue: GLushort)
internal var ext_glColor3us: maybe extType_glColor3us
public func glColor3us(red: GLushort, green: GLushort, blue: GLushort)
{
    let exfn_ = unwrap ext_glColor3us
    exfn_(red, green, blue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor3usv = func(v: maybe *const GLushort)
internal var ext_glColor3usv: maybe extType_glColor3usv
public func glColor3usv(v: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glColor3usv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4b = func(red: GLbyte, green: GLbyte, blue: GLbyte, alpha: GLbyte)
internal var ext_glColor4b: maybe extType_glColor4b
public func glColor4b(red: GLbyte, green: GLbyte, blue: GLbyte, alpha: GLbyte)
{
    let exfn_ = unwrap ext_glColor4b
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4bv = func(v: maybe *const GLbyte)
internal var ext_glColor4bv: maybe extType_glColor4bv
public func glColor4bv(v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glColor4bv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4d = func(red: GLdouble, green: GLdouble, blue: GLdouble, alpha: GLdouble)
internal var ext_glColor4d: maybe extType_glColor4d
public func glColor4d(red: GLdouble, green: GLdouble, blue: GLdouble, alpha: GLdouble)
{
    let exfn_ = unwrap ext_glColor4d
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4dv = func(v: maybe *const GLdouble)
internal var ext_glColor4dv: maybe extType_glColor4dv
public func glColor4dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glColor4dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4f = func(red: GLfloat, green: GLfloat, blue: GLfloat, alpha: GLfloat)
internal var ext_glColor4f: maybe extType_glColor4f
public func glColor4f(red: GLfloat, green: GLfloat, blue: GLfloat, alpha: GLfloat)
{
    let exfn_ = unwrap ext_glColor4f
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4fv = func(v: maybe *const GLfloat)
internal var ext_glColor4fv: maybe extType_glColor4fv
public func glColor4fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glColor4fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4i = func(red: GLint, green: GLint, blue: GLint, alpha: GLint)
internal var ext_glColor4i: maybe extType_glColor4i
public func glColor4i(red: GLint, green: GLint, blue: GLint, alpha: GLint)
{
    let exfn_ = unwrap ext_glColor4i
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4iv = func(v: maybe *const GLint)
internal var ext_glColor4iv: maybe extType_glColor4iv
public func glColor4iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glColor4iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4s = func(red: GLshort, green: GLshort, blue: GLshort, alpha: GLshort)
internal var ext_glColor4s: maybe extType_glColor4s
public func glColor4s(red: GLshort, green: GLshort, blue: GLshort, alpha: GLshort)
{
    let exfn_ = unwrap ext_glColor4s
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4sv = func(v: maybe *const GLshort)
internal var ext_glColor4sv: maybe extType_glColor4sv
public func glColor4sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glColor4sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4ub = func(red: GLubyte, green: GLubyte, blue: GLubyte, alpha: GLubyte)
internal var ext_glColor4ub: maybe extType_glColor4ub
public func glColor4ub(red: GLubyte, green: GLubyte, blue: GLubyte, alpha: GLubyte)
{
    let exfn_ = unwrap ext_glColor4ub
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4ubv = func(v: maybe *const GLubyte)
internal var ext_glColor4ubv: maybe extType_glColor4ubv
public func glColor4ubv(v: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glColor4ubv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4ui = func(red: GLuint, green: GLuint, blue: GLuint, alpha: GLuint)
internal var ext_glColor4ui: maybe extType_glColor4ui
public func glColor4ui(red: GLuint, green: GLuint, blue: GLuint, alpha: GLuint)
{
    let exfn_ = unwrap ext_glColor4ui
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4uiv = func(v: maybe *const GLuint)
internal var ext_glColor4uiv: maybe extType_glColor4uiv
public func glColor4uiv(v: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glColor4uiv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4us = func(red: GLushort, green: GLushort, blue: GLushort, alpha: GLushort)
internal var ext_glColor4us: maybe extType_glColor4us
public func glColor4us(red: GLushort, green: GLushort, blue: GLushort, alpha: GLushort)
{
    let exfn_ = unwrap ext_glColor4us
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColor4usv = func(v: maybe *const GLushort)
internal var ext_glColor4usv: maybe extType_glColor4usv
public func glColor4usv(v: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glColor4usv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColorMask = func(red: GLboolean, green: GLboolean, blue: GLboolean, alpha: GLboolean)
internal var ext_glColorMask: maybe extType_glColorMask
public func glColorMask(red: GLboolean, green: GLboolean, blue: GLboolean, alpha: GLboolean)
{
    let exfn_ = unwrap ext_glColorMask
    exfn_(red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColorMaterial = func(face: GLenum, mode: GLenum)
internal var ext_glColorMaterial: maybe extType_glColorMaterial
public func glColorMaterial(face: GLenum, mode: GLenum)
{
    let exfn_ = unwrap ext_glColorMaterial
    exfn_(face, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColorPointer = func(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glColorPointer: maybe extType_glColorPointer
public func glColorPointer(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glColorPointer
    exfn_(size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyPixels = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei, type: GLenum)
internal var ext_glCopyPixels: maybe extType_glCopyPixels
public func glCopyPixels(x: GLint, y: GLint, width: GLsizei, height: GLsizei, type: GLenum)
{
    let exfn_ = unwrap ext_glCopyPixels
    exfn_(x, y, width, height, type)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTexImage1D = func(target: GLenum, level: GLint, internalFormat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
internal var ext_glCopyTexImage1D: maybe extType_glCopyTexImage1D
public func glCopyTexImage1D(target: GLenum, level: GLint, internalFormat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyTexImage1D
    exfn_(target, level, internalFormat, x, y, width, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTexImage2D = func(target: GLenum, level: GLint, internalFormat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
internal var ext_glCopyTexImage2D: maybe extType_glCopyTexImage2D
public func glCopyTexImage2D(target: GLenum, level: GLint, internalFormat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyTexImage2D
    exfn_(target, level, internalFormat, x, y, width, height, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTexSubImage1D = func(target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
internal var ext_glCopyTexSubImage1D: maybe extType_glCopyTexSubImage1D
public func glCopyTexSubImage1D(target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTexSubImage1D
    exfn_(target, level, xoffset, x, y, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTexSubImage2D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTexSubImage2D: maybe extType_glCopyTexSubImage2D
public func glCopyTexSubImage2D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTexSubImage2D
    exfn_(target, level, xoffset, yoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCullFace = func(mode: GLenum)
internal var ext_glCullFace: maybe extType_glCullFace
public func glCullFace(mode: GLenum)
{
    let exfn_ = unwrap ext_glCullFace
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteLists = func(list: GLuint, range: GLsizei)
internal var ext_glDeleteLists: maybe extType_glDeleteLists
public func glDeleteLists(list: GLuint, range: GLsizei)
{
    let exfn_ = unwrap ext_glDeleteLists
    exfn_(list, range)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteTextures = func(n: GLsizei, textures: maybe *const GLuint)
internal var ext_glDeleteTextures: maybe extType_glDeleteTextures
public func glDeleteTextures(n: GLsizei, textures: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteTextures
    exfn_(n, textures)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthFunc = func(fc: GLenum)
internal var ext_glDepthFunc: maybe extType_glDepthFunc
public func glDepthFunc(fc: GLenum)
{
    let exfn_ = unwrap ext_glDepthFunc
    exfn_(fc)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthMask = func(flag: GLboolean)
internal var ext_glDepthMask: maybe extType_glDepthMask
public func glDepthMask(flag: GLboolean)
{
    let exfn_ = unwrap ext_glDepthMask
    exfn_(flag)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthRange = func(zNear: GLclampd, zFar: GLclampd)
internal var ext_glDepthRange: maybe extType_glDepthRange
public func glDepthRange(zNear: GLclampd, zFar: GLclampd)
{
    let exfn_ = unwrap ext_glDepthRange
    exfn_(zNear, zFar)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisable = func(cap: GLenum)
internal var ext_glDisable: maybe extType_glDisable
public func glDisable(cap: GLenum)
{
    let exfn_ = unwrap ext_glDisable
    exfn_(cap)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableClientState = func(array: GLenum)
internal var ext_glDisableClientState: maybe extType_glDisableClientState
public func glDisableClientState(array: GLenum)
{
    let exfn_ = unwrap ext_glDisableClientState
    exfn_(array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawArrays = func(mode: GLenum, first: GLint, count: GLsizei)
internal var ext_glDrawArrays: maybe extType_glDrawArrays
public func glDrawArrays(mode: GLenum, first: GLint, count: GLsizei)
{
    let exfn_ = unwrap ext_glDrawArrays
    exfn_(mode, first, count)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawBuffer = func(mode: GLenum)
internal var ext_glDrawBuffer: maybe extType_glDrawBuffer
public func glDrawBuffer(mode: GLenum)
{
    let exfn_ = unwrap ext_glDrawBuffer
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElements = func(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const GLvoid)
internal var ext_glDrawElements: maybe extType_glDrawElements
public func glDrawElements(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glDrawElements
    exfn_(mode, count, type, indices)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawPixels = func(width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
internal var ext_glDrawPixels: maybe extType_glDrawPixels
public func glDrawPixels(width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glDrawPixels
    exfn_(width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEdgeFlag = func(flag: GLboolean)
internal var ext_glEdgeFlag: maybe extType_glEdgeFlag
public func glEdgeFlag(flag: GLboolean)
{
    let exfn_ = unwrap ext_glEdgeFlag
    exfn_(flag)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEdgeFlagPointer = func(stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glEdgeFlagPointer: maybe extType_glEdgeFlagPointer
public func glEdgeFlagPointer(stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glEdgeFlagPointer
    exfn_(stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEdgeFlagv = func(flag: maybe *const GLboolean)
internal var ext_glEdgeFlagv: maybe extType_glEdgeFlagv
public func glEdgeFlagv(flag: maybe *const GLboolean)
{
    let exfn_ = unwrap ext_glEdgeFlagv
    exfn_(flag)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnable = func(cap: GLenum)
internal var ext_glEnable: maybe extType_glEnable
public func glEnable(cap: GLenum)
{
    let exfn_ = unwrap ext_glEnable
    exfn_(cap)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableClientState = func(array: GLenum)
internal var ext_glEnableClientState: maybe extType_glEnableClientState
public func glEnableClientState(array: GLenum)
{
    let exfn_ = unwrap ext_glEnableClientState
    exfn_(array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnd = func()
internal var ext_glEnd: maybe extType_glEnd
public func glEnd()
{
    let exfn_ = unwrap ext_glEnd
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndList = func()
internal var ext_glEndList: maybe extType_glEndList
public func glEndList()
{
    let exfn_ = unwrap ext_glEndList
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord1d = func(u: GLdouble)
internal var ext_glEvalCoord1d: maybe extType_glEvalCoord1d
public func glEvalCoord1d(u: GLdouble)
{
    let exfn_ = unwrap ext_glEvalCoord1d
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord1dv = func(u: maybe *const GLdouble)
internal var ext_glEvalCoord1dv: maybe extType_glEvalCoord1dv
public func glEvalCoord1dv(u: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glEvalCoord1dv
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord1f = func(u: GLfloat)
internal var ext_glEvalCoord1f: maybe extType_glEvalCoord1f
public func glEvalCoord1f(u: GLfloat)
{
    let exfn_ = unwrap ext_glEvalCoord1f
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord1fv = func(u: maybe *const GLfloat)
internal var ext_glEvalCoord1fv: maybe extType_glEvalCoord1fv
public func glEvalCoord1fv(u: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glEvalCoord1fv
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord2d = func(u: GLdouble, v: GLdouble)
internal var ext_glEvalCoord2d: maybe extType_glEvalCoord2d
public func glEvalCoord2d(u: GLdouble, v: GLdouble)
{
    let exfn_ = unwrap ext_glEvalCoord2d
    exfn_(u, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord2dv = func(u: maybe *const GLdouble)
internal var ext_glEvalCoord2dv: maybe extType_glEvalCoord2dv
public func glEvalCoord2dv(u: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glEvalCoord2dv
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord2f = func(u: GLfloat, v: GLfloat)
internal var ext_glEvalCoord2f: maybe extType_glEvalCoord2f
public func glEvalCoord2f(u: GLfloat, v: GLfloat)
{
    let exfn_ = unwrap ext_glEvalCoord2f
    exfn_(u, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalCoord2fv = func(u: maybe *const GLfloat)
internal var ext_glEvalCoord2fv: maybe extType_glEvalCoord2fv
public func glEvalCoord2fv(u: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glEvalCoord2fv
    exfn_(u)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalMesh1 = func(mode: GLenum, i1: GLint, i2: GLint)
internal var ext_glEvalMesh1: maybe extType_glEvalMesh1
public func glEvalMesh1(mode: GLenum, i1: GLint, i2: GLint)
{
    let exfn_ = unwrap ext_glEvalMesh1
    exfn_(mode, i1, i2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalMesh2 = func(mode: GLenum, i1: GLint, i2: GLint, j1: GLint, j2: GLint)
internal var ext_glEvalMesh2: maybe extType_glEvalMesh2
public func glEvalMesh2(mode: GLenum, i1: GLint, i2: GLint, j1: GLint, j2: GLint)
{
    let exfn_ = unwrap ext_glEvalMesh2
    exfn_(mode, i1, i2, j1, j2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalPoint1 = func(i: GLint)
internal var ext_glEvalPoint1: maybe extType_glEvalPoint1
public func glEvalPoint1(i: GLint)
{
    let exfn_ = unwrap ext_glEvalPoint1
    exfn_(i)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEvalPoint2 = func(i: GLint, j: GLint)
internal var ext_glEvalPoint2: maybe extType_glEvalPoint2
public func glEvalPoint2(i: GLint, j: GLint)
{
    let exfn_ = unwrap ext_glEvalPoint2
    exfn_(i, j)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFeedbackBuffer = func(size: GLsizei, type: GLenum, buffer: maybe *GLfloat)
internal var ext_glFeedbackBuffer: maybe extType_glFeedbackBuffer
public func glFeedbackBuffer(size: GLsizei, type: GLenum, buffer: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glFeedbackBuffer
    exfn_(size, type, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFinish = func()
internal var ext_glFinish: maybe extType_glFinish
public func glFinish()
{
    let exfn_ = unwrap ext_glFinish
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFlush = func()
internal var ext_glFlush: maybe extType_glFlush
public func glFlush()
{
    let exfn_ = unwrap ext_glFlush
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogf = func(pname: GLenum, param: GLfloat)
internal var ext_glFogf: maybe extType_glFogf
public func glFogf(pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glFogf
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogfv = func(pname: GLenum, params: maybe *const GLfloat)
internal var ext_glFogfv: maybe extType_glFogfv
public func glFogfv(pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glFogfv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogi = func(pname: GLenum, param: GLint)
internal var ext_glFogi: maybe extType_glFogi
public func glFogi(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glFogi
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFogiv = func(pname: GLenum, params: maybe *const GLint)
internal var ext_glFogiv: maybe extType_glFogiv
public func glFogiv(pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glFogiv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFrontFace = func(mode: GLenum)
internal var ext_glFrontFace: maybe extType_glFrontFace
public func glFrontFace(mode: GLenum)
{
    let exfn_ = unwrap ext_glFrontFace
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFrustum = func(left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
internal var ext_glFrustum: maybe extType_glFrustum
public func glFrustum(left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
{
    let exfn_ = unwrap ext_glFrustum
    exfn_(left, right, bottom, top, zNear, zFar)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenLists = func(range: GLsizei)->GLuint
internal var ext_glGenLists: maybe extType_glGenLists
public func glGenLists(range: GLsizei)->GLuint
{
    let exfn_ = unwrap ext_glGenLists
    return exfn_(range)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenTextures = func(n: GLsizei, textures: maybe *GLuint)
internal var ext_glGenTextures: maybe extType_glGenTextures
public func glGenTextures(n: GLsizei, textures: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenTextures
    exfn_(n, textures)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBooleanv = func(pname: GLenum, params: maybe *GLboolean)
internal var ext_glGetBooleanv: maybe extType_glGetBooleanv
public func glGetBooleanv(pname: GLenum, params: maybe *GLboolean)
{
    let exfn_ = unwrap ext_glGetBooleanv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetClipPlane = func(plane: GLenum, equation: maybe *GLdouble)
internal var ext_glGetClipPlane: maybe extType_glGetClipPlane
public func glGetClipPlane(plane: GLenum, equation: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetClipPlane
    exfn_(plane, equation)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetDoublev = func(pname: GLenum, params: maybe *GLdouble)
internal var ext_glGetDoublev: maybe extType_glGetDoublev
public func glGetDoublev(pname: GLenum, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetDoublev
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetError = func()->GLenum
internal var ext_glGetError: maybe extType_glGetError
public func glGetError()->GLenum
{
    let exfn_ = unwrap ext_glGetError
    return exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFloatv = func(pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetFloatv: maybe extType_glGetFloatv
public func glGetFloatv(pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetFloatv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetIntegerv = func(pname: GLenum, params: maybe *GLint)
internal var ext_glGetIntegerv: maybe extType_glGetIntegerv
public func glGetIntegerv(pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetIntegerv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetLightfv = func(light: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetLightfv: maybe extType_glGetLightfv
public func glGetLightfv(light: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetLightfv
    exfn_(light, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetLightiv = func(light: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetLightiv: maybe extType_glGetLightiv
public func glGetLightiv(light: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetLightiv
    exfn_(light, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMapdv = func(target: GLenum, query: GLenum, v: maybe *GLdouble)
internal var ext_glGetMapdv: maybe extType_glGetMapdv
public func glGetMapdv(target: GLenum, query: GLenum, v: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetMapdv
    exfn_(target, query, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMapfv = func(target: GLenum, query: GLenum, v: maybe *GLfloat)
internal var ext_glGetMapfv: maybe extType_glGetMapfv
public func glGetMapfv(target: GLenum, query: GLenum, v: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMapfv
    exfn_(target, query, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMapiv = func(target: GLenum, query: GLenum, v: maybe *GLint)
internal var ext_glGetMapiv: maybe extType_glGetMapiv
public func glGetMapiv(target: GLenum, query: GLenum, v: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMapiv
    exfn_(target, query, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMaterialfv = func(face: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetMaterialfv: maybe extType_glGetMaterialfv
public func glGetMaterialfv(face: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMaterialfv
    exfn_(face, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMaterialiv = func(face: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMaterialiv: maybe extType_glGetMaterialiv
public func glGetMaterialiv(face: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMaterialiv
    exfn_(face, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPixelMapfv = func(map: GLenum, values: maybe *GLfloat)
internal var ext_glGetPixelMapfv: maybe extType_glGetPixelMapfv
public func glGetPixelMapfv(map: GLenum, values: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetPixelMapfv
    exfn_(map, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPixelMapuiv = func(map: GLenum, values: maybe *GLuint)
internal var ext_glGetPixelMapuiv: maybe extType_glGetPixelMapuiv
public func glGetPixelMapuiv(map: GLenum, values: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPixelMapuiv
    exfn_(map, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPixelMapusv = func(map: GLenum, values: maybe *GLushort)
internal var ext_glGetPixelMapusv: maybe extType_glGetPixelMapusv
public func glGetPixelMapusv(map: GLenum, values: maybe *GLushort)
{
    let exfn_ = unwrap ext_glGetPixelMapusv
    exfn_(map, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPointerv = func(pname: GLenum, params: maybe *maybe *GLvoid)
internal var ext_glGetPointerv: maybe extType_glGetPointerv
public func glGetPointerv(pname: GLenum, params: maybe *maybe *GLvoid)
{
    let exfn_ = unwrap ext_glGetPointerv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPolygonStipple = func(mask: maybe *GLubyte)
internal var ext_glGetPolygonStipple: maybe extType_glGetPolygonStipple
public func glGetPolygonStipple(mask: maybe *GLubyte)
{
    let exfn_ = unwrap ext_glGetPolygonStipple
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetString = func(name: GLenum)->maybe *const GLubyte
internal var ext_glGetString: maybe extType_glGetString
public func glGetString(name: GLenum)->maybe *const GLubyte
{
    let exfn_ = unwrap ext_glGetString
    return exfn_(name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexEnvfv = func(target: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTexEnvfv: maybe extType_glGetTexEnvfv
public func glGetTexEnvfv(target: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTexEnvfv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexEnviv = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTexEnviv: maybe extType_glGetTexEnviv
public func glGetTexEnviv(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTexEnviv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexGendv = func(coord: GLenum, pname: GLenum, params: maybe *GLdouble)
internal var ext_glGetTexGendv: maybe extType_glGetTexGendv
public func glGetTexGendv(coord: GLenum, pname: GLenum, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetTexGendv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexGenfv = func(coord: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTexGenfv: maybe extType_glGetTexGenfv
public func glGetTexGenfv(coord: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTexGenfv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexGeniv = func(coord: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTexGeniv: maybe extType_glGetTexGeniv
public func glGetTexGeniv(coord: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTexGeniv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexImage = func(target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *GLvoid)
internal var ext_glGetTexImage: maybe extType_glGetTexImage
public func glGetTexImage(target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *GLvoid)
{
    let exfn_ = unwrap ext_glGetTexImage
    exfn_(target, level, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexLevelParameterfv = func(target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTexLevelParameterfv: maybe extType_glGetTexLevelParameterfv
public func glGetTexLevelParameterfv(target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTexLevelParameterfv
    exfn_(target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexLevelParameteriv = func(target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTexLevelParameteriv: maybe extType_glGetTexLevelParameteriv
public func glGetTexLevelParameteriv(target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTexLevelParameteriv
    exfn_(target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexParameterfv = func(target: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTexParameterfv: maybe extType_glGetTexParameterfv
public func glGetTexParameterfv(target: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTexParameterfv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexParameteriv = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTexParameteriv: maybe extType_glGetTexParameteriv
public func glGetTexParameteriv(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTexParameteriv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glHint = func(target: GLenum, mode: GLenum)
internal var ext_glHint: maybe extType_glHint
public func glHint(target: GLenum, mode: GLenum)
{
    let exfn_ = unwrap ext_glHint
    exfn_(target, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexMask = func(mask: GLuint)
internal var ext_glIndexMask: maybe extType_glIndexMask
public func glIndexMask(mask: GLuint)
{
    let exfn_ = unwrap ext_glIndexMask
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexPointer = func(type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glIndexPointer: maybe extType_glIndexPointer
public func glIndexPointer(type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glIndexPointer
    exfn_(type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexd = func(c: GLdouble)
internal var ext_glIndexd: maybe extType_glIndexd
public func glIndexd(c: GLdouble)
{
    let exfn_ = unwrap ext_glIndexd
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexdv = func(c: maybe *const GLdouble)
internal var ext_glIndexdv: maybe extType_glIndexdv
public func glIndexdv(c: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glIndexdv
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexf = func(c: GLfloat)
internal var ext_glIndexf: maybe extType_glIndexf
public func glIndexf(c: GLfloat)
{
    let exfn_ = unwrap ext_glIndexf
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexfv = func(c: maybe *const GLfloat)
internal var ext_glIndexfv: maybe extType_glIndexfv
public func glIndexfv(c: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glIndexfv
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexi = func(c: GLint)
internal var ext_glIndexi: maybe extType_glIndexi
public func glIndexi(c: GLint)
{
    let exfn_ = unwrap ext_glIndexi
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexiv = func(c: maybe *const GLint)
internal var ext_glIndexiv: maybe extType_glIndexiv
public func glIndexiv(c: maybe *const GLint)
{
    let exfn_ = unwrap ext_glIndexiv
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexs = func(c: GLshort)
internal var ext_glIndexs: maybe extType_glIndexs
public func glIndexs(c: GLshort)
{
    let exfn_ = unwrap ext_glIndexs
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexsv = func(c: maybe *const GLshort)
internal var ext_glIndexsv: maybe extType_glIndexsv
public func glIndexsv(c: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glIndexsv
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexub = func(c: GLubyte)
internal var ext_glIndexub: maybe extType_glIndexub
public func glIndexub(c: GLubyte)
{
    let exfn_ = unwrap ext_glIndexub
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIndexubv = func(c: maybe *const GLubyte)
internal var ext_glIndexubv: maybe extType_glIndexubv
public func glIndexubv(c: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glIndexubv
    exfn_(c)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInitNames = func()
internal var ext_glInitNames: maybe extType_glInitNames
public func glInitNames()
{
    let exfn_ = unwrap ext_glInitNames
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInterleavedArrays = func(format: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glInterleavedArrays: maybe extType_glInterleavedArrays
public func glInterleavedArrays(format: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glInterleavedArrays
    exfn_(format, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsEnabled = func(cap: GLenum)->GLboolean
internal var ext_glIsEnabled: maybe extType_glIsEnabled
public func glIsEnabled(cap: GLenum)->GLboolean
{
    let exfn_ = unwrap ext_glIsEnabled
    return exfn_(cap)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsList = func(list: GLuint)->GLboolean
internal var ext_glIsList: maybe extType_glIsList
public func glIsList(list: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsList
    return exfn_(list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsTexture = func(texture: GLuint)->GLboolean
internal var ext_glIsTexture: maybe extType_glIsTexture
public func glIsTexture(texture: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsTexture
    return exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightModelf = func(pname: GLenum, param: GLfloat)
internal var ext_glLightModelf: maybe extType_glLightModelf
public func glLightModelf(pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glLightModelf
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightModelfv = func(pname: GLenum, params: maybe *const GLfloat)
internal var ext_glLightModelfv: maybe extType_glLightModelfv
public func glLightModelfv(pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glLightModelfv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightModeli = func(pname: GLenum, param: GLint)
internal var ext_glLightModeli: maybe extType_glLightModeli
public func glLightModeli(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glLightModeli
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightModeliv = func(pname: GLenum, params: maybe *const GLint)
internal var ext_glLightModeliv: maybe extType_glLightModeliv
public func glLightModeliv(pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glLightModeliv
    exfn_(pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightf = func(light: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glLightf: maybe extType_glLightf
public func glLightf(light: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glLightf
    exfn_(light, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightfv = func(light: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glLightfv: maybe extType_glLightfv
public func glLightfv(light: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glLightfv
    exfn_(light, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLighti = func(light: GLenum, pname: GLenum, param: GLint)
internal var ext_glLighti: maybe extType_glLighti
public func glLighti(light: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glLighti
    exfn_(light, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLightiv = func(light: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glLightiv: maybe extType_glLightiv
public func glLightiv(light: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glLightiv
    exfn_(light, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLineStipple = func(factor: GLint, pattern: GLushort)
internal var ext_glLineStipple: maybe extType_glLineStipple
public func glLineStipple(factor: GLint, pattern: GLushort)
{
    let exfn_ = unwrap ext_glLineStipple
    exfn_(factor, pattern)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLineWidth = func(width: GLfloat)
internal var ext_glLineWidth: maybe extType_glLineWidth
public func glLineWidth(width: GLfloat)
{
    let exfn_ = unwrap ext_glLineWidth
    exfn_(width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glListBase = func(base: GLuint)
internal var ext_glListBase: maybe extType_glListBase
public func glListBase(base: GLuint)
{
    let exfn_ = unwrap ext_glListBase
    exfn_(base)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadIdentity = func()
internal var ext_glLoadIdentity: maybe extType_glLoadIdentity
public func glLoadIdentity()
{
    let exfn_ = unwrap ext_glLoadIdentity
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadMatrixd = func(m: maybe *const GLdouble)
internal var ext_glLoadMatrixd: maybe extType_glLoadMatrixd
public func glLoadMatrixd(m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glLoadMatrixd
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadMatrixf = func(m: maybe *const GLfloat)
internal var ext_glLoadMatrixf: maybe extType_glLoadMatrixf
public func glLoadMatrixf(m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glLoadMatrixf
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadName = func(name: GLuint)
internal var ext_glLoadName: maybe extType_glLoadName
public func glLoadName(name: GLuint)
{
    let exfn_ = unwrap ext_glLoadName
    exfn_(name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLogicOp = func(opcode: GLenum)
internal var ext_glLogicOp: maybe extType_glLogicOp
public func glLogicOp(opcode: GLenum)
{
    let exfn_ = unwrap ext_glLogicOp
    exfn_(opcode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMap1d = func(target: GLenum, u1: GLdouble, u2: GLdouble, stride: GLint, order: GLint, points: maybe *const GLdouble)
internal var ext_glMap1d: maybe extType_glMap1d
public func glMap1d(target: GLenum, u1: GLdouble, u2: GLdouble, stride: GLint, order: GLint, points: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMap1d
    exfn_(target, u1, u2, stride, order, points)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMap1f = func(target: GLenum, u1: GLfloat, u2: GLfloat, stride: GLint, order: GLint, points: maybe *const GLfloat)
internal var ext_glMap1f: maybe extType_glMap1f
public func glMap1f(target: GLenum, u1: GLfloat, u2: GLfloat, stride: GLint, order: GLint, points: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMap1f
    exfn_(target, u1, u2, stride, order, points)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMap2d = func(target: GLenum, u1: GLdouble, u2: GLdouble, ustride: GLint, uorder: GLint, v1: GLdouble, v2: GLdouble, vstride: GLint, vorder: GLint, points: maybe *const GLdouble)
internal var ext_glMap2d: maybe extType_glMap2d
public func glMap2d(target: GLenum, u1: GLdouble, u2: GLdouble, ustride: GLint, uorder: GLint, v1: GLdouble, v2: GLdouble, vstride: GLint, vorder: GLint, points: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMap2d
    exfn_(target, u1, u2, ustride, uorder, v1, v2, vstride, vorder, points)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMap2f = func(target: GLenum, u1: GLfloat, u2: GLfloat, ustride: GLint, uorder: GLint, v1: GLfloat, v2: GLfloat, vstride: GLint, vorder: GLint, points: maybe *const GLfloat)
internal var ext_glMap2f: maybe extType_glMap2f
public func glMap2f(target: GLenum, u1: GLfloat, u2: GLfloat, ustride: GLint, uorder: GLint, v1: GLfloat, v2: GLfloat, vstride: GLint, vorder: GLint, points: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMap2f
    exfn_(target, u1, u2, ustride, uorder, v1, v2, vstride, vorder, points)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapGrid1d = func(un: GLint, u1: GLdouble, u2: GLdouble)
internal var ext_glMapGrid1d: maybe extType_glMapGrid1d
public func glMapGrid1d(un: GLint, u1: GLdouble, u2: GLdouble)
{
    let exfn_ = unwrap ext_glMapGrid1d
    exfn_(un, u1, u2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapGrid1f = func(un: GLint, u1: GLfloat, u2: GLfloat)
internal var ext_glMapGrid1f: maybe extType_glMapGrid1f
public func glMapGrid1f(un: GLint, u1: GLfloat, u2: GLfloat)
{
    let exfn_ = unwrap ext_glMapGrid1f
    exfn_(un, u1, u2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapGrid2d = func(un: GLint, u1: GLdouble, u2: GLdouble, vn: GLint, v1: GLdouble, v2: GLdouble)
internal var ext_glMapGrid2d: maybe extType_glMapGrid2d
public func glMapGrid2d(un: GLint, u1: GLdouble, u2: GLdouble, vn: GLint, v1: GLdouble, v2: GLdouble)
{
    let exfn_ = unwrap ext_glMapGrid2d
    exfn_(un, u1, u2, vn, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapGrid2f = func(un: GLint, u1: GLfloat, u2: GLfloat, vn: GLint, v1: GLfloat, v2: GLfloat)
internal var ext_glMapGrid2f: maybe extType_glMapGrid2f
public func glMapGrid2f(un: GLint, u1: GLfloat, u2: GLfloat, vn: GLint, v1: GLfloat, v2: GLfloat)
{
    let exfn_ = unwrap ext_glMapGrid2f
    exfn_(un, u1, u2, vn, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMaterialf = func(face: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glMaterialf: maybe extType_glMaterialf
public func glMaterialf(face: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glMaterialf
    exfn_(face, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMaterialfv = func(face: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glMaterialfv: maybe extType_glMaterialfv
public func glMaterialfv(face: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMaterialfv
    exfn_(face, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMateriali = func(face: GLenum, pname: GLenum, param: GLint)
internal var ext_glMateriali: maybe extType_glMateriali
public func glMateriali(face: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glMateriali
    exfn_(face, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMaterialiv = func(face: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glMaterialiv: maybe extType_glMaterialiv
public func glMaterialiv(face: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMaterialiv
    exfn_(face, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMode = func(mode: GLenum)
internal var ext_glMatrixMode: maybe extType_glMatrixMode
public func glMatrixMode(mode: GLenum)
{
    let exfn_ = unwrap ext_glMatrixMode
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultMatrixd = func(m: maybe *const GLdouble)
internal var ext_glMultMatrixd: maybe extType_glMultMatrixd
public func glMultMatrixd(m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultMatrixd
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultMatrixf = func(m: maybe *const GLfloat)
internal var ext_glMultMatrixf: maybe extType_glMultMatrixf
public func glMultMatrixf(m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultMatrixf
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNewList = func(list: GLuint, mode: GLenum)
internal var ext_glNewList: maybe extType_glNewList
public func glNewList(list: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glNewList
    exfn_(list, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3b = func(nc: GLbyte, ny: GLbyte, nz: GLbyte)
internal var ext_glNormal3b: maybe extType_glNormal3b
public func glNormal3b(nc: GLbyte, ny: GLbyte, nz: GLbyte)
{
    let exfn_ = unwrap ext_glNormal3b
    exfn_(nc, ny, nz)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3bv = func(v: maybe *const GLbyte)
internal var ext_glNormal3bv: maybe extType_glNormal3bv
public func glNormal3bv(v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glNormal3bv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3d = func(nx: GLdouble, ny: GLdouble, nz: GLdouble)
internal var ext_glNormal3d: maybe extType_glNormal3d
public func glNormal3d(nx: GLdouble, ny: GLdouble, nz: GLdouble)
{
    let exfn_ = unwrap ext_glNormal3d
    exfn_(nx, ny, nz)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3dv = func(v: maybe *const GLdouble)
internal var ext_glNormal3dv: maybe extType_glNormal3dv
public func glNormal3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glNormal3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3f = func(nx: GLfloat, ny: GLfloat, nz: GLfloat)
internal var ext_glNormal3f: maybe extType_glNormal3f
public func glNormal3f(nx: GLfloat, ny: GLfloat, nz: GLfloat)
{
    let exfn_ = unwrap ext_glNormal3f
    exfn_(nx, ny, nz)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3fv = func(v: maybe *const GLfloat)
internal var ext_glNormal3fv: maybe extType_glNormal3fv
public func glNormal3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glNormal3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3i = func(nx: GLint, ny: GLint, nz: GLint)
internal var ext_glNormal3i: maybe extType_glNormal3i
public func glNormal3i(nx: GLint, ny: GLint, nz: GLint)
{
    let exfn_ = unwrap ext_glNormal3i
    exfn_(nx, ny, nz)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3iv = func(v: maybe *const GLint)
internal var ext_glNormal3iv: maybe extType_glNormal3iv
public func glNormal3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glNormal3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3s = func(nx: GLshort, ny: GLshort, nz: GLshort)
internal var ext_glNormal3s: maybe extType_glNormal3s
public func glNormal3s(nx: GLshort, ny: GLshort, nz: GLshort)
{
    let exfn_ = unwrap ext_glNormal3s
    exfn_(nx, ny, nz)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormal3sv = func(v: maybe *const GLshort)
internal var ext_glNormal3sv: maybe extType_glNormal3sv
public func glNormal3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glNormal3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNormalPointer = func(type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glNormalPointer: maybe extType_glNormalPointer
public func glNormalPointer(type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glNormalPointer
    exfn_(type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glOrtho = func(left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
internal var ext_glOrtho: maybe extType_glOrtho
public func glOrtho(left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
{
    let exfn_ = unwrap ext_glOrtho
    exfn_(left, right, bottom, top, zNear, zFar)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPassThrough = func(token: GLfloat)
internal var ext_glPassThrough: maybe extType_glPassThrough
public func glPassThrough(token: GLfloat)
{
    let exfn_ = unwrap ext_glPassThrough
    exfn_(token)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelMapfv = func(map: GLenum, mapsize: GLsizei, values: maybe *const GLfloat)
internal var ext_glPixelMapfv: maybe extType_glPixelMapfv
public func glPixelMapfv(map: GLenum, mapsize: GLsizei, values: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glPixelMapfv
    exfn_(map, mapsize, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelMapuiv = func(map: GLenum, mapsize: GLsizei, values: maybe *const GLuint)
internal var ext_glPixelMapuiv: maybe extType_glPixelMapuiv
public func glPixelMapuiv(map: GLenum, mapsize: GLsizei, values: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glPixelMapuiv
    exfn_(map, mapsize, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelMapusv = func(map: GLenum, mapsize: GLsizei, values: maybe *const GLushort)
internal var ext_glPixelMapusv: maybe extType_glPixelMapusv
public func glPixelMapusv(map: GLenum, mapsize: GLsizei, values: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glPixelMapusv
    exfn_(map, mapsize, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelStoref = func(pname: GLenum, param: GLfloat)
internal var ext_glPixelStoref: maybe extType_glPixelStoref
public func glPixelStoref(pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glPixelStoref
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelStorei = func(pname: GLenum, param: GLint)
internal var ext_glPixelStorei: maybe extType_glPixelStorei
public func glPixelStorei(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glPixelStorei
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelTransferf = func(pname: GLenum, param: GLfloat)
internal var ext_glPixelTransferf: maybe extType_glPixelTransferf
public func glPixelTransferf(pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glPixelTransferf
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelTransferi = func(pname: GLenum, param: GLint)
internal var ext_glPixelTransferi: maybe extType_glPixelTransferi
public func glPixelTransferi(pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glPixelTransferi
    exfn_(pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPixelZoom = func(xfactor: GLfloat, yfactor: GLfloat)
internal var ext_glPixelZoom: maybe extType_glPixelZoom
public func glPixelZoom(xfactor: GLfloat, yfactor: GLfloat)
{
    let exfn_ = unwrap ext_glPixelZoom
    exfn_(xfactor, yfactor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPointSize = func(size: GLfloat)
internal var ext_glPointSize: maybe extType_glPointSize
public func glPointSize(size: GLfloat)
{
    let exfn_ = unwrap ext_glPointSize
    exfn_(size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPolygonMode = func(face: GLenum, mode: GLenum)
internal var ext_glPolygonMode: maybe extType_glPolygonMode
public func glPolygonMode(face: GLenum, mode: GLenum)
{
    let exfn_ = unwrap ext_glPolygonMode
    exfn_(face, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPolygonOffset = func(factor: GLfloat, units: GLfloat)
internal var ext_glPolygonOffset: maybe extType_glPolygonOffset
public func glPolygonOffset(factor: GLfloat, units: GLfloat)
{
    let exfn_ = unwrap ext_glPolygonOffset
    exfn_(factor, units)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPolygonStipple = func(mask: maybe *const GLubyte)
internal var ext_glPolygonStipple: maybe extType_glPolygonStipple
public func glPolygonStipple(mask: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glPolygonStipple
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopAttrib = func()
internal var ext_glPopAttrib: maybe extType_glPopAttrib
public func glPopAttrib()
{
    let exfn_ = unwrap ext_glPopAttrib
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopClientAttrib = func()
internal var ext_glPopClientAttrib: maybe extType_glPopClientAttrib
public func glPopClientAttrib()
{
    let exfn_ = unwrap ext_glPopClientAttrib
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopMatrix = func()
internal var ext_glPopMatrix: maybe extType_glPopMatrix
public func glPopMatrix()
{
    let exfn_ = unwrap ext_glPopMatrix
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopName = func()
internal var ext_glPopName: maybe extType_glPopName
public func glPopName()
{
    let exfn_ = unwrap ext_glPopName
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPrioritizeTextures = func(n: GLsizei, textures: maybe *const GLuint, priorities: maybe *const GLclampf)
internal var ext_glPrioritizeTextures: maybe extType_glPrioritizeTextures
public func glPrioritizeTextures(n: GLsizei, textures: maybe *const GLuint, priorities: maybe *const GLclampf)
{
    let exfn_ = unwrap ext_glPrioritizeTextures
    exfn_(n, textures, priorities)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushAttrib = func(mask: GLbitfield)
internal var ext_glPushAttrib: maybe extType_glPushAttrib
public func glPushAttrib(mask: GLbitfield)
{
    let exfn_ = unwrap ext_glPushAttrib
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushClientAttrib = func(mask: GLbitfield)
internal var ext_glPushClientAttrib: maybe extType_glPushClientAttrib
public func glPushClientAttrib(mask: GLbitfield)
{
    let exfn_ = unwrap ext_glPushClientAttrib
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushMatrix = func()
internal var ext_glPushMatrix: maybe extType_glPushMatrix
public func glPushMatrix()
{
    let exfn_ = unwrap ext_glPushMatrix
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushName = func(name: GLuint)
internal var ext_glPushName: maybe extType_glPushName
public func glPushName(name: GLuint)
{
    let exfn_ = unwrap ext_glPushName
    exfn_(name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2d = func(x: GLdouble, y: GLdouble)
internal var ext_glRasterPos2d: maybe extType_glRasterPos2d
public func glRasterPos2d(x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos2d
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2dv = func(v: maybe *const GLdouble)
internal var ext_glRasterPos2dv: maybe extType_glRasterPos2dv
public func glRasterPos2dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos2dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2f = func(x: GLfloat, y: GLfloat)
internal var ext_glRasterPos2f: maybe extType_glRasterPos2f
public func glRasterPos2f(x: GLfloat, y: GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos2f
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2fv = func(v: maybe *const GLfloat)
internal var ext_glRasterPos2fv: maybe extType_glRasterPos2fv
public func glRasterPos2fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos2fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2i = func(x: GLint, y: GLint)
internal var ext_glRasterPos2i: maybe extType_glRasterPos2i
public func glRasterPos2i(x: GLint, y: GLint)
{
    let exfn_ = unwrap ext_glRasterPos2i
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2iv = func(v: maybe *const GLint)
internal var ext_glRasterPos2iv: maybe extType_glRasterPos2iv
public func glRasterPos2iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glRasterPos2iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2s = func(x: GLshort, y: GLshort)
internal var ext_glRasterPos2s: maybe extType_glRasterPos2s
public func glRasterPos2s(x: GLshort, y: GLshort)
{
    let exfn_ = unwrap ext_glRasterPos2s
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos2sv = func(v: maybe *const GLshort)
internal var ext_glRasterPos2sv: maybe extType_glRasterPos2sv
public func glRasterPos2sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glRasterPos2sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3d = func(x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glRasterPos3d: maybe extType_glRasterPos3d
public func glRasterPos3d(x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos3d
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3dv = func(v: maybe *const GLdouble)
internal var ext_glRasterPos3dv: maybe extType_glRasterPos3dv
public func glRasterPos3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3f = func(x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glRasterPos3f: maybe extType_glRasterPos3f
public func glRasterPos3f(x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos3f
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3fv = func(v: maybe *const GLfloat)
internal var ext_glRasterPos3fv: maybe extType_glRasterPos3fv
public func glRasterPos3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3i = func(x: GLint, y: GLint, z: GLint)
internal var ext_glRasterPos3i: maybe extType_glRasterPos3i
public func glRasterPos3i(x: GLint, y: GLint, z: GLint)
{
    let exfn_ = unwrap ext_glRasterPos3i
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3iv = func(v: maybe *const GLint)
internal var ext_glRasterPos3iv: maybe extType_glRasterPos3iv
public func glRasterPos3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glRasterPos3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3s = func(x: GLshort, y: GLshort, z: GLshort)
internal var ext_glRasterPos3s: maybe extType_glRasterPos3s
public func glRasterPos3s(x: GLshort, y: GLshort, z: GLshort)
{
    let exfn_ = unwrap ext_glRasterPos3s
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos3sv = func(v: maybe *const GLshort)
internal var ext_glRasterPos3sv: maybe extType_glRasterPos3sv
public func glRasterPos3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glRasterPos3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4d = func(x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glRasterPos4d: maybe extType_glRasterPos4d
public func glRasterPos4d(x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos4d
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4dv = func(v: maybe *const GLdouble)
internal var ext_glRasterPos4dv: maybe extType_glRasterPos4dv
public func glRasterPos4dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glRasterPos4dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4f = func(x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
internal var ext_glRasterPos4f: maybe extType_glRasterPos4f
public func glRasterPos4f(x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos4f
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4fv = func(v: maybe *const GLfloat)
internal var ext_glRasterPos4fv: maybe extType_glRasterPos4fv
public func glRasterPos4fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glRasterPos4fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4i = func(x: GLint, y: GLint, z: GLint, w: GLint)
internal var ext_glRasterPos4i: maybe extType_glRasterPos4i
public func glRasterPos4i(x: GLint, y: GLint, z: GLint, w: GLint)
{
    let exfn_ = unwrap ext_glRasterPos4i
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4iv = func(v: maybe *const GLint)
internal var ext_glRasterPos4iv: maybe extType_glRasterPos4iv
public func glRasterPos4iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glRasterPos4iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4s = func(x: GLshort, y: GLshort, z: GLshort, w: GLshort)
internal var ext_glRasterPos4s: maybe extType_glRasterPos4s
public func glRasterPos4s(x: GLshort, y: GLshort, z: GLshort, w: GLshort)
{
    let exfn_ = unwrap ext_glRasterPos4s
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterPos4sv = func(v: maybe *const GLshort)
internal var ext_glRasterPos4sv: maybe extType_glRasterPos4sv
public func glRasterPos4sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glRasterPos4sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glReadBuffer = func(mode: GLenum)
internal var ext_glReadBuffer: maybe extType_glReadBuffer
public func glReadBuffer(mode: GLenum)
{
    let exfn_ = unwrap ext_glReadBuffer
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glReadPixels = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *GLvoid)
internal var ext_glReadPixels: maybe extType_glReadPixels
public func glReadPixels(x: GLint, y: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *GLvoid)
{
    let exfn_ = unwrap ext_glReadPixels
    exfn_(x, y, width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectd = func(x1: GLdouble, y1: GLdouble, x2: GLdouble, y2: GLdouble)
internal var ext_glRectd: maybe extType_glRectd
public func glRectd(x1: GLdouble, y1: GLdouble, x2: GLdouble, y2: GLdouble)
{
    let exfn_ = unwrap ext_glRectd
    exfn_(x1, y1, x2, y2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectdv = func(v1: maybe *const GLdouble, v2: maybe *const GLdouble)
internal var ext_glRectdv: maybe extType_glRectdv
public func glRectdv(v1: maybe *const GLdouble, v2: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glRectdv
    exfn_(v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectf = func(x1: GLfloat, y1: GLfloat, x2: GLfloat, y2: GLfloat)
internal var ext_glRectf: maybe extType_glRectf
public func glRectf(x1: GLfloat, y1: GLfloat, x2: GLfloat, y2: GLfloat)
{
    let exfn_ = unwrap ext_glRectf
    exfn_(x1, y1, x2, y2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectfv = func(v1: maybe *const GLfloat, v2: maybe *const GLfloat)
internal var ext_glRectfv: maybe extType_glRectfv
public func glRectfv(v1: maybe *const GLfloat, v2: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glRectfv
    exfn_(v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRecti = func(x1: GLint, y1: GLint, x2: GLint, y2: GLint)
internal var ext_glRecti: maybe extType_glRecti
public func glRecti(x1: GLint, y1: GLint, x2: GLint, y2: GLint)
{
    let exfn_ = unwrap ext_glRecti
    exfn_(x1, y1, x2, y2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectiv = func(v1: maybe *const GLint, v2: maybe *const GLint)
internal var ext_glRectiv: maybe extType_glRectiv
public func glRectiv(v1: maybe *const GLint, v2: maybe *const GLint)
{
    let exfn_ = unwrap ext_glRectiv
    exfn_(v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRects = func(x1: GLshort, y1: GLshort, x2: GLshort, y2: GLshort)
internal var ext_glRects: maybe extType_glRects
public func glRects(x1: GLshort, y1: GLshort, x2: GLshort, y2: GLshort)
{
    let exfn_ = unwrap ext_glRects
    exfn_(x1, y1, x2, y2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRectsv = func(v1: maybe *const GLshort, v2: maybe *const GLshort)
internal var ext_glRectsv: maybe extType_glRectsv
public func glRectsv(v1: maybe *const GLshort, v2: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glRectsv
    exfn_(v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRenderMode = func(mode: GLenum)->GLint
internal var ext_glRenderMode: maybe extType_glRenderMode
public func glRenderMode(mode: GLenum)->GLint
{
    let exfn_ = unwrap ext_glRenderMode
    return exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRotated = func(angle: GLdouble, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glRotated: maybe extType_glRotated
public func glRotated(angle: GLdouble, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glRotated
    exfn_(angle, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRotatef = func(angle: GLfloat, x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glRotatef: maybe extType_glRotatef
public func glRotatef(angle: GLfloat, x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glRotatef
    exfn_(angle, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScaled = func(x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glScaled: maybe extType_glScaled
public func glScaled(x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glScaled
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScalef = func(x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glScalef: maybe extType_glScalef
public func glScalef(x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glScalef
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScissor = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glScissor: maybe extType_glScissor
public func glScissor(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glScissor
    exfn_(x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSelectBuffer = func(size: GLsizei, buffer: maybe *GLuint)
internal var ext_glSelectBuffer: maybe extType_glSelectBuffer
public func glSelectBuffer(size: GLsizei, buffer: maybe *GLuint)
{
    let exfn_ = unwrap ext_glSelectBuffer
    exfn_(size, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadeModel = func(mode: GLenum)
internal var ext_glShadeModel: maybe extType_glShadeModel
public func glShadeModel(mode: GLenum)
{
    let exfn_ = unwrap ext_glShadeModel
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilFunc = func(fc: GLenum, refr: GLint, mask: GLuint)
internal var ext_glStencilFunc: maybe extType_glStencilFunc
public func glStencilFunc(fc: GLenum, refr: GLint, mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilFunc
    exfn_(fc, refr, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilMask = func(mask: GLuint)
internal var ext_glStencilMask: maybe extType_glStencilMask
public func glStencilMask(mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilMask
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilOp = func(fault: GLenum, zfail: GLenum, zpass: GLenum)
internal var ext_glStencilOp: maybe extType_glStencilOp
public func glStencilOp(fault: GLenum, zfail: GLenum, zpass: GLenum)
{
    let exfn_ = unwrap ext_glStencilOp
    exfn_(fault, zfail, zpass)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1d = func(s: GLdouble)
internal var ext_glTexCoord1d: maybe extType_glTexCoord1d
public func glTexCoord1d(s: GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord1d
    exfn_(s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1dv = func(v: maybe *const GLdouble)
internal var ext_glTexCoord1dv: maybe extType_glTexCoord1dv
public func glTexCoord1dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord1dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1f = func(s: GLfloat)
internal var ext_glTexCoord1f: maybe extType_glTexCoord1f
public func glTexCoord1f(s: GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord1f
    exfn_(s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1fv = func(v: maybe *const GLfloat)
internal var ext_glTexCoord1fv: maybe extType_glTexCoord1fv
public func glTexCoord1fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord1fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1i = func(s: GLint)
internal var ext_glTexCoord1i: maybe extType_glTexCoord1i
public func glTexCoord1i(s: GLint)
{
    let exfn_ = unwrap ext_glTexCoord1i
    exfn_(s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1iv = func(v: maybe *const GLint)
internal var ext_glTexCoord1iv: maybe extType_glTexCoord1iv
public func glTexCoord1iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexCoord1iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1s = func(s: GLshort)
internal var ext_glTexCoord1s: maybe extType_glTexCoord1s
public func glTexCoord1s(s: GLshort)
{
    let exfn_ = unwrap ext_glTexCoord1s
    exfn_(s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord1sv = func(v: maybe *const GLshort)
internal var ext_glTexCoord1sv: maybe extType_glTexCoord1sv
public func glTexCoord1sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glTexCoord1sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2d = func(s: GLdouble, t: GLdouble)
internal var ext_glTexCoord2d: maybe extType_glTexCoord2d
public func glTexCoord2d(s: GLdouble, t: GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord2d
    exfn_(s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2dv = func(v: maybe *const GLdouble)
internal var ext_glTexCoord2dv: maybe extType_glTexCoord2dv
public func glTexCoord2dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord2dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2f = func(s: GLfloat, t: GLfloat)
internal var ext_glTexCoord2f: maybe extType_glTexCoord2f
public func glTexCoord2f(s: GLfloat, t: GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord2f
    exfn_(s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2fv = func(v: maybe *const GLfloat)
internal var ext_glTexCoord2fv: maybe extType_glTexCoord2fv
public func glTexCoord2fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord2fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2i = func(s: GLint, t: GLint)
internal var ext_glTexCoord2i: maybe extType_glTexCoord2i
public func glTexCoord2i(s: GLint, t: GLint)
{
    let exfn_ = unwrap ext_glTexCoord2i
    exfn_(s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2iv = func(v: maybe *const GLint)
internal var ext_glTexCoord2iv: maybe extType_glTexCoord2iv
public func glTexCoord2iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexCoord2iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2s = func(s: GLshort, t: GLshort)
internal var ext_glTexCoord2s: maybe extType_glTexCoord2s
public func glTexCoord2s(s: GLshort, t: GLshort)
{
    let exfn_ = unwrap ext_glTexCoord2s
    exfn_(s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord2sv = func(v: maybe *const GLshort)
internal var ext_glTexCoord2sv: maybe extType_glTexCoord2sv
public func glTexCoord2sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glTexCoord2sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3d = func(s: GLdouble, t: GLdouble, r: GLdouble)
internal var ext_glTexCoord3d: maybe extType_glTexCoord3d
public func glTexCoord3d(s: GLdouble, t: GLdouble, r: GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord3d
    exfn_(s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3dv = func(v: maybe *const GLdouble)
internal var ext_glTexCoord3dv: maybe extType_glTexCoord3dv
public func glTexCoord3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3f = func(s: GLfloat, t: GLfloat, r: GLfloat)
internal var ext_glTexCoord3f: maybe extType_glTexCoord3f
public func glTexCoord3f(s: GLfloat, t: GLfloat, r: GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord3f
    exfn_(s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3fv = func(v: maybe *const GLfloat)
internal var ext_glTexCoord3fv: maybe extType_glTexCoord3fv
public func glTexCoord3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3i = func(s: GLint, t: GLint, r: GLint)
internal var ext_glTexCoord3i: maybe extType_glTexCoord3i
public func glTexCoord3i(s: GLint, t: GLint, r: GLint)
{
    let exfn_ = unwrap ext_glTexCoord3i
    exfn_(s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3iv = func(v: maybe *const GLint)
internal var ext_glTexCoord3iv: maybe extType_glTexCoord3iv
public func glTexCoord3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexCoord3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3s = func(s: GLshort, t: GLshort, r: GLshort)
internal var ext_glTexCoord3s: maybe extType_glTexCoord3s
public func glTexCoord3s(s: GLshort, t: GLshort, r: GLshort)
{
    let exfn_ = unwrap ext_glTexCoord3s
    exfn_(s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord3sv = func(v: maybe *const GLshort)
internal var ext_glTexCoord3sv: maybe extType_glTexCoord3sv
public func glTexCoord3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glTexCoord3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4d = func(s: GLdouble, t: GLdouble, r: GLdouble, q: GLdouble)
internal var ext_glTexCoord4d: maybe extType_glTexCoord4d
public func glTexCoord4d(s: GLdouble, t: GLdouble, r: GLdouble, q: GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord4d
    exfn_(s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4dv = func(v: maybe *const GLdouble)
internal var ext_glTexCoord4dv: maybe extType_glTexCoord4dv
public func glTexCoord4dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glTexCoord4dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4f = func(s: GLfloat, t: GLfloat, r: GLfloat, q: GLfloat)
internal var ext_glTexCoord4f: maybe extType_glTexCoord4f
public func glTexCoord4f(s: GLfloat, t: GLfloat, r: GLfloat, q: GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord4f
    exfn_(s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4fv = func(v: maybe *const GLfloat)
internal var ext_glTexCoord4fv: maybe extType_glTexCoord4fv
public func glTexCoord4fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexCoord4fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4i = func(s: GLint, t: GLint, r: GLint, q: GLint)
internal var ext_glTexCoord4i: maybe extType_glTexCoord4i
public func glTexCoord4i(s: GLint, t: GLint, r: GLint, q: GLint)
{
    let exfn_ = unwrap ext_glTexCoord4i
    exfn_(s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4iv = func(v: maybe *const GLint)
internal var ext_glTexCoord4iv: maybe extType_glTexCoord4iv
public func glTexCoord4iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexCoord4iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4s = func(s: GLshort, t: GLshort, r: GLshort, q: GLshort)
internal var ext_glTexCoord4s: maybe extType_glTexCoord4s
public func glTexCoord4s(s: GLshort, t: GLshort, r: GLshort, q: GLshort)
{
    let exfn_ = unwrap ext_glTexCoord4s
    exfn_(s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoord4sv = func(v: maybe *const GLshort)
internal var ext_glTexCoord4sv: maybe extType_glTexCoord4sv
public func glTexCoord4sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glTexCoord4sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexCoordPointer = func(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glTexCoordPointer: maybe extType_glTexCoordPointer
public func glTexCoordPointer(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glTexCoordPointer
    exfn_(size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexEnvf = func(target: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glTexEnvf: maybe extType_glTexEnvf
public func glTexEnvf(target: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glTexEnvf
    exfn_(target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexEnvfv = func(target: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glTexEnvfv: maybe extType_glTexEnvfv
public func glTexEnvfv(target: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexEnvfv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexEnvi = func(target: GLenum, pname: GLenum, param: GLint)
internal var ext_glTexEnvi: maybe extType_glTexEnvi
public func glTexEnvi(target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glTexEnvi
    exfn_(target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexEnviv = func(target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTexEnviv: maybe extType_glTexEnviv
public func glTexEnviv(target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexEnviv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGend = func(coord: GLenum, pname: GLenum, param: GLdouble)
internal var ext_glTexGend: maybe extType_glTexGend
public func glTexGend(coord: GLenum, pname: GLenum, param: GLdouble)
{
    let exfn_ = unwrap ext_glTexGend
    exfn_(coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGendv = func(coord: GLenum, pname: GLenum, params: maybe *const GLdouble)
internal var ext_glTexGendv: maybe extType_glTexGendv
public func glTexGendv(coord: GLenum, pname: GLenum, params: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glTexGendv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGenf = func(coord: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glTexGenf: maybe extType_glTexGenf
public func glTexGenf(coord: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glTexGenf
    exfn_(coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGenfv = func(coord: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glTexGenfv: maybe extType_glTexGenfv
public func glTexGenfv(coord: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexGenfv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGeni = func(coord: GLenum, pname: GLenum, param: GLint)
internal var ext_glTexGeni: maybe extType_glTexGeni
public func glTexGeni(coord: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glTexGeni
    exfn_(coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexGeniv = func(coord: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTexGeniv: maybe extType_glTexGeniv
public func glTexGeniv(coord: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexGeniv
    exfn_(coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexImage1D = func(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
internal var ext_glTexImage1D: maybe extType_glTexImage1D
public func glTexImage1D(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glTexImage1D
    exfn_(target, level, internalformat, width, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexImage2D = func(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
internal var ext_glTexImage2D: maybe extType_glTexImage2D
public func glTexImage2D(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glTexImage2D
    exfn_(target, level, internalformat, width, height, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameterf = func(target: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glTexParameterf: maybe extType_glTexParameterf
public func glTexParameterf(target: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glTexParameterf
    exfn_(target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameterfv = func(target: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glTexParameterfv: maybe extType_glTexParameterfv
public func glTexParameterfv(target: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTexParameterfv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameteri = func(target: GLenum, pname: GLenum, param: GLint)
internal var ext_glTexParameteri: maybe extType_glTexParameteri
public func glTexParameteri(target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glTexParameteri
    exfn_(target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameteriv = func(target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTexParameteriv: maybe extType_glTexParameteriv
public func glTexParameteriv(target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexParameteriv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexSubImage1D = func(target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
internal var ext_glTexSubImage1D: maybe extType_glTexSubImage1D
public func glTexSubImage1D(target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glTexSubImage1D
    exfn_(target, level, xoffset, width, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexSubImage2D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
internal var ext_glTexSubImage2D: maybe extType_glTexSubImage2D
public func glTexSubImage2D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glTexSubImage2D
    exfn_(target, level, xoffset, yoffset, width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTranslated = func(x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glTranslated: maybe extType_glTranslated
public func glTranslated(x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glTranslated
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTranslatef = func(x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glTranslatef: maybe extType_glTranslatef
public func glTranslatef(x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glTranslatef
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2d = func(x: GLdouble, y: GLdouble)
internal var ext_glVertex2d: maybe extType_glVertex2d
public func glVertex2d(x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glVertex2d
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2dv = func(v: maybe *const GLdouble)
internal var ext_glVertex2dv: maybe extType_glVertex2dv
public func glVertex2dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertex2dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2f = func(x: GLfloat, y: GLfloat)
internal var ext_glVertex2f: maybe extType_glVertex2f
public func glVertex2f(x: GLfloat, y: GLfloat)
{
    let exfn_ = unwrap ext_glVertex2f
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2fv = func(v: maybe *const GLfloat)
internal var ext_glVertex2fv: maybe extType_glVertex2fv
public func glVertex2fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertex2fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2i = func(x: GLint, y: GLint)
internal var ext_glVertex2i: maybe extType_glVertex2i
public func glVertex2i(x: GLint, y: GLint)
{
    let exfn_ = unwrap ext_glVertex2i
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2iv = func(v: maybe *const GLint)
internal var ext_glVertex2iv: maybe extType_glVertex2iv
public func glVertex2iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertex2iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2s = func(x: GLshort, y: GLshort)
internal var ext_glVertex2s: maybe extType_glVertex2s
public func glVertex2s(x: GLshort, y: GLshort)
{
    let exfn_ = unwrap ext_glVertex2s
    exfn_(x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex2sv = func(v: maybe *const GLshort)
internal var ext_glVertex2sv: maybe extType_glVertex2sv
public func glVertex2sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertex2sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3d = func(x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glVertex3d: maybe extType_glVertex3d
public func glVertex3d(x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glVertex3d
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3dv = func(v: maybe *const GLdouble)
internal var ext_glVertex3dv: maybe extType_glVertex3dv
public func glVertex3dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertex3dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3f = func(x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glVertex3f: maybe extType_glVertex3f
public func glVertex3f(x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glVertex3f
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3fv = func(v: maybe *const GLfloat)
internal var ext_glVertex3fv: maybe extType_glVertex3fv
public func glVertex3fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertex3fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3i = func(x: GLint, y: GLint, z: GLint)
internal var ext_glVertex3i: maybe extType_glVertex3i
public func glVertex3i(x: GLint, y: GLint, z: GLint)
{
    let exfn_ = unwrap ext_glVertex3i
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3iv = func(v: maybe *const GLint)
internal var ext_glVertex3iv: maybe extType_glVertex3iv
public func glVertex3iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertex3iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3s = func(x: GLshort, y: GLshort, z: GLshort)
internal var ext_glVertex3s: maybe extType_glVertex3s
public func glVertex3s(x: GLshort, y: GLshort, z: GLshort)
{
    let exfn_ = unwrap ext_glVertex3s
    exfn_(x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex3sv = func(v: maybe *const GLshort)
internal var ext_glVertex3sv: maybe extType_glVertex3sv
public func glVertex3sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertex3sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4d = func(x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glVertex4d: maybe extType_glVertex4d
public func glVertex4d(x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glVertex4d
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4dv = func(v: maybe *const GLdouble)
internal var ext_glVertex4dv: maybe extType_glVertex4dv
public func glVertex4dv(v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertex4dv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4f = func(x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
internal var ext_glVertex4f: maybe extType_glVertex4f
public func glVertex4f(x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
{
    let exfn_ = unwrap ext_glVertex4f
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4fv = func(v: maybe *const GLfloat)
internal var ext_glVertex4fv: maybe extType_glVertex4fv
public func glVertex4fv(v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertex4fv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4i = func(x: GLint, y: GLint, z: GLint, w: GLint)
internal var ext_glVertex4i: maybe extType_glVertex4i
public func glVertex4i(x: GLint, y: GLint, z: GLint, w: GLint)
{
    let exfn_ = unwrap ext_glVertex4i
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4iv = func(v: maybe *const GLint)
internal var ext_glVertex4iv: maybe extType_glVertex4iv
public func glVertex4iv(v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertex4iv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4s = func(x: GLshort, y: GLshort, z: GLshort, w: GLshort)
internal var ext_glVertex4s: maybe extType_glVertex4s
public func glVertex4s(x: GLshort, y: GLshort, z: GLshort, w: GLshort)
{
    let exfn_ = unwrap ext_glVertex4s
    exfn_(x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertex4sv = func(v: maybe *const GLshort)
internal var ext_glVertex4sv: maybe extType_glVertex4sv
public func glVertex4sv(v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertex4sv
    exfn_(v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexPointer = func(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
internal var ext_glVertexPointer: maybe extType_glVertexPointer
public func glVertexPointer(size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const GLvoid)
{
    let exfn_ = unwrap ext_glVertexPointer
    exfn_(size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glViewport = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glViewport: maybe extType_glViewport
public func glViewport(x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glViewport
    exfn_(x, y, width, height)
}
// swc-format on
// END GENERATED
