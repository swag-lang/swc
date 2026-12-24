#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.4.0.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginQueryIndexed = func(target: GLenum, index: GLuint, id: GLuint)
internal var ext_glBeginQueryIndexed: maybe extType_glBeginQueryIndexed
public func glBeginQueryIndexed(target: GLenum, index: GLuint, id: GLuint)
{
    let exfn_ = unwrap ext_glBeginQueryIndexed
    exfn_(target, index, id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindTransformFeedback = func(target: GLenum, id: GLuint)
internal var ext_glBindTransformFeedback: maybe extType_glBindTransformFeedback
public func glBindTransformFeedback(target: GLenum, id: GLuint)
{
    let exfn_ = unwrap ext_glBindTransformFeedback
    exfn_(target, id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendEquationSeparatei = func(buf: GLuint, modeRGB: GLenum, modeAlpha: GLenum)
internal var ext_glBlendEquationSeparatei: maybe extType_glBlendEquationSeparatei
public func glBlendEquationSeparatei(buf: GLuint, modeRGB: GLenum, modeAlpha: GLenum)
{
    let exfn_ = unwrap ext_glBlendEquationSeparatei
    exfn_(buf, modeRGB, modeAlpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendEquationi = func(buf: GLuint, mode: GLenum)
internal var ext_glBlendEquationi: maybe extType_glBlendEquationi
public func glBlendEquationi(buf: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glBlendEquationi
    exfn_(buf, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendFuncSeparatei = func(buf: GLuint, srcRGB: GLenum, dstRGB: GLenum, srcAlpha: GLenum, dstAlpha: GLenum)
internal var ext_glBlendFuncSeparatei: maybe extType_glBlendFuncSeparatei
public func glBlendFuncSeparatei(buf: GLuint, srcRGB: GLenum, dstRGB: GLenum, srcAlpha: GLenum, dstAlpha: GLenum)
{
    let exfn_ = unwrap ext_glBlendFuncSeparatei
    exfn_(buf, srcRGB, dstRGB, srcAlpha, dstAlpha)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendFunci = func(buf: GLuint, src: GLenum, dst: GLenum)
internal var ext_glBlendFunci: maybe extType_glBlendFunci
public func glBlendFunci(buf: GLuint, src: GLenum, dst: GLenum)
{
    let exfn_ = unwrap ext_glBlendFunci
    exfn_(buf, src, dst)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteTransformFeedbacks = func(n: GLsizei, ids: maybe *const GLuint)
internal var ext_glDeleteTransformFeedbacks: maybe extType_glDeleteTransformFeedbacks
public func glDeleteTransformFeedbacks(n: GLsizei, ids: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteTransformFeedbacks
    exfn_(n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawArraysIndirect = func(mode: GLenum, indirect: maybe *const void)
internal var ext_glDrawArraysIndirect: maybe extType_glDrawArraysIndirect
public func glDrawArraysIndirect(mode: GLenum, indirect: maybe *const void)
{
    let exfn_ = unwrap ext_glDrawArraysIndirect
    exfn_(mode, indirect)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElementsIndirect = func(mode: GLenum, type: GLenum, indirect: maybe *const void)
internal var ext_glDrawElementsIndirect: maybe extType_glDrawElementsIndirect
public func glDrawElementsIndirect(mode: GLenum, type: GLenum, indirect: maybe *const void)
{
    let exfn_ = unwrap ext_glDrawElementsIndirect
    exfn_(mode, type, indirect)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawTransformFeedback = func(mode: GLenum, id: GLuint)
internal var ext_glDrawTransformFeedback: maybe extType_glDrawTransformFeedback
public func glDrawTransformFeedback(mode: GLenum, id: GLuint)
{
    let exfn_ = unwrap ext_glDrawTransformFeedback
    exfn_(mode, id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawTransformFeedbackStream = func(mode: GLenum, id: GLuint, stream: GLuint)
internal var ext_glDrawTransformFeedbackStream: maybe extType_glDrawTransformFeedbackStream
public func glDrawTransformFeedbackStream(mode: GLenum, id: GLuint, stream: GLuint)
{
    let exfn_ = unwrap ext_glDrawTransformFeedbackStream
    exfn_(mode, id, stream)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndQueryIndexed = func(target: GLenum, index: GLuint)
internal var ext_glEndQueryIndexed: maybe extType_glEndQueryIndexed
public func glEndQueryIndexed(target: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glEndQueryIndexed
    exfn_(target, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenTransformFeedbacks = func(n: GLsizei, ids: maybe *GLuint)
internal var ext_glGenTransformFeedbacks: maybe extType_glGenTransformFeedbacks
public func glGenTransformFeedbacks(n: GLsizei, ids: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenTransformFeedbacks
    exfn_(n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveSubroutineName = func(program: GLuint, shadertype: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
internal var ext_glGetActiveSubroutineName: maybe extType_glGetActiveSubroutineName
public func glGetActiveSubroutineName(program: GLuint, shadertype: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveSubroutineName
    exfn_(program, shadertype, index, bufSize, length, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveSubroutineUniformName = func(program: GLuint, shadertype: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
internal var ext_glGetActiveSubroutineUniformName: maybe extType_glGetActiveSubroutineUniformName
public func glGetActiveSubroutineUniformName(program: GLuint, shadertype: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveSubroutineUniformName
    exfn_(program, shadertype, index, bufSize, length, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveSubroutineUniformiv = func(program: GLuint, shadertype: GLenum, index: GLuint, pname: GLenum, values: maybe *GLint)
internal var ext_glGetActiveSubroutineUniformiv: maybe extType_glGetActiveSubroutineUniformiv
public func glGetActiveSubroutineUniformiv(program: GLuint, shadertype: GLenum, index: GLuint, pname: GLenum, values: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetActiveSubroutineUniformiv
    exfn_(program, shadertype, index, pname, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramStageiv = func(program: GLuint, shadertype: GLenum, pname: GLenum, values: maybe *GLint)
internal var ext_glGetProgramStageiv: maybe extType_glGetProgramStageiv
public func glGetProgramStageiv(program: GLuint, shadertype: GLenum, pname: GLenum, values: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetProgramStageiv
    exfn_(program, shadertype, pname, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryIndexediv = func(target: GLenum, index: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetQueryIndexediv: maybe extType_glGetQueryIndexediv
public func glGetQueryIndexediv(target: GLenum, index: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetQueryIndexediv
    exfn_(target, index, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSubroutineIndex = func(program: GLuint, shadertype: GLenum, name: maybe *const GLchar)->GLuint
internal var ext_glGetSubroutineIndex: maybe extType_glGetSubroutineIndex
public func glGetSubroutineIndex(program: GLuint, shadertype: GLenum, name: maybe *const GLchar)->GLuint
{
    let exfn_ = unwrap ext_glGetSubroutineIndex
    return exfn_(program, shadertype, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSubroutineUniformLocation = func(program: GLuint, shadertype: GLenum, name: maybe *const GLchar)->GLint
internal var ext_glGetSubroutineUniformLocation: maybe extType_glGetSubroutineUniformLocation
public func glGetSubroutineUniformLocation(program: GLuint, shadertype: GLenum, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetSubroutineUniformLocation
    return exfn_(program, shadertype, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformSubroutineuiv = func(shadertype: GLenum, location: GLint, params: maybe *GLuint)
internal var ext_glGetUniformSubroutineuiv: maybe extType_glGetUniformSubroutineuiv
public func glGetUniformSubroutineuiv(shadertype: GLenum, location: GLint, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetUniformSubroutineuiv
    exfn_(shadertype, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformdv = func(program: GLuint, location: GLint, params: maybe *GLdouble)
internal var ext_glGetUniformdv: maybe extType_glGetUniformdv
public func glGetUniformdv(program: GLuint, location: GLint, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetUniformdv
    exfn_(program, location, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsTransformFeedback = func(id: GLuint)->GLboolean
internal var ext_glIsTransformFeedback: maybe extType_glIsTransformFeedback
public func glIsTransformFeedback(id: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsTransformFeedback
    return exfn_(id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMinSampleShading = func(value: GLclampf)
internal var ext_glMinSampleShading: maybe extType_glMinSampleShading
public func glMinSampleShading(value: GLclampf)
{
    let exfn_ = unwrap ext_glMinSampleShading
    exfn_(value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPatchParameterfv = func(pname: GLenum, values: maybe *const GLfloat)
internal var ext_glPatchParameterfv: maybe extType_glPatchParameterfv
public func glPatchParameterfv(pname: GLenum, values: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glPatchParameterfv
    exfn_(pname, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPatchParameteri = func(pname: GLenum, value: GLint)
internal var ext_glPatchParameteri: maybe extType_glPatchParameteri
public func glPatchParameteri(pname: GLenum, value: GLint)
{
    let exfn_ = unwrap ext_glPatchParameteri
    exfn_(pname, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPauseTransformFeedback = func()
internal var ext_glPauseTransformFeedback: maybe extType_glPauseTransformFeedback
public func glPauseTransformFeedback()
{
    let exfn_ = unwrap ext_glPauseTransformFeedback
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glResumeTransformFeedback = func()
internal var ext_glResumeTransformFeedback: maybe extType_glResumeTransformFeedback
public func glResumeTransformFeedback()
{
    let exfn_ = unwrap ext_glResumeTransformFeedback
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1d = func(location: GLint, x: GLdouble)
internal var ext_glUniform1d: maybe extType_glUniform1d
public func glUniform1d(location: GLint, x: GLdouble)
{
    let exfn_ = unwrap ext_glUniform1d
    exfn_(location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform1dv = func(location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glUniform1dv: maybe extType_glUniform1dv
public func glUniform1dv(location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniform1dv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2d = func(location: GLint, x: GLdouble, y: GLdouble)
internal var ext_glUniform2d: maybe extType_glUniform2d
public func glUniform2d(location: GLint, x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glUniform2d
    exfn_(location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform2dv = func(location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glUniform2dv: maybe extType_glUniform2dv
public func glUniform2dv(location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniform2dv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3d = func(location: GLint, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glUniform3d: maybe extType_glUniform3d
public func glUniform3d(location: GLint, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glUniform3d
    exfn_(location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform3dv = func(location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glUniform3dv: maybe extType_glUniform3dv
public func glUniform3dv(location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniform3dv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4d = func(location: GLint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glUniform4d: maybe extType_glUniform4d
public func glUniform4d(location: GLint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glUniform4d
    exfn_(location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniform4dv = func(location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glUniform4dv: maybe extType_glUniform4dv
public func glUniform4dv(location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniform4dv
    exfn_(location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix2dv: maybe extType_glUniformMatrix2dv
public func glUniformMatrix2dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix2dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2x3dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix2x3dv: maybe extType_glUniformMatrix2x3dv
public func glUniformMatrix2x3dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix2x3dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2x4dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix2x4dv: maybe extType_glUniformMatrix2x4dv
public func glUniformMatrix2x4dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix2x4dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix3dv: maybe extType_glUniformMatrix3dv
public func glUniformMatrix3dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix3dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3x2dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix3x2dv: maybe extType_glUniformMatrix3x2dv
public func glUniformMatrix3x2dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix3x2dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3x4dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix3x4dv: maybe extType_glUniformMatrix3x4dv
public func glUniformMatrix3x4dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix3x4dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix4dv: maybe extType_glUniformMatrix4dv
public func glUniformMatrix4dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix4dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4x2dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix4x2dv: maybe extType_glUniformMatrix4x2dv
public func glUniformMatrix4x2dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix4x2dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4x3dv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glUniformMatrix4x3dv: maybe extType_glUniformMatrix4x3dv
public func glUniformMatrix4x3dv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glUniformMatrix4x3dv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformSubroutinesuiv = func(shadertype: GLenum, count: GLsizei, indices: maybe *const GLuint)
internal var ext_glUniformSubroutinesuiv: maybe extType_glUniformSubroutinesuiv
public func glUniformSubroutinesuiv(shadertype: GLenum, count: GLsizei, indices: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glUniformSubroutinesuiv
    exfn_(shadertype, count, indices)
}
// swc-format on
// END GENERATED

const GL_SAMPLE_SHADING                                     = 0x8C36
const GL_MIN_SAMPLE_SHADING_VALUE                           = 0x8C37
const GL_MIN_PROGRAM_TEXTURE_GATHER_OFFSET                  = 0x8E5E
const GL_MAX_PROGRAM_TEXTURE_GATHER_OFFSET                  = 0x8E5F
const GL_MAX_PROGRAM_TEXTURE_GATHER_COMPONENTS              = 0x8F9F
const GL_TEXTURE_CUBE_MAP_ARRAY                             = 0x9009
const GL_TEXTURE_BINDING_CUBE_MAP_ARRAY                     = 0x900A
const GL_PROXY_TEXTURE_CUBE_MAP_ARRAY                       = 0x900B
const GL_SAMPLER_CUBE_MAP_ARRAY                             = 0x900C
const GL_SAMPLER_CUBE_MAP_ARRAY_SHADOW                      = 0x900D
const GL_INT_SAMPLER_CUBE_MAP_ARRAY                         = 0x900E
const GL_UNSIGNED_INT_SAMPLER_CUBE_MAP_ARRAY                = 0x900F
const GL_DRAW_INDIRECT_BUFFER                               = 0x8F3F
const GL_DRAW_INDIRECT_BUFFER_BINDING                       = 0x8F43
const GL_GEOMETRY_SHADER_INVOCATIONS                        = 0x887F
const GL_MAX_GEOMETRY_SHADER_INVOCATIONS                    = 0x8E5A
const GL_MIN_FRAGMENT_INTERPOLATION_OFFSET                  = 0x8E5B
const GL_MAX_FRAGMENT_INTERPOLATION_OFFSET                  = 0x8E5C
const GL_FRAGMENT_INTERPOLATION_OFFSET_BITS                 = 0x8E5D
const GL_MAX_VERTEX_STREAMS                                 = 0x8E71
const GL_DOUBLE_VEC2                                        = 0x8FFC
const GL_DOUBLE_VEC3                                        = 0x8FFD
const GL_DOUBLE_VEC4                                        = 0x8FFE
const GL_DOUBLE_MAT2                                        = 0x8F46
const GL_DOUBLE_MAT3                                        = 0x8F47
const GL_DOUBLE_MAT4                                        = 0x8F48
const GL_DOUBLE_MAT2x3                                      = 0x8F49
const GL_DOUBLE_MAT2x4                                      = 0x8F4A
const GL_DOUBLE_MAT3x2                                      = 0x8F4B
const GL_DOUBLE_MAT3x4                                      = 0x8F4C
const GL_DOUBLE_MAT4x2                                      = 0x8F4D
const GL_DOUBLE_MAT4x3                                      = 0x8F4E
const GL_ACTIVE_SUBROUTINES                                 = 0x8DE5
const GL_ACTIVE_SUBROUTINE_UNIFORMS                         = 0x8DE6
const GL_ACTIVE_SUBROUTINE_UNIFORM_LOCATIONS                = 0x8E47
const GL_ACTIVE_SUBROUTINE_MAX_LENGTH                       = 0x8E48
const GL_ACTIVE_SUBROUTINE_UNIFORM_MAX_LENGTH               = 0x8E49
const GL_MAX_SUBROUTINES                                    = 0x8DE7
const GL_MAX_SUBROUTINE_UNIFORM_LOCATIONS                   = 0x8DE8
const GL_NUM_COMPATIBLE_SUBROUTINES                         = 0x8E4A
const GL_COMPATIBLE_SUBROUTINES                             = 0x8E4B
const GL_PATCHES                                            = 0x000E
const GL_PATCH_VERTICES                                     = 0x8E72
const GL_PATCH_DEFAULT_INNER_LEVEL                          = 0x8E73
const GL_PATCH_DEFAULT_OUTER_LEVEL                          = 0x8E74
const GL_TESS_CONTROL_OUTPUT_VERTICES                       = 0x8E75
const GL_TESS_GEN_MODE                                      = 0x8E76
const GL_TESS_GEN_SPACING                                   = 0x8E77
const GL_TESS_GEN_VERTEX_ORDER                              = 0x8E78
const GL_TESS_GEN_POINT_MODE                                = 0x8E79
const GL_ISOLINES                                           = 0x8E7A
const GL_FRACTIONAL_ODD                                     = 0x8E7B
const GL_FRACTIONAL_EVEN                                    = 0x8E7C
const GL_MAX_PATCH_VERTICES                                 = 0x8E7D
const GL_MAX_TESS_GEN_LEVEL                                 = 0x8E7E
const GL_MAX_TESS_CONTROL_UNIFORM_COMPONENTS                = 0x8E7F
const GL_MAX_TESS_EVALUATION_UNIFORM_COMPONENTS             = 0x8E80
const GL_MAX_TESS_CONTROL_TEXTURE_IMAGE_UNITS               = 0x8E81
const GL_MAX_TESS_EVALUATION_TEXTURE_IMAGE_UNITS            = 0x8E82
const GL_MAX_TESS_CONTROL_OUTPUT_COMPONENTS                 = 0x8E83
const GL_MAX_TESS_PATCH_COMPONENTS                          = 0x8E84
const GL_MAX_TESS_CONTROL_TOTAL_OUTPUT_COMPONENTS           = 0x8E85
const GL_MAX_TESS_EVALUATION_OUTPUT_COMPONENTS              = 0x8E86
const GL_MAX_TESS_CONTROL_UNIFORM_BLOCKS                    = 0x8E89
const GL_MAX_TESS_EVALUATION_UNIFORM_BLOCKS                 = 0x8E8A
const GL_MAX_TESS_CONTROL_INPUT_COMPONENTS                  = 0x886C
const GL_MAX_TESS_EVALUATION_INPUT_COMPONENTS               = 0x886D
const GL_MAX_COMBINED_TESS_CONTROL_UNIFORM_COMPONENTS       = 0x8E1E
const GL_MAX_COMBINED_TESS_EVALUATION_UNIFORM_COMPONENTS    = 0x8E1F
const GL_UNIFORM_BLOCK_REFERENCED_BY_TESS_CONTROL_SHADER    = 0x84F0
const GL_UNIFORM_BLOCK_REFERENCED_BY_TESS_EVALUATION_SHADER = 0x84F1
const GL_TESS_EVALUATION_SHADER                             = 0x8E87
const GL_TESS_CONTROL_SHADER                                = 0x8E88
const GL_TRANSFORM_FEEDBACK                                 = 0x8E22
const GL_TRANSFORM_FEEDBACK_BUFFER_PAUSED                   = 0x8E23
const GL_TRANSFORM_FEEDBACK_BUFFER_ACTIVE                   = 0x8E24
const GL_TRANSFORM_FEEDBACK_BINDING                         = 0x8E25
const GL_MAX_TRANSFORM_FEEDBACK_BUFFERS                     = 0x8E70
