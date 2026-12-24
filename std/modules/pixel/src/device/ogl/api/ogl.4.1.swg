#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.4.1.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glActiveShaderProgram = func(pipeline: GLuint, program: GLuint)
internal var ext_glActiveShaderProgram: maybe extType_glActiveShaderProgram
public func glActiveShaderProgram(pipeline: GLuint, program: GLuint)
{
    let exfn_ = unwrap ext_glActiveShaderProgram
    exfn_(pipeline, program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindProgramPipeline = func(pipeline: GLuint)
internal var ext_glBindProgramPipeline: maybe extType_glBindProgramPipeline
public func glBindProgramPipeline(pipeline: GLuint)
{
    let exfn_ = unwrap ext_glBindProgramPipeline
    exfn_(pipeline)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearDepthf = func(d: GLfloat)
internal var ext_glClearDepthf: maybe extType_glClearDepthf
public func glClearDepthf(d: GLfloat)
{
    let exfn_ = unwrap ext_glClearDepthf
    exfn_(d)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateShaderProgramv = func(type: GLenum, count: GLsizei, strings: maybe *const maybe *const GLchar)->GLuint
internal var ext_glCreateShaderProgramv: maybe extType_glCreateShaderProgramv
public func glCreateShaderProgramv(type: GLenum, count: GLsizei, strings: maybe *const maybe *const GLchar)->GLuint
{
    let exfn_ = unwrap ext_glCreateShaderProgramv
    return exfn_(type, count, strings)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteProgramPipelines = func(n: GLsizei, pipelines: maybe *const GLuint)
internal var ext_glDeleteProgramPipelines: maybe extType_glDeleteProgramPipelines
public func glDeleteProgramPipelines(n: GLsizei, pipelines: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteProgramPipelines
    exfn_(n, pipelines)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthRangeArrayv = func(first: GLuint, count: GLsizei, v: maybe *const GLdouble)
internal var ext_glDepthRangeArrayv: maybe extType_glDepthRangeArrayv
public func glDepthRangeArrayv(first: GLuint, count: GLsizei, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glDepthRangeArrayv
    exfn_(first, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthRangeIndexed = func(index: GLuint, n: GLdouble, f: GLdouble)
internal var ext_glDepthRangeIndexed: maybe extType_glDepthRangeIndexed
public func glDepthRangeIndexed(index: GLuint, n: GLdouble, f: GLdouble)
{
    let exfn_ = unwrap ext_glDepthRangeIndexed
    exfn_(index, n, f)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDepthRangef = func(n: GLfloat, f: GLfloat)
internal var ext_glDepthRangef: maybe extType_glDepthRangef
public func glDepthRangef(n: GLfloat, f: GLfloat)
{
    let exfn_ = unwrap ext_glDepthRangef
    exfn_(n, f)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenProgramPipelines = func(n: GLsizei, pipelines: maybe *GLuint)
internal var ext_glGenProgramPipelines: maybe extType_glGenProgramPipelines
public func glGenProgramPipelines(n: GLsizei, pipelines: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenProgramPipelines
    exfn_(n, pipelines)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetDoublei_v = func(target: GLenum, index: GLuint, data: maybe *GLdouble)
internal var ext_glGetDoublei_v: maybe extType_glGetDoublei_v
public func glGetDoublei_v(target: GLenum, index: GLuint, data: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetDoublei_v
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFloati_v = func(target: GLenum, index: GLuint, data: maybe *GLfloat)
internal var ext_glGetFloati_v: maybe extType_glGetFloati_v
public func glGetFloati_v(target: GLenum, index: GLuint, data: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetFloati_v
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramBinary = func(program: GLuint, bufSize: GLsizei, length: maybe *GLsizei, binaryFormat: maybe *GLenum, binary: maybe *void)
internal var ext_glGetProgramBinary: maybe extType_glGetProgramBinary
public func glGetProgramBinary(program: GLuint, bufSize: GLsizei, length: maybe *GLsizei, binaryFormat: maybe *GLenum, binary: maybe *void)
{
    let exfn_ = unwrap ext_glGetProgramBinary
    exfn_(program, bufSize, length, binaryFormat, binary)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramPipelineInfoLog = func(pipeline: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
internal var ext_glGetProgramPipelineInfoLog: maybe extType_glGetProgramPipelineInfoLog
public func glGetProgramPipelineInfoLog(pipeline: GLuint, bufSize: GLsizei, length: maybe *GLsizei, infoLog: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetProgramPipelineInfoLog
    exfn_(pipeline, bufSize, length, infoLog)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramPipelineiv = func(pipeline: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetProgramPipelineiv: maybe extType_glGetProgramPipelineiv
public func glGetProgramPipelineiv(pipeline: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetProgramPipelineiv
    exfn_(pipeline, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetShaderPrecisionFormat = func(shadertype: GLenum, precisiontype: GLenum, range: maybe *GLint, precision: maybe *GLint)
internal var ext_glGetShaderPrecisionFormat: maybe extType_glGetShaderPrecisionFormat
public func glGetShaderPrecisionFormat(shadertype: GLenum, precisiontype: GLenum, range: maybe *GLint, precision: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetShaderPrecisionFormat
    exfn_(shadertype, precisiontype, range, precision)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexAttribLdv = func(index: GLuint, pname: GLenum, params: maybe *GLdouble)
internal var ext_glGetVertexAttribLdv: maybe extType_glGetVertexAttribLdv
public func glGetVertexAttribLdv(index: GLuint, pname: GLenum, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetVertexAttribLdv
    exfn_(index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsProgramPipeline = func(pipeline: GLuint)->GLboolean
internal var ext_glIsProgramPipeline: maybe extType_glIsProgramPipeline
public func glIsProgramPipeline(pipeline: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsProgramPipeline
    return exfn_(pipeline)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramBinary = func(program: GLuint, binaryFormat: GLenum, binary: maybe *const void, length: GLsizei)
internal var ext_glProgramBinary: maybe extType_glProgramBinary
public func glProgramBinary(program: GLuint, binaryFormat: GLenum, binary: maybe *const void, length: GLsizei)
{
    let exfn_ = unwrap ext_glProgramBinary
    exfn_(program, binaryFormat, binary, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramParameteri = func(program: GLuint, pname: GLenum, value: GLint)
internal var ext_glProgramParameteri: maybe extType_glProgramParameteri
public func glProgramParameteri(program: GLuint, pname: GLenum, value: GLint)
{
    let exfn_ = unwrap ext_glProgramParameteri
    exfn_(program, pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1d = func(program: GLuint, location: GLint, v0: GLdouble)
internal var ext_glProgramUniform1d: maybe extType_glProgramUniform1d
public func glProgramUniform1d(program: GLuint, location: GLint, v0: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform1d
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1dv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform1dv: maybe extType_glProgramUniform1dv
public func glProgramUniform1dv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform1dv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1f = func(program: GLuint, location: GLint, v0: GLfloat)
internal var ext_glProgramUniform1f: maybe extType_glProgramUniform1f
public func glProgramUniform1f(program: GLuint, location: GLint, v0: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform1f
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1fv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform1fv: maybe extType_glProgramUniform1fv
public func glProgramUniform1fv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform1fv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1i = func(program: GLuint, location: GLint, v0: GLint)
internal var ext_glProgramUniform1i: maybe extType_glProgramUniform1i
public func glProgramUniform1i(program: GLuint, location: GLint, v0: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform1i
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1iv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform1iv: maybe extType_glProgramUniform1iv
public func glProgramUniform1iv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform1iv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1ui = func(program: GLuint, location: GLint, v0: GLuint)
internal var ext_glProgramUniform1ui: maybe extType_glProgramUniform1ui
public func glProgramUniform1ui(program: GLuint, location: GLint, v0: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform1ui
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1uiv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform1uiv: maybe extType_glProgramUniform1uiv
public func glProgramUniform1uiv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform1uiv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2d = func(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble)
internal var ext_glProgramUniform2d: maybe extType_glProgramUniform2d
public func glProgramUniform2d(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform2d
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2dv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform2dv: maybe extType_glProgramUniform2dv
public func glProgramUniform2dv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform2dv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2f = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat)
internal var ext_glProgramUniform2f: maybe extType_glProgramUniform2f
public func glProgramUniform2f(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform2f
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2fv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform2fv: maybe extType_glProgramUniform2fv
public func glProgramUniform2fv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform2fv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2i = func(program: GLuint, location: GLint, v0: GLint, v1: GLint)
internal var ext_glProgramUniform2i: maybe extType_glProgramUniform2i
public func glProgramUniform2i(program: GLuint, location: GLint, v0: GLint, v1: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform2i
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2iv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform2iv: maybe extType_glProgramUniform2iv
public func glProgramUniform2iv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform2iv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2ui = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint)
internal var ext_glProgramUniform2ui: maybe extType_glProgramUniform2ui
public func glProgramUniform2ui(program: GLuint, location: GLint, v0: GLuint, v1: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform2ui
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2uiv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform2uiv: maybe extType_glProgramUniform2uiv
public func glProgramUniform2uiv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform2uiv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3d = func(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble, v2: GLdouble)
internal var ext_glProgramUniform3d: maybe extType_glProgramUniform3d
public func glProgramUniform3d(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble, v2: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform3d
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3dv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform3dv: maybe extType_glProgramUniform3dv
public func glProgramUniform3dv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform3dv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3f = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
internal var ext_glProgramUniform3f: maybe extType_glProgramUniform3f
public func glProgramUniform3f(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform3f
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3fv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform3fv: maybe extType_glProgramUniform3fv
public func glProgramUniform3fv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform3fv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3i = func(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint)
internal var ext_glProgramUniform3i: maybe extType_glProgramUniform3i
public func glProgramUniform3i(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform3i
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3iv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform3iv: maybe extType_glProgramUniform3iv
public func glProgramUniform3iv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform3iv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3ui = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
internal var ext_glProgramUniform3ui: maybe extType_glProgramUniform3ui
public func glProgramUniform3ui(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform3ui
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3uiv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform3uiv: maybe extType_glProgramUniform3uiv
public func glProgramUniform3uiv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform3uiv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4d = func(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble, v2: GLdouble, v3: GLdouble)
internal var ext_glProgramUniform4d: maybe extType_glProgramUniform4d
public func glProgramUniform4d(program: GLuint, location: GLint, v0: GLdouble, v1: GLdouble, v2: GLdouble, v3: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform4d
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4dv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform4dv: maybe extType_glProgramUniform4dv
public func glProgramUniform4dv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform4dv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4f = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
internal var ext_glProgramUniform4f: maybe extType_glProgramUniform4f
public func glProgramUniform4f(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform4f
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4fv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform4fv: maybe extType_glProgramUniform4fv
public func glProgramUniform4fv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform4fv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4i = func(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
internal var ext_glProgramUniform4i: maybe extType_glProgramUniform4i
public func glProgramUniform4i(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform4i
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4iv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform4iv: maybe extType_glProgramUniform4iv
public func glProgramUniform4iv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform4iv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4ui = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
internal var ext_glProgramUniform4ui: maybe extType_glProgramUniform4ui
public func glProgramUniform4ui(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform4ui
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4uiv = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform4uiv: maybe extType_glProgramUniform4uiv
public func glProgramUniform4uiv(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform4uiv
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2dv: maybe extType_glProgramUniformMatrix2dv
public func glProgramUniformMatrix2dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2fv: maybe extType_glProgramUniformMatrix2fv
public func glProgramUniformMatrix2fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x3dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2x3dv: maybe extType_glProgramUniformMatrix2x3dv
public func glProgramUniformMatrix2x3dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x3dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x3fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2x3fv: maybe extType_glProgramUniformMatrix2x3fv
public func glProgramUniformMatrix2x3fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x3fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x4dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2x4dv: maybe extType_glProgramUniformMatrix2x4dv
public func glProgramUniformMatrix2x4dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x4dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x4fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2x4fv: maybe extType_glProgramUniformMatrix2x4fv
public func glProgramUniformMatrix2x4fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x4fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3dv: maybe extType_glProgramUniformMatrix3dv
public func glProgramUniformMatrix3dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3fv: maybe extType_glProgramUniformMatrix3fv
public func glProgramUniformMatrix3fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x2dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3x2dv: maybe extType_glProgramUniformMatrix3x2dv
public func glProgramUniformMatrix3x2dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x2dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x2fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3x2fv: maybe extType_glProgramUniformMatrix3x2fv
public func glProgramUniformMatrix3x2fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x2fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x4dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3x4dv: maybe extType_glProgramUniformMatrix3x4dv
public func glProgramUniformMatrix3x4dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x4dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x4fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3x4fv: maybe extType_glProgramUniformMatrix3x4fv
public func glProgramUniformMatrix3x4fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x4fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4dv: maybe extType_glProgramUniformMatrix4dv
public func glProgramUniformMatrix4dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4fv: maybe extType_glProgramUniformMatrix4fv
public func glProgramUniformMatrix4fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x2dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4x2dv: maybe extType_glProgramUniformMatrix4x2dv
public func glProgramUniformMatrix4x2dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x2dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x2fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4x2fv: maybe extType_glProgramUniformMatrix4x2fv
public func glProgramUniformMatrix4x2fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x2fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x3dv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4x3dv: maybe extType_glProgramUniformMatrix4x3dv
public func glProgramUniformMatrix4x3dv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x3dv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x3fv = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4x3fv: maybe extType_glProgramUniformMatrix4x3fv
public func glProgramUniformMatrix4x3fv(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x3fv
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glReleaseShaderCompiler = func()
internal var ext_glReleaseShaderCompiler: maybe extType_glReleaseShaderCompiler
public func glReleaseShaderCompiler()
{
    let exfn_ = unwrap ext_glReleaseShaderCompiler
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScissorArrayv = func(first: GLuint, count: GLsizei, v: maybe *const GLint)
internal var ext_glScissorArrayv: maybe extType_glScissorArrayv
public func glScissorArrayv(first: GLuint, count: GLsizei, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glScissorArrayv
    exfn_(first, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScissorIndexed = func(index: GLuint, left: GLint, bottom: GLint, width: GLsizei, height: GLsizei)
internal var ext_glScissorIndexed: maybe extType_glScissorIndexed
public func glScissorIndexed(index: GLuint, left: GLint, bottom: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glScissorIndexed
    exfn_(index, left, bottom, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glScissorIndexedv = func(index: GLuint, v: maybe *const GLint)
internal var ext_glScissorIndexedv: maybe extType_glScissorIndexedv
public func glScissorIndexedv(index: GLuint, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glScissorIndexedv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShaderBinary = func(count: GLsizei, shaders: maybe *const GLuint, binaryFormat: GLenum, binary: maybe *const void, length: GLsizei)
internal var ext_glShaderBinary: maybe extType_glShaderBinary
public func glShaderBinary(count: GLsizei, shaders: maybe *const GLuint, binaryFormat: GLenum, binary: maybe *const void, length: GLsizei)
{
    let exfn_ = unwrap ext_glShaderBinary
    exfn_(count, shaders, binaryFormat, binary, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUseProgramStages = func(pipeline: GLuint, stages: GLbitfield, program: GLuint)
internal var ext_glUseProgramStages: maybe extType_glUseProgramStages
public func glUseProgramStages(pipeline: GLuint, stages: GLbitfield, program: GLuint)
{
    let exfn_ = unwrap ext_glUseProgramStages
    exfn_(pipeline, stages, program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glValidateProgramPipeline = func(pipeline: GLuint)
internal var ext_glValidateProgramPipeline: maybe extType_glValidateProgramPipeline
public func glValidateProgramPipeline(pipeline: GLuint)
{
    let exfn_ = unwrap ext_glValidateProgramPipeline
    exfn_(pipeline)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1d = func(index: GLuint, x: GLdouble)
internal var ext_glVertexAttribL1d: maybe extType_glVertexAttribL1d
public func glVertexAttribL1d(index: GLuint, x: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL1d
    exfn_(index, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL1dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttribL1dv: maybe extType_glVertexAttribL1dv
public func glVertexAttribL1dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL1dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2d = func(index: GLuint, x: GLdouble, y: GLdouble)
internal var ext_glVertexAttribL2d: maybe extType_glVertexAttribL2d
public func glVertexAttribL2d(index: GLuint, x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL2d
    exfn_(index, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL2dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttribL2dv: maybe extType_glVertexAttribL2dv
public func glVertexAttribL2dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL2dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3d = func(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glVertexAttribL3d: maybe extType_glVertexAttribL3d
public func glVertexAttribL3d(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL3d
    exfn_(index, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL3dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttribL3dv: maybe extType_glVertexAttribL3dv
public func glVertexAttribL3dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL3dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4d = func(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glVertexAttribL4d: maybe extType_glVertexAttribL4d
public func glVertexAttribL4d(index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL4d
    exfn_(index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribL4dv = func(index: GLuint, v: maybe *const GLdouble)
internal var ext_glVertexAttribL4dv: maybe extType_glVertexAttribL4dv
public func glVertexAttribL4dv(index: GLuint, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glVertexAttribL4dv
    exfn_(index, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribLPointer = func(index: GLuint, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
internal var ext_glVertexAttribLPointer: maybe extType_glVertexAttribLPointer
public func glVertexAttribLPointer(index: GLuint, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glVertexAttribLPointer
    exfn_(index, size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glViewportArrayv = func(first: GLuint, count: GLsizei, v: maybe *const GLfloat)
internal var ext_glViewportArrayv: maybe extType_glViewportArrayv
public func glViewportArrayv(first: GLuint, count: GLsizei, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glViewportArrayv
    exfn_(first, count, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glViewportIndexedf = func(index: GLuint, x: GLfloat, y: GLfloat, w: GLfloat, h: GLfloat)
internal var ext_glViewportIndexedf: maybe extType_glViewportIndexedf
public func glViewportIndexedf(index: GLuint, x: GLfloat, y: GLfloat, w: GLfloat, h: GLfloat)
{
    let exfn_ = unwrap ext_glViewportIndexedf
    exfn_(index, x, y, w, h)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glViewportIndexedfv = func(index: GLuint, v: maybe *const GLfloat)
internal var ext_glViewportIndexedfv: maybe extType_glViewportIndexedfv
public func glViewportIndexedfv(index: GLuint, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glViewportIndexedfv
    exfn_(index, v)
}
// swc-format on
// END GENERATED

const GL_FIXED                            = 0x140C
const GL_IMPLEMENTATION_COLOR_READ_TYPE   = 0x8B9A
const GL_IMPLEMENTATION_COLOR_READ_FORMAT = 0x8B9B
const GL_LOW_FLOAT                        = 0x8DF0
const GL_MEDIUM_FLOAT                     = 0x8DF1
const GL_HIGH_FLOAT                       = 0x8DF2
const GL_LOW_INT                          = 0x8DF3
const GL_MEDIUM_INT                       = 0x8DF4
const GL_HIGH_INT                         = 0x8DF5
const GL_SHADER_COMPILER                  = 0x8DFA
const GL_SHADER_BINARY_FORMATS            = 0x8DF8
const GL_NUM_SHADER_BINARY_FORMATS        = 0x8DF9
const GL_MAX_VERTEX_UNIFORM_VECTORS       = 0x8DFB
const GL_MAX_VARYING_VECTORS              = 0x8DFC
const GL_MAX_FRAGMENT_UNIFORM_VECTORS     = 0x8DFD
const GL_RGB565                           = 0x8D62
const GL_PROGRAM_BINARY_RETRIEVABLE_HINT  = 0x8257
const GL_PROGRAM_BINARY_LENGTH            = 0x8741
const GL_NUM_PROGRAM_BINARY_FORMATS       = 0x87FE
const GL_PROGRAM_BINARY_FORMATS           = 0x87FF
const GL_VERTEX_SHADER_BIT                = 0x00000001
const GL_FRAGMENT_SHADER_BIT              = 0x00000002
const GL_GEOMETRY_SHADER_BIT              = 0x00000004
const GL_TESS_CONTROL_SHADER_BIT          = 0x00000008
const GL_TESS_EVALUATION_SHADER_BIT       = 0x00000010
const GL_ALL_SHADER_BITS                  = 0xFFFFFFFF
const GL_PROGRAM_SEPARABLE                = 0x8258
const GL_ACTIVE_PROGRAM                   = 0x8259
const GL_PROGRAM_PIPELINE_BINDING         = 0x825A
const GL_MAX_VIEWPORTS                    = 0x825B
const GL_VIEWPORT_SUBPIXEL_BITS           = 0x825C
const GL_VIEWPORT_BOUNDS_RANGE            = 0x825D
const GL_LAYER_PROVOKING_VERTEX           = 0x825E
const GL_VIEWPORT_INDEX_PROVOKING_VERTEX  = 0x825F
const GL_UNDEFINED_VERTEX                 = 0x8260
