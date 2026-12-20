#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.3.3.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindFragDataLocationIndexed = func(program: GLuint, colorNumber: GLuint, index: GLuint, name: maybe *const GLchar)
internal var ext_glBindFragDataLocationIndexed: maybe extType_glBindFragDataLocationIndexed
public func glBindFragDataLocationIndexed(program: GLuint, colorNumber: GLuint, index: GLuint, name: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glBindFragDataLocationIndexed
    exfn_(program, colorNumber, index, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindSampler = func(unit: GLuint, sampler: GLuint)
internal var ext_glBindSampler: maybe extType_glBindSampler
public func glBindSampler(unit: GLuint, sampler: GLuint)
{
    let exfn_ = unwrap ext_glBindSampler
    exfn_(unit, sampler)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteSamplers = func(count: GLsizei, samplers: maybe *const GLuint)
internal var ext_glDeleteSamplers: maybe extType_glDeleteSamplers
public func glDeleteSamplers(count: GLsizei, samplers: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteSamplers
    exfn_(count, samplers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenSamplers = func(count: GLsizei, samplers: maybe *GLuint)
internal var ext_glGenSamplers: maybe extType_glGenSamplers
public func glGenSamplers(count: GLsizei, samplers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenSamplers
    exfn_(count, samplers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFragDataIndex = func(program: GLuint, name: maybe *const GLchar)->GLint
internal var ext_glGetFragDataIndex: maybe extType_glGetFragDataIndex
public func glGetFragDataIndex(program: GLuint, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetFragDataIndex
    return exfn_(program, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryObjecti64v = func(id: GLuint, pname: GLenum, params: maybe *GLint64)
internal var ext_glGetQueryObjecti64v: maybe extType_glGetQueryObjecti64v
public func glGetQueryObjecti64v(id: GLuint, pname: GLenum, params: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetQueryObjecti64v
    exfn_(id, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryObjectui64v = func(id: GLuint, pname: GLenum, params: maybe *GLuint64)
internal var ext_glGetQueryObjectui64v: maybe extType_glGetQueryObjectui64v
public func glGetQueryObjectui64v(id: GLuint, pname: GLenum, params: maybe *GLuint64)
{
    let exfn_ = unwrap ext_glGetQueryObjectui64v
    exfn_(id, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSamplerParameterIiv = func(sampler: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetSamplerParameterIiv: maybe extType_glGetSamplerParameterIiv
public func glGetSamplerParameterIiv(sampler: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetSamplerParameterIiv
    exfn_(sampler, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSamplerParameterIuiv = func(sampler: GLuint, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetSamplerParameterIuiv: maybe extType_glGetSamplerParameterIuiv
public func glGetSamplerParameterIuiv(sampler: GLuint, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetSamplerParameterIuiv
    exfn_(sampler, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSamplerParameterfv = func(sampler: GLuint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetSamplerParameterfv: maybe extType_glGetSamplerParameterfv
public func glGetSamplerParameterfv(sampler: GLuint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetSamplerParameterfv
    exfn_(sampler, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSamplerParameteriv = func(sampler: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetSamplerParameteriv: maybe extType_glGetSamplerParameteriv
public func glGetSamplerParameteriv(sampler: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetSamplerParameteriv
    exfn_(sampler, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsSampler = func(sampler: GLuint)->GLboolean
internal var ext_glIsSampler: maybe extType_glIsSampler
public func glIsSampler(sampler: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsSampler
    return exfn_(sampler)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glQueryCounter = func(id: GLuint, target: GLenum)
internal var ext_glQueryCounter: maybe extType_glQueryCounter
public func glQueryCounter(id: GLuint, target: GLenum)
{
    let exfn_ = unwrap ext_glQueryCounter
    exfn_(id, target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameterIiv = func(sampler: GLuint, pname: GLenum, param: maybe *const GLint)
internal var ext_glSamplerParameterIiv: maybe extType_glSamplerParameterIiv
public func glSamplerParameterIiv(sampler: GLuint, pname: GLenum, param: maybe *const GLint)
{
    let exfn_ = unwrap ext_glSamplerParameterIiv
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameterIuiv = func(sampler: GLuint, pname: GLenum, param: maybe *const GLuint)
internal var ext_glSamplerParameterIuiv: maybe extType_glSamplerParameterIuiv
public func glSamplerParameterIuiv(sampler: GLuint, pname: GLenum, param: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glSamplerParameterIuiv
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameterf = func(sampler: GLuint, pname: GLenum, param: GLfloat)
internal var ext_glSamplerParameterf: maybe extType_glSamplerParameterf
public func glSamplerParameterf(sampler: GLuint, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glSamplerParameterf
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameterfv = func(sampler: GLuint, pname: GLenum, param: maybe *const GLfloat)
internal var ext_glSamplerParameterfv: maybe extType_glSamplerParameterfv
public func glSamplerParameterfv(sampler: GLuint, pname: GLenum, param: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glSamplerParameterfv
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameteri = func(sampler: GLuint, pname: GLenum, param: GLint)
internal var ext_glSamplerParameteri: maybe extType_glSamplerParameteri
public func glSamplerParameteri(sampler: GLuint, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glSamplerParameteri
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSamplerParameteriv = func(sampler: GLuint, pname: GLenum, param: maybe *const GLint)
internal var ext_glSamplerParameteriv: maybe extType_glSamplerParameteriv
public func glSamplerParameteriv(sampler: GLuint, pname: GLenum, param: maybe *const GLint)
{
    let exfn_ = unwrap ext_glSamplerParameteriv
    exfn_(sampler, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribDivisor = func(index: GLuint, divisor: GLuint)
internal var ext_glVertexAttribDivisor: maybe extType_glVertexAttribDivisor
public func glVertexAttribDivisor(index: GLuint, divisor: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribDivisor
    exfn_(index, divisor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP1ui = func(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
internal var ext_glVertexAttribP1ui: maybe extType_glVertexAttribP1ui
public func glVertexAttribP1ui(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP1ui
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP1uiv = func(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
internal var ext_glVertexAttribP1uiv: maybe extType_glVertexAttribP1uiv
public func glVertexAttribP1uiv(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP1uiv
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP2ui = func(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
internal var ext_glVertexAttribP2ui: maybe extType_glVertexAttribP2ui
public func glVertexAttribP2ui(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP2ui
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP2uiv = func(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
internal var ext_glVertexAttribP2uiv: maybe extType_glVertexAttribP2uiv
public func glVertexAttribP2uiv(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP2uiv
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP3ui = func(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
internal var ext_glVertexAttribP3ui: maybe extType_glVertexAttribP3ui
public func glVertexAttribP3ui(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP3ui
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP3uiv = func(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
internal var ext_glVertexAttribP3uiv: maybe extType_glVertexAttribP3uiv
public func glVertexAttribP3uiv(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP3uiv
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP4ui = func(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
internal var ext_glVertexAttribP4ui: maybe extType_glVertexAttribP4ui
public func glVertexAttribP4ui(index: GLuint, type: GLenum, normalized: GLboolean, value: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP4ui
    exfn_(index, type, normalized, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribP4uiv = func(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
internal var ext_glVertexAttribP4uiv: maybe extType_glVertexAttribP4uiv
public func glVertexAttribP4uiv(index: GLuint, type: GLenum, normalized: GLboolean, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribP4uiv
    exfn_(index, type, normalized, value)
}
// swc-format on
// END GENERATED

const GL_VERTEX_ATTRIB_ARRAY_DIVISOR  = 0x88FE
const GL_RGB10_A2UI                   = 0x906F
const GL_SRC1_COLOR                   = 0x88F9
const GL_ONE_MINUS_SRC1_COLOR         = 0x88FA
const GL_ONE_MINUS_SRC1_ALPHA         = 0x88FB
const GL_MAX_DUAL_SOURCE_DRAW_BUFFERS = 0x88FC
const GL_ANY_SAMPLES_PASSED           = 0x8C2F
const GL_SAMPLER_BINDING              = 0x8919
const GL_TEXTURE_SWIZZLE_R            = 0x8E42
const GL_TEXTURE_SWIZZLE_G            = 0x8E43
const GL_TEXTURE_SWIZZLE_B            = 0x8E44
const GL_TEXTURE_SWIZZLE_A            = 0x8E45
const GL_TEXTURE_SWIZZLE_RGBA         = 0x8E46
const GL_TIME_ELAPSED                 = 0x88BF
const GL_TIMESTAMP                    = 0x8E28
const GL_INT_2_10_10_10_REV           = 0x8D9F
