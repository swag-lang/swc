#global public
#global namespace Ogl

using Swag

alias GLsync = maybe *void

// BEGIN GENERATED ogl.3.2.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glClientWaitSync = func(sync: GLsync, flags: GLbitfield, timeout: GLuint64)->GLenum
internal var ext_glClientWaitSync: maybe extType_glClientWaitSync
public func glClientWaitSync(sync: GLsync, flags: GLbitfield, timeout: GLuint64)->GLenum
{
    let exfn_ = unwrap ext_glClientWaitSync
    return exfn_(sync, flags, timeout)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteSync = func(sync: GLsync)
internal var ext_glDeleteSync: maybe extType_glDeleteSync
public func glDeleteSync(sync: GLsync)
{
    let exfn_ = unwrap ext_glDeleteSync
    exfn_(sync)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElementsBaseVertex = func(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, basevertex: GLint)
internal var ext_glDrawElementsBaseVertex: maybe extType_glDrawElementsBaseVertex
public func glDrawElementsBaseVertex(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, basevertex: GLint)
{
    let exfn_ = unwrap ext_glDrawElementsBaseVertex
    exfn_(mode, count, type, indices, basevertex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElementsInstancedBaseVertex = func(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, instancecount: GLsizei, basevertex: GLint)
internal var ext_glDrawElementsInstancedBaseVertex: maybe extType_glDrawElementsInstancedBaseVertex
public func glDrawElementsInstancedBaseVertex(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, instancecount: GLsizei, basevertex: GLint)
{
    let exfn_ = unwrap ext_glDrawElementsInstancedBaseVertex
    exfn_(mode, count, type, indices, instancecount, basevertex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawRangeElementsBaseVertex = func(mode: GLenum, start: GLuint, end: GLuint, count: GLsizei, type: GLenum, indices: maybe *const void, basevertex: GLint)
internal var ext_glDrawRangeElementsBaseVertex: maybe extType_glDrawRangeElementsBaseVertex
public func glDrawRangeElementsBaseVertex(mode: GLenum, start: GLuint, end: GLuint, count: GLsizei, type: GLenum, indices: maybe *const void, basevertex: GLint)
{
    let exfn_ = unwrap ext_glDrawRangeElementsBaseVertex
    exfn_(mode, start, end, count, type, indices, basevertex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFenceSync = func(condition: GLenum, flags: GLbitfield)->GLsync
internal var ext_glFenceSync: maybe extType_glFenceSync
public func glFenceSync(condition: GLenum, flags: GLbitfield)->GLsync
{
    let exfn_ = unwrap ext_glFenceSync
    return exfn_(condition, flags)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferTexture = func(target: GLenum, attachment: GLenum, texture: GLuint, level: GLint)
internal var ext_glFramebufferTexture: maybe extType_glFramebufferTexture
public func glFramebufferTexture(target: GLenum, attachment: GLenum, texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glFramebufferTexture
    exfn_(target, attachment, texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBufferParameteri64v = func(target: GLenum, value: GLenum, data: maybe *GLint64)
internal var ext_glGetBufferParameteri64v: maybe extType_glGetBufferParameteri64v
public func glGetBufferParameteri64v(target: GLenum, value: GLenum, data: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetBufferParameteri64v
    exfn_(target, value, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetInteger64i_v = func(pname: GLenum, index: GLuint, data: maybe *GLint64)
internal var ext_glGetInteger64i_v: maybe extType_glGetInteger64i_v
public func glGetInteger64i_v(pname: GLenum, index: GLuint, data: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetInteger64i_v
    exfn_(pname, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetInteger64v = func(pname: GLenum, data: maybe *GLint64)
internal var ext_glGetInteger64v: maybe extType_glGetInteger64v
public func glGetInteger64v(pname: GLenum, data: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetInteger64v
    exfn_(pname, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultisamplefv = func(pname: GLenum, index: GLuint, val: maybe *GLfloat)
internal var ext_glGetMultisamplefv: maybe extType_glGetMultisamplefv
public func glGetMultisamplefv(pname: GLenum, index: GLuint, val: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMultisamplefv
    exfn_(pname, index, val)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetSynciv = func(sync: GLsync, pname: GLenum, count: GLsizei, length: maybe *GLsizei, values: maybe *GLint)
internal var ext_glGetSynciv: maybe extType_glGetSynciv
public func glGetSynciv(sync: GLsync, pname: GLenum, count: GLsizei, length: maybe *GLsizei, values: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetSynciv
    exfn_(sync, pname, count, length, values)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsSync = func(sync: GLsync)->GLboolean
internal var ext_glIsSync: maybe extType_glIsSync
public func glIsSync(sync: GLsync)->GLboolean
{
    let exfn_ = unwrap ext_glIsSync
    return exfn_(sync)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawElementsBaseVertex = func(mode: GLenum, count: maybe *const GLsizei, type: GLenum, indices: maybe *const maybe *const void, drawcount: GLsizei, basevertex: maybe *const GLint)
internal var ext_glMultiDrawElementsBaseVertex: maybe extType_glMultiDrawElementsBaseVertex
public func glMultiDrawElementsBaseVertex(mode: GLenum, count: maybe *const GLsizei, type: GLenum, indices: maybe *const maybe *const void, drawcount: GLsizei, basevertex: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiDrawElementsBaseVertex
    exfn_(mode, count, type, indices, drawcount, basevertex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProvokingVertex = func(mode: GLenum)
internal var ext_glProvokingVertex: maybe extType_glProvokingVertex
public func glProvokingVertex(mode: GLenum)
{
    let exfn_ = unwrap ext_glProvokingVertex
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSampleMaski = func(maskNumber: GLuint, mask: GLbitfield)
internal var ext_glSampleMaski: maybe extType_glSampleMaski
public func glSampleMaski(maskNumber: GLuint, mask: GLbitfield)
{
    let exfn_ = unwrap ext_glSampleMaski
    exfn_(maskNumber, mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexImage2DMultisample = func(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTexImage2DMultisample: maybe extType_glTexImage2DMultisample
public func glTexImage2DMultisample(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTexImage2DMultisample
    exfn_(target, samples, internalformat, width, height, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexImage3DMultisample = func(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTexImage3DMultisample: maybe extType_glTexImage3DMultisample
public func glTexImage3DMultisample(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTexImage3DMultisample
    exfn_(target, samples, internalformat, width, height, depth, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWaitSync = func(sync: GLsync, flags: GLbitfield, timeout: GLuint64)
internal var ext_glWaitSync: maybe extType_glWaitSync
public func glWaitSync(sync: GLsync, flags: GLbitfield, timeout: GLuint64)
{
    let exfn_ = unwrap ext_glWaitSync
    exfn_(sync, flags, timeout)
}
// swc-format on
// END GENERATED

const GL_CONTEXT_CORE_PROFILE_BIT                  = 0x00000001
const GL_CONTEXT_COMPATIBILITY_PROFILE_BIT         = 0x00000002
const GL_LINES_ADJACENCY                           = 0x000A
const GL_LINE_STRIP_ADJACENCY                      = 0x000B
const GL_TRIANGLES_ADJACENCY                       = 0x000C
const GL_TRIANGLE_STRIP_ADJACENCY                  = 0x000D
const GL_PROGRAM_POINT_SIZE                        = 0x8642
const GL_GEOMETRY_VERTICES_OUT                     = 0x8916
const GL_GEOMETRY_INPUT_TYPE                       = 0x8917
const GL_GEOMETRY_OUTPUT_TYPE                      = 0x8918
const GL_MAX_GEOMETRY_TEXTURE_IMAGE_UNITS          = 0x8C29
const GL_FRAMEBUFFER_ATTACHMENT_LAYERED            = 0x8DA7
const GL_FRAMEBUFFER_INCOMPLETE_LAYER_TARGETS      = 0x8DA8
const GL_GEOMETRY_SHADER                           = 0x8DD9
const GL_MAX_GEOMETRY_UNIFORM_COMPONENTS           = 0x8DDF
const GL_MAX_GEOMETRY_OUTPUT_VERTICES              = 0x8DE0
const GL_MAX_GEOMETRY_TOTAL_OUTPUT_COMPONENTS      = 0x8DE1
const GL_MAX_VERTEX_OUTPUT_COMPONENTS              = 0x9122
const GL_MAX_GEOMETRY_INPUT_COMPONENTS             = 0x9123
const GL_MAX_GEOMETRY_OUTPUT_COMPONENTS            = 0x9124
const GL_MAX_FRAGMENT_INPUT_COMPONENTS             = 0x9125
const GL_CONTEXT_PROFILE_MASK                      = 0x9126
const GL_DEPTH_CLAMP                               = 0x864F
const GL_QUADS_FOLLOW_PROVOKING_VERTEX_CONVENTION  = 0x8E4C
const GL_FIRST_VERTEX_CONVENTION                   = 0x8E4D
const GL_LAST_VERTEX_CONVENTION                    = 0x8E4E
const GL_PROVOKING_VERTEX                          = 0x8E4F
const GL_TEXTURE_CUBE_MAP_SEAMLESS                 = 0x884F
const GL_MAX_SERVER_WAIT_TIMEOUT                   = 0x9111
const GL_OBJECT_TYPE                               = 0x9112
const GL_SYNC_CONDITION                            = 0x9113
const GL_SYNC_STATUS                               = 0x9114
const GL_SYNC_FLAGS                                = 0x9115
const GL_SYNC_FENCE                                = 0x9116
const GL_SYNC_GPU_COMMANDS_COMPLETE                = 0x9117
const GL_UNSIGNALED                                = 0x9118
const GL_SIGNALED                                  = 0x9119
const GL_ALREADY_SIGNALED                          = 0x911A
const GL_TIMEOUT_EXPIRED                           = 0x911B
const GL_CONDITION_SATISFIED                       = 0x911C
const GL_WAIT_FAILED                               = 0x911D
const GL_TIMEOUT_IGNORED                           = 0xFFFFFFFFFFFFFFFF
const GL_SYNC_FLUSH_COMMANDS_BIT                   = 0x00000001
const GL_SAMPLE_POSITION                           = 0x8E50
const GL_SAMPLE_MASK                               = 0x8E51
const GL_SAMPLE_MASK_VALUE                         = 0x8E52
const GL_MAX_SAMPLE_MASK_WORDS                     = 0x8E59
const GL_TEXTURE_2D_MULTISAMPLE                    = 0x9100
const GL_PROXY_TEXTURE_2D_MULTISAMPLE              = 0x9101
const GL_TEXTURE_2D_MULTISAMPLE_ARRAY              = 0x9102
const GL_PROXY_TEXTURE_2D_MULTISAMPLE_ARRAY        = 0x9103
const GL_TEXTURE_BINDING_2D_MULTISAMPLE            = 0x9104
const GL_TEXTURE_BINDING_2D_MULTISAMPLE_ARRAY      = 0x9105
const GL_TEXTURE_SAMPLES                           = 0x9106
const GL_TEXTURE_FIXED_SAMPLE_LOCATIONS            = 0x9107
const GL_SAMPLER_2D_MULTISAMPLE                    = 0x9108
const GL_INT_SAMPLER_2D_MULTISAMPLE                = 0x9109
const GL_UNSIGNED_INT_SAMPLER_2D_MULTISAMPLE       = 0x910A
const GL_SAMPLER_2D_MULTISAMPLE_ARRAY              = 0x910B
const GL_INT_SAMPLER_2D_MULTISAMPLE_ARRAY          = 0x910C
const GL_UNSIGNED_INT_SAMPLER_2D_MULTISAMPLE_ARRAY = 0x910D
const GL_MAX_COLOR_TEXTURE_SAMPLES                 = 0x910E
const GL_MAX_DEPTH_TEXTURE_SAMPLES                 = 0x910F
const GL_MAX_INTEGER_SAMPLES                       = 0x9110
