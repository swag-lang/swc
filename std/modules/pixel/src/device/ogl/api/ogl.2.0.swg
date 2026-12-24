#global public
#global namespace Ogl

// BEGIN GENERATED ogl.2.0.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glAttachShader = func(program: GLuint, shader: GLuint)
internal var ext_glAttachShader: maybe extType_glAttachShader
public func glAttachShader(program: GLuint, shader: GLuint)
{
    let exfn_ = unwrap ext_glAttachShader
    exfn_(program, shader)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindAttribLocation = func(program: GLuint, index: GLuint, name: maybe *const GLchar)
internal var ext_glBindAttribLocation: maybe extType_glBindAttribLocation
public func glBindAttribLocation(program: GLuint, index: GLuint, name: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glBindAttribLocation
    exfn_(program, index, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendEquationSeparate = func(modeRGB: GLenum, modeAlpha: GLenum)
internal var ext_glBlendEquationSeparate: maybe extType_glBlendEquationSeparate
public func glBlendEquationSeparate(modeRGB: GLenum, modeAlpha: GLenum)
{
    let exfn_ = unwrap ext_glBlendEquationSeparate
    exfn_(modeRGB, modeAlpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompileShader = func(shader: GLuint)
internal var ext_glCompileShader: maybe extType_glCompileShader
public func glCompileShader(shader: GLuint)
{
    let exfn_ = unwrap ext_glCompileShader
    exfn_(shader)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateProgram = func()->GLuint
internal var ext_glCreateProgram: maybe extType_glCreateProgram
public func glCreateProgram()->GLuint
{
    let exfn_ = unwrap ext_glCreateProgram
    return exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateShader = func(type: GLenum)->GLuint
internal var ext_glCreateShader: maybe extType_glCreateShader
public func glCreateShader(type: GLenum)->GLuint
{
    let exfn_ = unwrap ext_glCreateShader
    return exfn_(type)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteProgram = func(program: GLuint)
internal var ext_glDeleteProgram: maybe extType_glDeleteProgram
public func glDeleteProgram(program: GLuint)
{
    let exfn_ = unwrap ext_glDeleteProgram
    exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteShader = func(shader: GLuint)
internal var ext_glDeleteShader: maybe extType_glDeleteShader
public func glDeleteShader(shader: GLuint)
{
    let exfn_ = unwrap ext_glDeleteShader
    exfn_(shader)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDetachShader = func(program: GLuint, shader: GLuint)
internal var ext_glDetachShader: maybe extType_glDetachShader
public func glDetachShader(program: GLuint, shader: GLuint)
{
    let exfn_ = unwrap ext_glDetachShader
    exfn_(program, shader)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableVertexAttribArray = func(index: GLuint)
internal var ext_glDisableVertexAttribArray: maybe extType_glDisableVertexAttribArray
public func glDisableVertexAttribArray(index: GLuint)
{
    let exfn_ = unwrap ext_glDisableVertexAttribArray
    exfn_(index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawBuffers = func(n: GLsizei, bufs: maybe *const GLenum)
internal var ext_glDrawBuffers: maybe extType_glDrawBuffers
public func glDrawBuffers(n: GLsizei, bufs: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glDrawBuffers
    exfn_(n, bufs)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableVertexAttribArray = func(index: GLuint)
internal var ext_glEnableVertexAttribArray: maybe extType_glEnableVertexAttribArray
public func glEnableVertexAttribArray(index: GLuint)
{
    let exfn_ = unwrap ext_glEnableVertexAttribArray
    exfn_(index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveAttrib = func(program: GLuint, index: GLuint, maxLength: GLsizei, length: maybe *GLsizei, size: maybe *GLint, type: maybe *GLenum, name: maybe *GLchar)
internal var ext_glGetActiveAttrib: maybe extType_glGetActiveAttrib
public func glGetActiveAttrib(program: GLuint, index: GLuint, maxLength: GLsizei, length: maybe *GLsizei, size: maybe *GLint, type: maybe *GLenum, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveAttrib
    exfn_(program, index, maxLength, length, size, type, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveUniform = func(program: GLuint, index: GLuint, maxLength: GLsizei, length: maybe *GLsizei, size: maybe *GLint, type: maybe *GLenum, name: maybe *GLchar)
internal var ext_glGetActiveUniform: maybe extType_glGetActiveUniform
public func glGetActiveUniform(program: GLuint, index: GLuint, maxLength: GLsizei, length: maybe *GLsizei, size: maybe *GLint, type: maybe *GLenum, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveUniform
    exfn_(program, index, maxLength, length, size, type, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetAttachedShaders = func(program: GLuint, maxCount: GLsizei, count: maybe *GLsizei, shaders: maybe *GLuint)
internal var ext_glGetAttachedShaders: maybe extType_glGetAttachedShaders
public func glGetAttachedShaders(program: GLuint, maxCount: GLsizei, count: maybe *GLsizei, shaders: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetAttachedShaders
    exfn_(program, maxCount, count, shaders)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetAttribLocation = func(program: GLuint, name: maybe *const GLchar)->GLint
internal var ext_glGetAttribLocation: maybe extType_glGetAttribLocation
public func glGetAttribLocation(program: GLuint, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetAttribLocation
    return exfn_(program, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramInfoLog = func(program: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
internal var ext_glGetProgramInfoLog: maybe extType_glGetProgramInfoLog
public func glGetProgramInfoLog(program: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetProgramInfoLog
    exfn_(program, bufSize, length, infoLog)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramiv = func(program: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetProgramiv: maybe extType_glGetProgramiv
public func glGetProgramiv(program: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetProgramiv
    exfn_(program, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShaderInfoLog = func(shader: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
internal var ext_glGetShaderInfoLog: maybe extType_glGetShaderInfoLog
public func glGetShaderInfoLog(shader: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetShaderInfoLog
    exfn_(shader, bufSize, length, infoLog)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShaderSource = func(obj: GLuint, maxLength: GLsizei, length: maybe *GLsizei, source: maybe *GLchar)
internal var ext_glGetShaderSource: maybe extType_glGetShaderSource
public func glGetShaderSource(obj: GLuint, maxLength: GLsizei, length: maybe *GLsizei, source: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetShaderSource
    exfn_(obj, maxLength, length, source)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShaderiv = func(shader: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetShaderiv: maybe extType_glGetShaderiv
public func glGetShaderiv(shader: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetShaderiv
    exfn_(shader, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformLocation = func(program: GLuint, name: maybe *const GLchar)->GLint
internal var ext_glGetUniformLocation: maybe extType_glGetUniformLocation
public func glGetUniformLocation(program: GLuint, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetUniformLocation
    return exfn_(program, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformfv = func(program: GLuint, location: GLint, params: maybe *GLfloat)
internal var ext_glGetUniformfv: maybe extType_glGetUniformfv
public func glGetUniformfv(program: GLuint, location: GLint, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetUniformfv
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformiv = func(program: GLuint, location: GLint, params: maybe *GLint)
internal var ext_glGetUniformiv: maybe extType_glGetUniformiv
public func glGetUniformiv(program: GLuint, location: GLint, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetUniformiv
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribPointerv = func(index: GLuint, pname: GLenum, pointer: maybe *maybe *void)
internal var ext_glGetVertexAttribPointerv: maybe extType_glGetVertexAttribPointerv
public func glGetVertexAttribPointerv(index: GLuint, pname: GLenum, pointer: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetVertexAttribPointerv
    exfn_(index, pname, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribdv = func(index: GLuint, pname: GLenum, params: maybe *GLdouble)
internal var ext_glGetVertexAttribdv: maybe extType_glGetVertexAttribdv
public func glGetVertexAttribdv(index: GLuint, pname: GLenum, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetVertexAttribdv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribfv = func(index: GLuint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetVertexAttribfv: maybe extType_glGetVertexAttribfv
public func glGetVertexAttribfv(index: GLuint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetVertexAttribfv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribiv = func(index: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetVertexAttribiv: maybe extType_glGetVertexAttribiv
public func glGetVertexAttribiv(index: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexAttribiv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsProgram = func(program: GLuint)->GLboolean
internal var ext_glIsProgram: maybe extType_glIsProgram
public func glIsProgram(program: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsProgram
    return exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsShader = func(shader: GLuint)->GLboolean
internal var ext_glIsShader: maybe extType_glIsShader
public func glIsShader(shader: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsShader
    return exfn_(shader)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLinkProgram = func(program: GLuint)
internal var ext_glLinkProgram: maybe extType_glLinkProgram
public func glLinkProgram(program: GLuint)
{
    let exfn_ = unwrap ext_glLinkProgram
    exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShaderSource = func(shader: GLuint, count: GLsizei, str: maybe *maybe *const GLchar, length: maybe *const GLint)
internal var ext_glShaderSource: maybe extType_glShaderSource
public func glShaderSource(shader: GLuint, count: GLsizei, str: maybe *maybe *const GLchar, length: maybe *const GLint)
{
    let exfn_ = unwrap ext_glShaderSource
    exfn_(shader, count, str, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilFuncSeparate = func(frontfunc: GLenum, backfunc: GLenum, refr: GLint, mask: GLuint)
internal var ext_glStencilFuncSeparate: maybe extType_glStencilFuncSeparate
public func glStencilFuncSeparate(frontfunc: GLenum, backfunc: GLenum, refr: GLint, mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilFuncSeparate
    exfn_(frontfunc, backfunc, refr, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilMaskSeparate = func(face: GLenum, mask: GLuint)
internal var ext_glStencilMaskSeparate: maybe extType_glStencilMaskSeparate
public func glStencilMaskSeparate(face: GLenum, mask: GLuint)
{
    let exfn_ = unwrap ext_glStencilMaskSeparate
    exfn_(face, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glStencilOpSeparate = func(face: GLenum, sfail: GLenum, dpfail: GLenum, dppass: GLenum)
internal var ext_glStencilOpSeparate: maybe extType_glStencilOpSeparate
public func glStencilOpSeparate(face: GLenum, sfail: GLenum, dpfail: GLenum, dppass: GLenum)
{
    let exfn_ = unwrap ext_glStencilOpSeparate
    exfn_(face, sfail, dpfail, dppass)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1f = func(location: GLint, v0: GLfloat)
internal var ext_glUniform1f: maybe extType_glUniform1f
public func glUniform1f(location: GLint, v0: GLfloat)
{
    let exfn_ = unwrap ext_glUniform1f
    exfn_(location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1fv = func(location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glUniform1fv: maybe extType_glUniform1fv
public func glUniform1fv(location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniform1fv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1i = func(location: GLint, v0: GLint)
internal var ext_glUniform1i: maybe extType_glUniform1i
public func glUniform1i(location: GLint, v0: GLint)
{
    let exfn_ = unwrap ext_glUniform1i
    exfn_(location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1iv = func(location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glUniform1iv: maybe extType_glUniform1iv
public func glUniform1iv(location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glUniform1iv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2f = func(location: GLint, v0: GLfloat, v1: GLfloat)
internal var ext_glUniform2f: maybe extType_glUniform2f
public func glUniform2f(location: GLint, v0: GLfloat, v1: GLfloat)
{
    let exfn_ = unwrap ext_glUniform2f
    exfn_(location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2fv = func(location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glUniform2fv: maybe extType_glUniform2fv
public func glUniform2fv(location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniform2fv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2i = func(location: GLint, v0: GLint, v1: GLint)
internal var ext_glUniform2i: maybe extType_glUniform2i
public func glUniform2i(location: GLint, v0: GLint, v1: GLint)
{
    let exfn_ = unwrap ext_glUniform2i
    exfn_(location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2iv = func(location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glUniform2iv: maybe extType_glUniform2iv
public func glUniform2iv(location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glUniform2iv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3f = func(location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
internal var ext_glUniform3f: maybe extType_glUniform3f
public func glUniform3f(location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
{
    let exfn_ = unwrap ext_glUniform3f
    exfn_(location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3fv = func(location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glUniform3fv: maybe extType_glUniform3fv
public func glUniform3fv(location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniform3fv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3i = func(location: GLint, v0: GLint, v1: GLint, v2: GLint)
internal var ext_glUniform3i: maybe extType_glUniform3i
public func glUniform3i(location: GLint, v0: GLint, v1: GLint, v2: GLint)
{
    let exfn_ = unwrap ext_glUniform3i
    exfn_(location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3iv = func(location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glUniform3iv: maybe extType_glUniform3iv
public func glUniform3iv(location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glUniform3iv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4f = func(location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
internal var ext_glUniform4f: maybe extType_glUniform4f
public func glUniform4f(location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
{
    let exfn_ = unwrap ext_glUniform4f
    exfn_(location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4fv = func(location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glUniform4fv: maybe extType_glUniform4fv
public func glUniform4fv(location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniform4fv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4i = func(location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
internal var ext_glUniform4i: maybe extType_glUniform4i
public func glUniform4i(location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
{
    let exfn_ = unwrap ext_glUniform4i
    exfn_(location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4iv = func(location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glUniform4iv: maybe extType_glUniform4iv
public func glUniform4iv(location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glUniform4iv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix2fv: maybe extType_glUniformMatrix2fv
public func glUniformMatrix2fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix2fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix3fv: maybe extType_glUniformMatrix3fv
public func glUniformMatrix3fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix3fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix4fv: maybe extType_glUniformMatrix4fv
public func glUniformMatrix4fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix4fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUseProgram = func(program: GLuint)
internal var ext_glUseProgram: maybe extType_glUseProgram
public func glUseProgram(program: GLuint)
{
    let exfn_ = unwrap ext_glUseProgram
    exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glValidateProgram = func(program: GLuint)
internal var ext_glValidateProgram: maybe extType_glValidateProgram
public func glValidateProgram(program: GLuint)
{
    let exfn_ = unwrap ext_glValidateProgram
    exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1d = func(index: GLuint, x: GLdouble)
internal var ext_glVertexAttrib1d: maybe extType_glVertexAttrib1d
public func glVertexAttrib1d(index: GLuint, x: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib1d
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttrib1dv: maybe extType_glVertexAttrib1dv
public func glVertexAttrib1dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib1dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1f = func(index: GLuint, x: GLfloat)
internal var ext_glVertexAttrib1f: maybe extType_glVertexAttrib1f
public func glVertexAttrib1f(index: GLuint, x: GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib1f
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1fv = func(index: GLuint, v: maybe *const GLfloat)
internal var ext_glVertexAttrib1fv: maybe extType_glVertexAttrib1fv
public func glVertexAttrib1fv(index: GLuint, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib1fv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1s = func(index: GLuint, x: GLshort)
internal var ext_glVertexAttrib1s: maybe extType_glVertexAttrib1s
public func glVertexAttrib1s(index: GLuint, x: GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib1s
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib1sv = func(index: GLuint, v: maybe *const GLshort)
internal var ext_glVertexAttrib1sv: maybe extType_glVertexAttrib1sv
public func glVertexAttrib1sv(index: GLuint, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib1sv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2d = func(index: GLuint, x: GLdouble, y: GLdouble)
internal var ext_glVertexAttrib2d: maybe extType_glVertexAttrib2d
public func glVertexAttrib2d(index: GLuint, x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib2d
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttrib2dv: maybe extType_glVertexAttrib2dv
public func glVertexAttrib2dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib2dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2f = func(index: GLuint, x: GLfloat, y: GLfloat)
internal var ext_glVertexAttrib2f: maybe extType_glVertexAttrib2f
public func glVertexAttrib2f(index: GLuint, x: GLfloat, y: GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib2f
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2fv = func(index: GLuint, v: maybe *const GLfloat)
internal var ext_glVertexAttrib2fv: maybe extType_glVertexAttrib2fv
public func glVertexAttrib2fv(index: GLuint, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib2fv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2s = func(index: GLuint, x: GLshort, y: GLshort)
internal var ext_glVertexAttrib2s: maybe extType_glVertexAttrib2s
public func glVertexAttrib2s(index: GLuint, x: GLshort, y: GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib2s
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib2sv = func(index: GLuint, v: maybe *const GLshort)
internal var ext_glVertexAttrib2sv: maybe extType_glVertexAttrib2sv
public func glVertexAttrib2sv(index: GLuint, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib2sv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3d = func(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glVertexAttrib3d: maybe extType_glVertexAttrib3d
public func glVertexAttrib3d(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib3d
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttrib3dv: maybe extType_glVertexAttrib3dv
public func glVertexAttrib3dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib3dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3f = func(index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glVertexAttrib3f: maybe extType_glVertexAttrib3f
public func glVertexAttrib3f(index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib3f
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3fv = func(index: GLuint, v: maybe *const GLfloat)
internal var ext_glVertexAttrib3fv: maybe extType_glVertexAttrib3fv
public func glVertexAttrib3fv(index: GLuint, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib3fv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3s = func(index: GLuint, x: GLshort, y: GLshort, z: GLshort)
internal var ext_glVertexAttrib3s: maybe extType_glVertexAttrib3s
public func glVertexAttrib3s(index: GLuint, x: GLshort, y: GLshort, z: GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib3s
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib3sv = func(index: GLuint, v: maybe *const GLshort)
internal var ext_glVertexAttrib3sv: maybe extType_glVertexAttrib3sv
public func glVertexAttrib3sv(index: GLuint, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib3sv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nbv = func(index: GLuint, v: maybe *const GLbyte)
internal var ext_glVertexAttrib4Nbv: maybe extType_glVertexAttrib4Nbv
public func glVertexAttrib4Nbv(index: GLuint, v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nbv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Niv = func(index: GLuint, v: maybe *const GLint)
internal var ext_glVertexAttrib4Niv: maybe extType_glVertexAttrib4Niv
public func glVertexAttrib4Niv(index: GLuint, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttrib4Niv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nsv = func(index: GLuint, v: maybe *const GLshort)
internal var ext_glVertexAttrib4Nsv: maybe extType_glVertexAttrib4Nsv
public func glVertexAttrib4Nsv(index: GLuint, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nsv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nub = func(index: GLuint, x: GLubyte, y: GLubyte, z: GLubyte, w: GLubyte)
internal var ext_glVertexAttrib4Nub: maybe extType_glVertexAttrib4Nub
public func glVertexAttrib4Nub(index: GLuint, x: GLubyte, y: GLubyte, z: GLubyte, w: GLubyte)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nub
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nubv = func(index: GLuint, v: maybe *const GLubyte)
internal var ext_glVertexAttrib4Nubv: maybe extType_glVertexAttrib4Nubv
public func glVertexAttrib4Nubv(index: GLuint, v: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nubv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nuiv = func(index: GLuint, v: maybe *const GLuint)
internal var ext_glVertexAttrib4Nuiv: maybe extType_glVertexAttrib4Nuiv
public func glVertexAttrib4Nuiv(index: GLuint, v: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nuiv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4Nusv = func(index: GLuint, v: maybe *const GLushort)
internal var ext_glVertexAttrib4Nusv: maybe extType_glVertexAttrib4Nusv
public func glVertexAttrib4Nusv(index: GLuint, v: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glVertexAttrib4Nusv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4bv = func(index: GLuint, v: maybe *const GLbyte)
internal var ext_glVertexAttrib4bv: maybe extType_glVertexAttrib4bv
public func glVertexAttrib4bv(index: GLuint, v: maybe *const GLbyte)
{
    let exfn_ = unwrap ext_glVertexAttrib4bv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4d = func(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glVertexAttrib4d: maybe extType_glVertexAttrib4d
public func glVertexAttrib4d(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib4d
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttrib4dv: maybe extType_glVertexAttrib4dv
public func glVertexAttrib4dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttrib4dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4f = func(index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
internal var ext_glVertexAttrib4f: maybe extType_glVertexAttrib4f
public func glVertexAttrib4f(index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib4f
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4fv = func(index: GLuint, v: maybe *const GLfloat)
internal var ext_glVertexAttrib4fv: maybe extType_glVertexAttrib4fv
public func glVertexAttrib4fv(index: GLuint, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glVertexAttrib4fv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4iv = func(index: GLuint, v: maybe *const GLint)
internal var ext_glVertexAttrib4iv: maybe extType_glVertexAttrib4iv
public func glVertexAttrib4iv(index: GLuint, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glVertexAttrib4iv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4s = func(index: GLuint, x: GLshort, y: GLshort, z: GLshort, w: GLshort)
internal var ext_glVertexAttrib4s: maybe extType_glVertexAttrib4s
public func glVertexAttrib4s(index: GLuint, x: GLshort, y: GLshort, z: GLshort, w: GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib4s
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4sv = func(index: GLuint, v: maybe *const GLshort)
internal var ext_glVertexAttrib4sv: maybe extType_glVertexAttrib4sv
public func glVertexAttrib4sv(index: GLuint, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glVertexAttrib4sv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4ubv = func(index: GLuint, v: maybe *const GLubyte)
internal var ext_glVertexAttrib4ubv: maybe extType_glVertexAttrib4ubv
public func glVertexAttrib4ubv(index: GLuint, v: maybe *const GLubyte)
{
    let exfn_ = unwrap ext_glVertexAttrib4ubv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4uiv = func(index: GLuint, v: maybe *const GLuint)
internal var ext_glVertexAttrib4uiv: maybe extType_glVertexAttrib4uiv
public func glVertexAttrib4uiv(index: GLuint, v: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttrib4uiv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttrib4usv = func(index: GLuint, v: maybe *const GLushort)
internal var ext_glVertexAttrib4usv: maybe extType_glVertexAttrib4usv
public func glVertexAttrib4usv(index: GLuint, v: maybe *const GLushort)
{
    let exfn_ = unwrap ext_glVertexAttrib4usv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribPointer = func(index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei, pointer: maybe *const void)
internal var ext_glVertexAttribPointer: maybe extType_glVertexAttribPointer
public func glVertexAttribPointer(index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glVertexAttribPointer
    exfn_(index, size, type, normalized, stride, pointer)
}
// swc-format on
// END GENERATED

const GL_BLEND_EQUATION_RGB               = GL_BLEND_EQUATION
const GL_VERTEX_ATTRIB_ARRAY_ENABLED      = 0x8622
const GL_VERTEX_ATTRIB_ARRAY_SIZE         = 0x8623
const GL_VERTEX_ATTRIB_ARRAY_STRIDE       = 0x8624
const GL_VERTEX_ATTRIB_ARRAY_TYPE         = 0x8625
const GL_CURRENT_VERTEX_ATTRIB            = 0x8626
const GL_VERTEX_PROGRAM_POINT_SIZE        = 0x8642
const GL_VERTEX_PROGRAM_TWO_SIDE          = 0x8643
const GL_VERTEX_ATTRIB_ARRAY_POINTER      = 0x8645
const GL_STENCIL_BACK_FUNC                = 0x8800
const GL_STENCIL_BACK_FAIL                = 0x8801
const GL_STENCIL_BACK_PASS_DEPTH_FAIL     = 0x8802
const GL_STENCIL_BACK_PASS_DEPTH_PASS     = 0x8803
const GL_MAX_DRAW_BUFFERS                 = 0x8824
const GL_DRAW_BUFFER0                     = 0x8825
const GL_DRAW_BUFFER1                     = 0x8826
const GL_DRAW_BUFFER2                     = 0x8827
const GL_DRAW_BUFFER3                     = 0x8828
const GL_DRAW_BUFFER4                     = 0x8829
const GL_DRAW_BUFFER5                     = 0x882A
const GL_DRAW_BUFFER6                     = 0x882B
const GL_DRAW_BUFFER7                     = 0x882C
const GL_DRAW_BUFFER8                     = 0x882D
const GL_DRAW_BUFFER9                     = 0x882E
const GL_DRAW_BUFFER10                    = 0x882F
const GL_DRAW_BUFFER11                    = 0x8830
const GL_DRAW_BUFFER12                    = 0x8831
const GL_DRAW_BUFFER13                    = 0x8832
const GL_DRAW_BUFFER14                    = 0x8833
const GL_DRAW_BUFFER15                    = 0x8834
const GL_BLEND_EQUATION_ALPHA             = 0x883D
const GL_POINT_SPRITE                     = 0x8861
const GL_COORD_REPLACE                    = 0x8862
const GL_MAX_VERTEX_ATTRIBS               = 0x8869
const GL_VERTEX_ATTRIB_ARRAY_NORMALIZED   = 0x886A
const GL_MAX_TEXTURE_COORDS               = 0x8871
const GL_MAX_TEXTURE_IMAGE_UNITS          = 0x8872
const GL_FRAGMENT_SHADER                  = 0x8B30
const GL_VERTEX_SHADER                    = 0x8B31
const GL_MAX_FRAGMENT_UNIFORM_COMPONENTS  = 0x8B49
const GL_MAX_VERTEX_UNIFORM_COMPONENTS    = 0x8B4A
const GL_MAX_VARYING_FLOATS               = 0x8B4B
const GL_MAX_VERTEX_TEXTURE_IMAGE_UNITS   = 0x8B4C
const GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS = 0x8B4D
const GL_SHADER_TYPE                      = 0x8B4F
const GL_FLOAT_VEC2                       = 0x8B50
const GL_FLOAT_VEC3                       = 0x8B51
const GL_FLOAT_VEC4                       = 0x8B52
const GL_INT_VEC2                         = 0x8B53
const GL_INT_VEC3                         = 0x8B54
const GL_INT_VEC4                         = 0x8B55
const GL_BOOL                             = 0x8B56
const GL_BOOL_VEC2                        = 0x8B57
const GL_BOOL_VEC3                        = 0x8B58
const GL_BOOL_VEC4                        = 0x8B59
const GL_FLOAT_MAT2                       = 0x8B5A
const GL_FLOAT_MAT3                       = 0x8B5B
const GL_FLOAT_MAT4                       = 0x8B5C
const GL_SAMPLER_1D                       = 0x8B5D
const GL_SAMPLER_2D                       = 0x8B5E
const GL_SAMPLER_3D                       = 0x8B5F
const GL_SAMPLER_CUBE                     = 0x8B60
const GL_SAMPLER_1D_SHADOW                = 0x8B61
const GL_SAMPLER_2D_SHADOW                = 0x8B62
const GL_DELETE_STATUS                    = 0x8B80
const GL_COMPILE_STATUS                   = 0x8B81
const GL_LINK_STATUS                      = 0x8B82
const GL_VALIDATE_STATUS                  = 0x8B83
const GL_INFO_LOG_LENGTH                  = 0x8B84
const GL_ATTACHED_SHADERS                 = 0x8B85
const GL_ACTIVE_UNIFORMS                  = 0x8B86
const GL_ACTIVE_UNIFORM_MAX_LENGTH        = 0x8B87
const GL_SHADER_SOURCE_LENGTH             = 0x8B88
const GL_ACTIVE_ATTRIBUTES                = 0x8B89
const GL_ACTIVE_ATTRIBUTE_MAX_LENGTH      = 0x8B8A
const GL_FRAGMENT_SHADER_DERIVATIVE_HINT  = 0x8B8B
const GL_SHADING_LANGUAGE_VERSION         = 0x8B8C
const GL_CURRENT_PROGRAM                  = 0x8B8D
const GL_POINT_SPRITE_COORD_ORIGIN        = 0x8CA0
const GL_LOWER_LEFT                       = 0x8CA1
const GL_UPPER_LEFT                       = 0x8CA2
const GL_STENCIL_BACK_REF                 = 0x8CA3
const GL_STENCIL_BACK_VALUE_MASK          = 0x8CA4
const GL_STENCIL_BACK_WRITEMASK           = 0x8CA5
