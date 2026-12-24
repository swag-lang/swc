#global public
#global namespace Ogl

using Swag

alias GLhalf = u16

// BEGIN GENERATED ogl.3.0.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginConditionalRender = func(id: GLuint, mode: GLenum)
internal var ext_glBeginConditionalRender: maybe extType_glBeginConditionalRender
public func glBeginConditionalRender(id: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glBeginConditionalRender
    exfn_(id, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginTransformFeedback = func(primitiveMode: GLenum)
internal var ext_glBeginTransformFeedback: maybe extType_glBeginTransformFeedback
public func glBeginTransformFeedback(primitiveMode: GLenum)
{
    let exfn_ = unwrap ext_glBeginTransformFeedback
    exfn_(primitiveMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindBufferBase = func(target: GLenum, index: GLuint, buffer: GLuint)
internal var ext_glBindBufferBase: maybe extType_glBindBufferBase
public func glBindBufferBase(target: GLenum, index: GLuint, buffer: GLuint)
{
    let exfn_ = unwrap ext_glBindBufferBase
    exfn_(target, index, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindBufferRange = func(target: GLenum, index: GLuint, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
internal var ext_glBindBufferRange: maybe extType_glBindBufferRange
public func glBindBufferRange(target: GLenum, index: GLuint, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glBindBufferRange
    exfn_(target, index, buffer, offset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindFragDataLocation = func(program: GLuint, colorNumber: GLuint, name: maybe *const GLchar)
internal var ext_glBindFragDataLocation: maybe extType_glBindFragDataLocation
public func glBindFragDataLocation(program: GLuint, colorNumber: GLuint, name: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glBindFragDataLocation
    exfn_(program, colorNumber, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindVertexArray = func(array: GLuint)
internal var ext_glBindVertexArray: maybe extType_glBindVertexArray
public func glBindVertexArray(array: GLuint)
{
    let exfn_ = unwrap ext_glBindVertexArray
    exfn_(array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClampColor = func(target: GLenum, clamp: GLenum)
internal var ext_glClampColor: maybe extType_glClampColor
public func glClampColor(target: GLenum, clamp: GLenum)
{
    let exfn_ = unwrap ext_glClampColor
    exfn_(target, clamp)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferfi = func(buffer: GLenum, drawBuffer: GLint, depth: GLfloat, stencil: GLint)
internal var ext_glClearBufferfi: maybe extType_glClearBufferfi
public func glClearBufferfi(buffer: GLenum, drawBuffer: GLint, depth: GLfloat, stencil: GLint)
{
    let exfn_ = unwrap ext_glClearBufferfi
    exfn_(buffer, drawBuffer, depth, stencil)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferfv = func(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLfloat)
internal var ext_glClearBufferfv: maybe extType_glClearBufferfv
public func glClearBufferfv(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glClearBufferfv
    exfn_(buffer, drawBuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferiv = func(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLint)
internal var ext_glClearBufferiv: maybe extType_glClearBufferiv
public func glClearBufferiv(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glClearBufferiv
    exfn_(buffer, drawBuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferuiv = func(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLuint)
internal var ext_glClearBufferuiv: maybe extType_glClearBufferuiv
public func glClearBufferuiv(buffer: GLenum, drawBuffer: GLint, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glClearBufferuiv
    exfn_(buffer, drawBuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glColorMaski = func(buf: GLuint, red: GLboolean, green: GLboolean, blue: GLboolean, alpha: GLboolean)
internal var ext_glColorMaski: maybe extType_glColorMaski
public func glColorMaski(buf: GLuint, red: GLboolean, green: GLboolean, blue: GLboolean, alpha: GLboolean)
{
    let exfn_ = unwrap ext_glColorMaski
    exfn_(buf, red, green, blue, alpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteVertexArrays = func(n: GLsizei, arrays: maybe *const GLuint)
internal var ext_glDeleteVertexArrays: maybe extType_glDeleteVertexArrays
public func glDeleteVertexArrays(n: GLsizei, arrays: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteVertexArrays
    exfn_(n, arrays)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisablei = func(cap: GLenum, index: GLuint)
internal var ext_glDisablei: maybe extType_glDisablei
public func glDisablei(cap: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glDisablei
    exfn_(cap, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnablei = func(cap: GLenum, index: GLuint)
internal var ext_glEnablei: maybe extType_glEnablei
public func glEnablei(cap: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glEnablei
    exfn_(cap, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndConditionalRender = func()
internal var ext_glEndConditionalRender: maybe extType_glEndConditionalRender
public func glEndConditionalRender()
{
    let exfn_ = unwrap ext_glEndConditionalRender
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndTransformFeedback = func()
internal var ext_glEndTransformFeedback: maybe extType_glEndTransformFeedback
public func glEndTransformFeedback()
{
    let exfn_ = unwrap ext_glEndTransformFeedback
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFlushMappedBufferRange = func(target: GLenum, offset: GLintptr, length: GLsizeiptr)->maybe *void
internal var ext_glFlushMappedBufferRange: maybe extType_glFlushMappedBufferRange
public func glFlushMappedBufferRange(target: GLenum, offset: GLintptr, length: GLsizeiptr)->maybe *void
{
    let exfn_ = unwrap ext_glFlushMappedBufferRange
    return exfn_(target, offset, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenVertexArrays = func(n: GLsizei, arrays: maybe *GLuint)
internal var ext_glGenVertexArrays: maybe extType_glGenVertexArrays
public func glGenVertexArrays(n: GLsizei, arrays: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenVertexArrays
    exfn_(n, arrays)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBooleani_v = func(pname: GLenum, index: GLuint, data: maybe *GLboolean)
internal var ext_glGetBooleani_v: maybe extType_glGetBooleani_v
public func glGetBooleani_v(pname: GLenum, index: GLuint, data: maybe *GLboolean)
{
    let exfn_ = unwrap ext_glGetBooleani_v
    exfn_(pname, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFragDataLocation = func(program: GLuint, name: maybe *const GLchar)->GLint
internal var ext_glGetFragDataLocation: maybe extType_glGetFragDataLocation
public func glGetFragDataLocation(program: GLuint, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetFragDataLocation
    return exfn_(program, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetIntegeri_v = func(target: GLenum, index: GLuint, data: maybe *GLint)
internal var ext_glGetIntegeri_v: maybe extType_glGetIntegeri_v
public func glGetIntegeri_v(target: GLenum, index: GLuint, data: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetIntegeri_v
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetStringi = func(name: GLenum, index: GLuint)->maybe *const GLubyte
internal var ext_glGetStringi: maybe extType_glGetStringi
public func glGetStringi(name: GLenum, index: GLuint)->maybe *const GLubyte
{
    let exfn_ = unwrap ext_glGetStringi
    return exfn_(name, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexParameterIiv = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTexParameterIiv: maybe extType_glGetTexParameterIiv
public func glGetTexParameterIiv(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTexParameterIiv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTexParameterIuiv = func(target: GLenum, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetTexParameterIuiv: maybe extType_glGetTexParameterIuiv
public func glGetTexParameterIuiv(target: GLenum, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetTexParameterIuiv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTransformFeedbackVarying = func(program: GLuint, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, size: maybe *GLsizei, type: maybe *GLenum, name: maybe *GLchar)
internal var ext_glGetTransformFeedbackVarying: maybe extType_glGetTransformFeedbackVarying
public func glGetTransformFeedbackVarying(program: GLuint, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, size: maybe *GLsizei, type: maybe *GLenum, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetTransformFeedbackVarying
    exfn_(program, index, bufSize, length, size, type, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformuiv = func(program: GLuint, location: GLint, params: maybe *GLuint)
internal var ext_glGetUniformuiv: maybe extType_glGetUniformuiv
public func glGetUniformuiv(program: GLuint, location: GLint, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetUniformuiv
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribIiv = func(index: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetVertexAttribIiv: maybe extType_glGetVertexAttribIiv
public func glGetVertexAttribIiv(index: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexAttribIiv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribIuiv = func(index: GLuint, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetVertexAttribIuiv: maybe extType_glGetVertexAttribIuiv
public func glGetVertexAttribIuiv(index: GLuint, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetVertexAttribIuiv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsEnabledi = func(cap: GLenum, index: GLuint)->GLboolean
internal var ext_glIsEnabledi: maybe extType_glIsEnabledi
public func glIsEnabledi(cap: GLenum, index: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsEnabledi
    return exfn_(cap, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsVertexArray = func(array: GLuint)->GLboolean
internal var ext_glIsVertexArray: maybe extType_glIsVertexArray
public func glIsVertexArray(array: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsVertexArray
    return exfn_(array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapBufferRange = func(target: GLenum, offset: GLintptr, length: GLsizeiptr, access: GLbitfield)->maybe *void
internal var ext_glMapBufferRange: maybe extType_glMapBufferRange
public func glMapBufferRange(target: GLenum, offset: GLintptr, length: GLsizeiptr, access: GLbitfield)->maybe *void
{
    let exfn_ = unwrap ext_glMapBufferRange
    return exfn_(target, offset, length, access)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameterIiv = func(target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTexParameterIiv: maybe extType_glTexParameterIiv
public func glTexParameterIiv(target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTexParameterIiv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexParameterIuiv = func(target: GLenum, pname: GLenum, params: maybe *const GLuint)
internal var ext_glTexParameterIuiv: maybe extType_glTexParameterIuiv
public func glTexParameterIuiv(target: GLenum, pname: GLenum, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glTexParameterIuiv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTransformFeedbackVaryings = func(program: GLuint, count: GLsizei, varyings: maybe *maybe *const GLchar, bufferMode: GLenum)
internal var ext_glTransformFeedbackVaryings: maybe extType_glTransformFeedbackVaryings
public func glTransformFeedbackVaryings(program: GLuint, count: GLsizei, varyings: maybe *maybe *const GLchar, bufferMode: GLenum)
{
    let exfn_ = unwrap ext_glTransformFeedbackVaryings
    exfn_(program, count, varyings, bufferMode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1ui = func(location: GLint, v0: GLuint)
internal var ext_glUniform1ui: maybe extType_glUniform1ui
public func glUniform1ui(location: GLint, v0: GLuint)
{
    let exfn_ = unwrap ext_glUniform1ui
    exfn_(location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1uiv = func(location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glUniform1uiv: maybe extType_glUniform1uiv
public func glUniform1uiv(location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glUniform1uiv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2ui = func(location: GLint, v0: GLuint, v1: GLuint)
internal var ext_glUniform2ui: maybe extType_glUniform2ui
public func glUniform2ui(location: GLint, v0: GLuint, v1: GLuint)
{
    let exfn_ = unwrap ext_glUniform2ui
    exfn_(location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2uiv = func(location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glUniform2uiv: maybe extType_glUniform2uiv
public func glUniform2uiv(location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glUniform2uiv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3ui = func(location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
internal var ext_glUniform3ui: maybe extType_glUniform3ui
public func glUniform3ui(location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
{
    let exfn_ = unwrap ext_glUniform3ui
    exfn_(location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3uiv = func(location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glUniform3uiv: maybe extType_glUniform3uiv
public func glUniform3uiv(location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glUniform3uiv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4ui = func(location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
internal var ext_glUniform4ui: maybe extType_glUniform4ui
public func glUniform4ui(location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
{
    let exfn_ = unwrap ext_glUniform4ui
    exfn_(location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4uiv = func(location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glUniform4uiv: maybe extType_glUniform4uiv
public func glUniform4uiv(location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glUniform4uiv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI1i = func(index: GLuint, v0: GLint)
internal var ext_glVertexAttribI1i: maybe extType_glVertexAttribI1i
public func glVertexAttribI1i(index: GLuint, v0: GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI1i
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI1iv = func(index: GLuint, v0: maybe *const GLint)
internal var ext_glVertexAttribI1iv: maybe extType_glVertexAttribI1iv
public func glVertexAttribI1iv(index: GLuint, v0: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI1iv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI1ui = func(index: GLuint, v0: GLuint)
internal var ext_glVertexAttribI1ui: maybe extType_glVertexAttribI1ui
public func glVertexAttribI1ui(index: GLuint, v0: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI1ui
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI1uiv = func(index: GLuint, v0: maybe *const GLuint)
internal var ext_glVertexAttribI1uiv: maybe extType_glVertexAttribI1uiv
public func glVertexAttribI1uiv(index: GLuint, v0: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI1uiv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI2i = func(index: GLuint, v0: GLint, v1: GLint)
internal var ext_glVertexAttribI2i: maybe extType_glVertexAttribI2i
public func glVertexAttribI2i(index: GLuint, v0: GLint, v1: GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI2i
    exfn_(index, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI2iv = func(index: GLuint, v0: maybe *const GLint)
internal var ext_glVertexAttribI2iv: maybe extType_glVertexAttribI2iv
public func glVertexAttribI2iv(index: GLuint, v0: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI2iv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI2ui = func(index: GLuint, v0: GLuint, v1: GLuint)
internal var ext_glVertexAttribI2ui: maybe extType_glVertexAttribI2ui
public func glVertexAttribI2ui(index: GLuint, v0: GLuint, v1: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI2ui
    exfn_(index, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI2uiv = func(index: GLuint, v0: maybe *const GLuint)
internal var ext_glVertexAttribI2uiv: maybe extType_glVertexAttribI2uiv
public func glVertexAttribI2uiv(index: GLuint, v0: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI2uiv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI3i = func(index: GLuint, v0: GLint, v1: GLint, v2: GLint)
internal var ext_glVertexAttribI3i: maybe extType_glVertexAttribI3i
public func glVertexAttribI3i(index: GLuint, v0: GLint, v1: GLint, v2: GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI3i
    exfn_(index, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI3iv = func(index: GLuint, v0: maybe *const GLint)
internal var ext_glVertexAttribI3iv: maybe extType_glVertexAttribI3iv
public func glVertexAttribI3iv(index: GLuint, v0: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI3iv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI3ui = func(index: GLuint, v0: GLuint, v1: GLuint, v2: GLuint)
internal var ext_glVertexAttribI3ui: maybe extType_glVertexAttribI3ui
public func glVertexAttribI3ui(index: GLuint, v0: GLuint, v1: GLuint, v2: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI3ui
    exfn_(index, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI3uiv = func(index: GLuint, v0: maybe *const GLuint)
internal var ext_glVertexAttribI3uiv: maybe extType_glVertexAttribI3uiv
public func glVertexAttribI3uiv(index: GLuint, v0: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI3uiv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4bv = func(index: GLuint, v0: maybe *const GLbyte)
internal var ext_glVertexAttribI4bv: maybe extType_glVertexAttribI4bv
public func glVertexAttribI4bv(index: GLuint, v0: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glVertexAttribI4bv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4i = func(index: GLuint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
internal var ext_glVertexAttribI4i: maybe extType_glVertexAttribI4i
public func glVertexAttribI4i(index: GLuint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI4i
    exfn_(index, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4iv = func(index: GLuint, v0: maybe *const GLint)
internal var ext_glVertexAttribI4iv: maybe extType_glVertexAttribI4iv
public func glVertexAttribI4iv(index: GLuint, v0: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttribI4iv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4sv = func(index: GLuint, v0: maybe *const GLshort)
internal var ext_glVertexAttribI4sv: maybe extType_glVertexAttribI4sv
public func glVertexAttribI4sv(index: GLuint, v0: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttribI4sv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4ubv = func(index: GLuint, v0: maybe *const GLubyte)
internal var ext_glVertexAttribI4ubv: maybe extType_glVertexAttribI4ubv
public func glVertexAttribI4ubv(index: GLuint, v0: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glVertexAttribI4ubv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4ui = func(index: GLuint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
internal var ext_glVertexAttribI4ui: maybe extType_glVertexAttribI4ui
public func glVertexAttribI4ui(index: GLuint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI4ui
    exfn_(index, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4uiv = func(index: GLuint, v0: maybe *const GLuint)
internal var ext_glVertexAttribI4uiv: maybe extType_glVertexAttribI4uiv
public func glVertexAttribI4uiv(index: GLuint, v0: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribI4uiv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribI4usv = func(index: GLuint, v0: maybe *const GLushort)
internal var ext_glVertexAttribI4usv: maybe extType_glVertexAttribI4usv
public func glVertexAttribI4usv(index: GLuint, v0: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glVertexAttribI4usv
    exfn_(index, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribIPointer = func(index: GLuint, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
internal var ext_glVertexAttribIPointer: maybe extType_glVertexAttribIPointer
public func glVertexAttribIPointer(index: GLuint, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glVertexAttribIPointer
    exfn_(index, size, type, stride, pointer)
}
// swc-format on
// END GENERATED

const GL_CLIP_DISTANCE0                                = GL_CLIP_PLANE0
const GL_CLIP_DISTANCE1                                = GL_CLIP_PLANE1
const GL_CLIP_DISTANCE2                                = GL_CLIP_PLANE2
const GL_CLIP_DISTANCE3                                = GL_CLIP_PLANE3
const GL_CLIP_DISTANCE4                                = GL_CLIP_PLANE4
const GL_CLIP_DISTANCE5                                = GL_CLIP_PLANE5
const GL_COMPARE_REF_TO_TEXTURE                        = GL_COMPARE_R_TO_TEXTURE_ARB
const GL_MAX_CLIP_DISTANCES                            = GL_MAX_CLIP_PLANES
const GL_MAX_VARYING_COMPONENTS                        = GL_MAX_VARYING_FLOATS
const GL_CONTEXT_FLAG_FORWARD_COMPATIBLE_BIT           = 0x0001
const GL_MAJOR_VERSION                                 = 0x821B
const GL_MINOR_VERSION                                 = 0x821C
const GL_NUM_EXTENSIONS                                = 0x821D
const GL_CONTEXT_FLAGS                                 = 0x821E
const GL_DEPTH_BUFFER                                  = 0x8223
const GL_STENCIL_BUFFER                                = 0x8224
const GL_RGBA32F                                       = 0x8814
const GL_RGB32F                                        = 0x8815
const GL_RGBA16F                                       = 0x881A
const GL_RGB16F                                        = 0x881B
const GL_VERTEX_ATTRIB_ARRAY_INTEGER                   = 0x88FD
const GL_MAX_ARRAY_TEXTURE_LAYERS                      = 0x88FF
const GL_MIN_PROGRAM_TEXEL_OFFSET                      = 0x8904
const GL_MAX_PROGRAM_TEXEL_OFFSET                      = 0x8905
const GL_CLAMP_VERTEX_COLOR                            = 0x891A
const GL_CLAMP_FRAGMENT_COLOR                          = 0x891B
const GL_CLAMP_READ_COLOR                              = 0x891C
const GL_FIXED_ONLY                                    = 0x891D
const GL_TEXTURE_RED_TYPE                              = 0x8C10
const GL_TEXTURE_GREEN_TYPE                            = 0x8C11
const GL_TEXTURE_BLUE_TYPE                             = 0x8C12
const GL_TEXTURE_ALPHA_TYPE                            = 0x8C13
const GL_TEXTURE_LUMINANCE_TYPE                        = 0x8C14
const GL_TEXTURE_INTENSITY_TYPE                        = 0x8C15
const GL_TEXTURE_DEPTH_TYPE                            = 0x8C16
const GL_TEXTURE_1D_ARRAY                              = 0x8C18
const GL_PROXY_TEXTURE_1D_ARRAY                        = 0x8C19
const GL_TEXTURE_2D_ARRAY                              = 0x8C1A
const GL_PROXY_TEXTURE_2D_ARRAY                        = 0x8C1B
const GL_TEXTURE_BINDING_1D_ARRAY                      = 0x8C1C
const GL_TEXTURE_BINDING_2D_ARRAY                      = 0x8C1D
const GL_R11F_G11F_B10F                                = 0x8C3A
const GL_UNSIGNED_INT_10F_11F_11F_REV                  = 0x8C3B
const GL_RGB9_E5                                       = 0x8C3D
const GL_UNSIGNED_INT_5_9_9_9_REV                      = 0x8C3E
const GL_TEXTURE_SHARED_SIZE                           = 0x8C3F
const GL_TRANSFORM_FEEDBACK_VARYING_MAX_LENGTH         = 0x8C76
const GL_TRANSFORM_FEEDBACK_BUFFER_MODE                = 0x8C7F
const GL_MAX_TRANSFORM_FEEDBACK_SEPARATE_COMPONENTS    = 0x8C80
const GL_TRANSFORM_FEEDBACK_VARYINGS                   = 0x8C83
const GL_TRANSFORM_FEEDBACK_BUFFER_START               = 0x8C84
const GL_TRANSFORM_FEEDBACK_BUFFER_SIZE                = 0x8C85
const GL_PRIMITIVES_GENERATED                          = 0x8C87
const GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN         = 0x8C88
const GL_RASTERIZER_DISCARD                            = 0x8C89
const GL_MAX_TRANSFORM_FEEDBACK_INTERLEAVED_COMPONENTS = 0x8C8A
const GL_MAX_TRANSFORM_FEEDBACK_SEPARATE_ATTRIBS       = 0x8C8B
const GL_INTERLEAVED_ATTRIBS                           = 0x8C8C
const GL_SEPARATE_ATTRIBS                              = 0x8C8D
const GL_TRANSFORM_FEEDBACK_BUFFER                     = 0x8C8E
const GL_TRANSFORM_FEEDBACK_BUFFER_BINDING             = 0x8C8F
const GL_RGBA32UI                                      = 0x8D70
const GL_RGB32UI                                       = 0x8D71
const GL_RGBA16UI                                      = 0x8D76
const GL_RGB16UI                                       = 0x8D77
const GL_RGBA8UI                                       = 0x8D7C
const GL_RGB8UI                                        = 0x8D7D
const GL_RGBA32I                                       = 0x8D82
const GL_RGB32I                                        = 0x8D83
const GL_RGBA16I                                       = 0x8D88
const GL_RGB16I                                        = 0x8D89
const GL_RGBA8I                                        = 0x8D8E
const GL_RGB8I                                         = 0x8D8F
const GL_RED_INTEGER                                   = 0x8D94
const GL_GREEN_INTEGER                                 = 0x8D95
const GL_BLUE_INTEGER                                  = 0x8D96
const GL_ALPHA_INTEGER                                 = 0x8D97
const GL_RGB_INTEGER                                   = 0x8D98
const GL_RGBA_INTEGER                                  = 0x8D99
const GL_BGR_INTEGER                                   = 0x8D9A
const GL_BGRA_INTEGER                                  = 0x8D9B
const GL_SAMPLER_1D_ARRAY                              = 0x8DC0
const GL_SAMPLER_2D_ARRAY                              = 0x8DC1
const GL_SAMPLER_1D_ARRAY_SHADOW                       = 0x8DC3
const GL_SAMPLER_2D_ARRAY_SHADOW                       = 0x8DC4
const GL_SAMPLER_CUBE_SHADOW                           = 0x8DC5
const GL_UNSIGNED_INT_VEC2                             = 0x8DC6
const GL_UNSIGNED_INT_VEC3                             = 0x8DC7
const GL_UNSIGNED_INT_VEC4                             = 0x8DC8
const GL_INT_SAMPLER_1D                                = 0x8DC9
const GL_INT_SAMPLER_2D                                = 0x8DCA
const GL_INT_SAMPLER_3D                                = 0x8DCB
const GL_INT_SAMPLER_CUBE                              = 0x8DCC
const GL_INT_SAMPLER_1D_ARRAY                          = 0x8DCE
const GL_INT_SAMPLER_2D_ARRAY                          = 0x8DCF
const GL_UNSIGNED_INT_SAMPLER_1D                       = 0x8DD1
const GL_UNSIGNED_INT_SAMPLER_2D                       = 0x8DD2
const GL_UNSIGNED_INT_SAMPLER_3D                       = 0x8DD3
const GL_UNSIGNED_INT_SAMPLER_CUBE                     = 0x8DD4
const GL_UNSIGNED_INT_SAMPLER_1D_ARRAY                 = 0x8DD6
const GL_UNSIGNED_INT_SAMPLER_2D_ARRAY                 = 0x8DD7
const GL_QUERY_WAIT                                    = 0x8E13
const GL_QUERY_NO_WAIT                                 = 0x8E14
const GL_QUERY_BY_REGION_WAIT                          = 0x8E15
const GL_QUERY_BY_REGION_NO_WAIT                       = 0x8E16
const GL_CLIP_DISTANCE6                                = 0x3006
const GL_CLIP_DISTANCE7                                = 0x3007
const GL_COMPRESSED_RED                                = 0x8225
const GL_COMPRESSED_RG                                 = 0x8226
const GL_DEPTH_COMPONENT32F                            = 0x8CAC
const GL_DEPTH32F_STENCIL8                             = 0x8CAD
const GL_FLOAT_32_UNSIGNED_INT_24_8_REV                = 0x8DAD
const GL_COLOR_ATTACHMENT16                            = 0x8CF0
const GL_COLOR_ATTACHMENT17                            = 0x8CF1
const GL_COLOR_ATTACHMENT18                            = 0x8CF2
const GL_COLOR_ATTACHMENT19                            = 0x8CF3
const GL_COLOR_ATTACHMENT20                            = 0x8CF4
const GL_COLOR_ATTACHMENT21                            = 0x8CF5
const GL_COLOR_ATTACHMENT22                            = 0x8CF6
const GL_COLOR_ATTACHMENT23                            = 0x8CF7
const GL_COLOR_ATTACHMENT24                            = 0x8CF8
const GL_COLOR_ATTACHMENT25                            = 0x8CF9
const GL_COLOR_ATTACHMENT26                            = 0x8CFA
const GL_COLOR_ATTACHMENT27                            = 0x8CFB
const GL_COLOR_ATTACHMENT28                            = 0x8CFC
const GL_COLOR_ATTACHMENT29                            = 0x8CFD
const GL_COLOR_ATTACHMENT30                            = 0x8CFE
const GL_COLOR_ATTACHMENT31                            = 0x8CFF
const GL_HALF_FLOAT                                    = 0x140B
const GL_MAP_READ_BIT                                  = 0x0001
const GL_MAP_WRITE_BIT                                 = 0x0002
const GL_MAP_INVALIDATE_RANGE_BIT                      = 0x0004
const GL_MAP_INVALIDATE_BUFFER_BIT                     = 0x0008
const GL_MAP_FLUSH_EXPLICIT_BIT                        = 0x0010
const GL_MAP_UNSYNCHRONIZED_BIT                        = 0x0020
const GL_COMPRESSED_RED_RGTC1                          = 0x8DBB
const GL_COMPRESSED_SIGNED_RED_RGTC1                   = 0x8DBC
const GL_COMPRESSED_RG_RGTC2                           = 0x8DBD
const GL_COMPRESSED_SIGNED_RG_RGTC2                    = 0x8DBE
const GL_RG                                            = 0x8227
const GL_RG_INTEGER                                    = 0x8228
const GL_R8                                            = 0x8229
const GL_R16                                           = 0x822A
const GL_RG8                                           = 0x822B
const GL_RG16                                          = 0x822C
const GL_R16F                                          = 0x822D
const GL_R32F                                          = 0x822E
const GL_RG16F                                         = 0x822F
const GL_RG32F                                         = 0x8230
const GL_R8I                                           = 0x8231
const GL_R8UI                                          = 0x8232
const GL_R16I                                          = 0x8233
const GL_R16UI                                         = 0x8234
const GL_R32I                                          = 0x8235
const GL_R32UI                                         = 0x8236
const GL_RG8I                                          = 0x8237
const GL_RG8UI                                         = 0x8238
const GL_RG16I                                         = 0x8239
const GL_RG16UI                                        = 0x823A
const GL_RG32I                                         = 0x823B
const GL_RG32UI                                        = 0x823C
const GL_VERTEX_ARRAY_BINDING                          = 0x85B5
