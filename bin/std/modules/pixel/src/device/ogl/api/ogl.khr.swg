#global public
#global namespace Ogl

using Swag

/* ----------------------------- GL_KHR_debug ------------------------------ */

#[Swag.CallingConvention(.C)]
alias GLDEBUGPROC = func(GLenum, GLenum, GLuint, GLenum, GLsizei, maybe *const GLchar, maybe *const void)

const GL_CONTEXT_FLAG_DEBUG_BIT           = 0x00000002
const GL_DEBUG_OUTPUT_SYNCHRONOUS         = 0x8242
const GL_DEBUG_NEXT_LOGGED_MESSAGE_LENGTH = 0x8243
const GL_DEBUG_CALLBACK_FUNCTION          = 0x8244
const GL_DEBUG_CALLBACK_USER_PARAM        = 0x8245
const GL_DEBUG_SOURCE_API                 = 0x8246
const GL_DEBUG_SOURCE_WINDOW_SYSTEM       = 0x8247
const GL_DEBUG_SOURCE_SHADER_COMPILER     = 0x8248
const GL_DEBUG_SOURCE_THIRD_PARTY         = 0x8249
const GL_DEBUG_SOURCE_APPLICATION         = 0x824A
const GL_DEBUG_SOURCE_OTHER               = 0x824B
const GL_DEBUG_TYPE_ERROR                 = 0x824C
const GL_DEBUG_TYPE_DEPRECATED_BEHAVIOR   = 0x824D
const GL_DEBUG_TYPE_UNDEFINED_BEHAVIOR    = 0x824E
const GL_DEBUG_TYPE_PORTABILITY           = 0x824F
const GL_DEBUG_TYPE_PERFORMANCE           = 0x8250
const GL_DEBUG_TYPE_OTHER                 = 0x8251
const GL_DEBUG_TYPE_MARKER                = 0x8268
const GL_DEBUG_TYPE_PUSH_GROUP            = 0x8269
const GL_DEBUG_TYPE_POP_GROUP             = 0x826A
const GL_DEBUG_SEVERITY_NOTIFICATION      = 0x826B
const GL_MAX_DEBUG_GROUP_STACK_DEPTH      = 0x826C
const GL_DEBUG_GROUP_STACK_DEPTH          = 0x826D
const GL_BUFFER                           = 0x82E0
const GL_SHADER                           = 0x82E1
const GL_PROGRAM                          = 0x82E2
const GL_QUERY                            = 0x82E3
const GL_PROGRAM_PIPELINE                 = 0x82E4
const GL_SAMPLER                          = 0x82E6
const GL_DISPLAY_LIST                     = 0x82E7
const GL_MAX_LABEL_LENGTH                 = 0x82E8
const GL_MAX_DEBUG_MESSAGE_LENGTH         = 0x9143
const GL_MAX_DEBUG_LOGGED_MESSAGES        = 0x9144
const GL_DEBUG_LOGGED_MESSAGES            = 0x9145
const GL_DEBUG_SEVERITY_HIGH              = 0x9146
const GL_DEBUG_SEVERITY_MEDIUM            = 0x9147
const GL_DEBUG_SEVERITY_LOW               = 0x9148
const GL_DEBUG_OUTPUT                     = 0x92E0
const GL_KHR_debug                        = 1

// BEGIN GENERATED ogl.khr.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glDebugMessageCallback = func(callback: GLDEBUGPROC, userParam: maybe *const void)
internal var ext_glDebugMessageCallback: maybe extType_glDebugMessageCallback
public func glDebugMessageCallback(callback: GLDEBUGPROC, userParam: maybe *const void)
{
    let exfn_ = unwrap ext_glDebugMessageCallback
    exfn_(callback, userParam)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDebugMessageControl = func(source: GLenum, type: GLenum, severity: GLenum, count: GLsizei, ids: maybe *const GLuint, enabled: GLboolean)
internal var ext_glDebugMessageControl: maybe extType_glDebugMessageControl
public func glDebugMessageControl(source: GLenum, type: GLenum, severity: GLenum, count: GLsizei, ids: maybe *const GLuint, enabled: GLboolean)
{
    let exfn_ = unwrap ext_glDebugMessageControl
    exfn_(source, type, severity, count, ids, enabled)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDebugMessageInsert = func(source: GLenum, type: GLenum, id: GLuint, severity: GLenum, length: GLsizei, buf: maybe *const GLchar)
internal var ext_glDebugMessageInsert: maybe extType_glDebugMessageInsert
public func glDebugMessageInsert(source: GLenum, type: GLenum, id: GLuint, severity: GLenum, length: GLsizei, buf: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glDebugMessageInsert
    exfn_(source, type, id, severity, length, buf)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetDebugMessageLog = func(count: GLuint, bufSize: GLsizei, sources: maybe *GLenum, types: maybe *GLenum, ids: maybe *GLuint, severities: maybe *GLenum, lengths: maybe *GLsizei, messageLog: maybe *GLchar)->GLuint
internal var ext_glGetDebugMessageLog: maybe extType_glGetDebugMessageLog
public func glGetDebugMessageLog(count: GLuint, bufSize: GLsizei, sources: maybe *GLenum, types: maybe *GLenum, ids: maybe *GLuint, severities: maybe *GLenum, lengths: maybe *GLsizei, messageLog: maybe *GLchar)->GLuint
{
    let exfn_ = unwrap ext_glGetDebugMessageLog
    return exfn_(count, bufSize, sources, types, ids, severities, lengths, messageLog)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetObjectLabel = func(identifier: GLenum, name: GLuint, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
internal var ext_glGetObjectLabel: maybe extType_glGetObjectLabel
public func glGetObjectLabel(identifier: GLenum, name: GLuint, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetObjectLabel
    exfn_(identifier, name, bufSize, length, label)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetObjectPtrLabel = func(ptr: maybe *const void, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
internal var ext_glGetObjectPtrLabel: maybe extType_glGetObjectPtrLabel
public func glGetObjectPtrLabel(ptr: maybe *const void, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetObjectPtrLabel
    exfn_(ptr, bufSize, length, label)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glObjectLabel = func(identifier: GLenum, name: GLuint, length: GLsizei, label: maybe *const GLchar)
internal var ext_glObjectLabel: maybe extType_glObjectLabel
public func glObjectLabel(identifier: GLenum, name: GLuint, length: GLsizei, label: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glObjectLabel
    exfn_(identifier, name, length, label)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glObjectPtrLabel = func(ptr: maybe *void, length: GLsizei, label: maybe *const GLchar)
internal var ext_glObjectPtrLabel: maybe extType_glObjectPtrLabel
public func glObjectPtrLabel(ptr: maybe *void, length: GLsizei, label: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glObjectPtrLabel
    exfn_(ptr, length, label)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopDebugGroup = func()
internal var ext_glPopDebugGroup: maybe extType_glPopDebugGroup
public func glPopDebugGroup()
{
    let exfn_ = unwrap ext_glPopDebugGroup
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushDebugGroup = func(source: GLenum, id: GLuint, length: GLsizei, message: maybe *const GLchar)
internal var ext_glPushDebugGroup: maybe extType_glPushDebugGroup
public func glPushDebugGroup(source: GLenum, id: GLuint, length: GLsizei, message: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glPushDebugGroup
    exfn_(source, id, length, message)
}
// swc-format on
// END GENERATED

/* -------------------- GL_KHR_blend_equation_advanced --------------------- */

const GL_KHR_blend_equation_advanced = 1
const GL_MULTIPLY_KHR       = 0x9294
const GL_SCREEN_KHR         = 0x9295
const GL_OVERLAY_KHR        = 0x9296
const GL_DARKEN_KHR         = 0x9297
const GL_LIGHTEN_KHR        = 0x9298
const GL_COLORDODGE_KHR     = 0x9299
const GL_COLORBURN_KHR      = 0x929A
const GL_HARDLIGHT_KHR      = 0x929B
const GL_SOFTLIGHT_KHR      = 0x929C
const GL_DIFFERENCE_KHR     = 0x929E
const GL_EXCLUSION_KHR      = 0x92A0
const GL_HSL_HUE_KHR        = 0x92AD
const GL_HSL_SATURATION_KHR = 0x92AE
const GL_HSL_COLOR_KHR      = 0x92AF
const GL_HSL_LUMINOSITY_KHR = 0x92B0

// BEGIN GENERATED ogl.khr.swg 1
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBlendBarrierKHR = func()
internal var ext_glBlendBarrierKHR: maybe extType_glBlendBarrierKHR
public func glBlendBarrierKHR()
{
    let exfn_ = unwrap ext_glBlendBarrierKHR
    exfn_()
}
// swc-format on
// END GENERATED

/* ---------------- GL_KHR_blend_equation_advanced_coherent ---------------- */

const GL_KHR_blend_equation_advanced_coherent = 1
const GL_BLEND_ADVANCED_COHERENT_KHR = 0x9285

/* --------------------- GL_KHR_context_flush_control ---------------------- */

const GL_KHR_context_flush_control = 1

/* ---------------------------- GL_KHR_no_error ---------------------------- */

const GL_KHR_no_error = 1
const GL_CONTEXT_FLAG_NO_ERROR_BIT_KHR = 0x00000008

/* -------------------- GL_KHR_parallel_shader_compile --------------------- */

const GL_KHR_parallel_shader_compile     = 1
const GL_MAX_SHADER_COMPILER_THREADS_KHR = 0x91B0
const GL_COMPLETION_STATUS_KHR           = 0x91B1

// BEGIN GENERATED ogl.khr.swg 2
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glMaxShaderCompilerThreadsKHR = func(count: GLuint)
internal var ext_glMaxShaderCompilerThreadsKHR: maybe extType_glMaxShaderCompilerThreadsKHR
public func glMaxShaderCompilerThreadsKHR(count: GLuint)
{
    let exfn_ = unwrap ext_glMaxShaderCompilerThreadsKHR
    exfn_(count)
}
// swc-format on
// END GENERATED

/* ----------------- GL_KHR_robust_buffer_access_behavior ------------------ */

const GL_KHR_robust_buffer_access_behavior = 1

/* --------------------------- GL_KHR_robustness --------------------------- */

const GL_KHR_robustness        = 1
const GL_CONTEXT_ROBUST_ACCESS = 0x90F3

/* ------------------------ GL_KHR_shader_subgroup ------------------------- */

const GL_KHR_shader_subgroup                       = 1
const GL_SUBGROUP_SIZE_KHR                         = 0x9532
const GL_SUBGROUP_SUPPORTED_STAGES_KHR             = 0x9533
const GL_SUBGROUP_SUPPORTED_FEATURES_KHR           = 0x9534
const GL_SUBGROUP_QUAD_ALL_STAGES_KHR              = 0x9535
const GL_SUBGROUP_FEATURE_BASIC_BIT_KHR            = 0x00000001
const GL_SUBGROUP_FEATURE_VOTE_BIT_KHR             = 0x00000002
const GL_SUBGROUP_FEATURE_ARITHMETIC_BIT_KHR       = 0x00000004
const GL_SUBGROUP_FEATURE_BALLOT_BIT_KHR           = 0x00000008
const GL_SUBGROUP_FEATURE_SHUFFLE_BIT_KHR          = 0x00000010
const GL_SUBGROUP_FEATURE_SHUFFLE_RELATIVE_BIT_KHR = 0x00000020
const GL_SUBGROUP_FEATURE_CLUSTERED_BIT_KHR        = 0x00000040
const GL_SUBGROUP_FEATURE_QUAD_BIT_KHR             = 0x00000080

/* ------------------ GL_KHR_texture_compression_astc_hdr ------------------ */

const GL_KHR_texture_compression_astc_hdr       = 1
const GL_COMPRESSED_RGBA_ASTC_4x4_KHR           = 0x93B0
const GL_COMPRESSED_RGBA_ASTC_5x4_KHR           = 0x93B1
const GL_COMPRESSED_RGBA_ASTC_5x5_KHR           = 0x93B2
const GL_COMPRESSED_RGBA_ASTC_6x5_KHR           = 0x93B3
const GL_COMPRESSED_RGBA_ASTC_6x6_KHR           = 0x93B4
const GL_COMPRESSED_RGBA_ASTC_8x5_KHR           = 0x93B5
const GL_COMPRESSED_RGBA_ASTC_8x6_KHR           = 0x93B6
const GL_COMPRESSED_RGBA_ASTC_8x8_KHR           = 0x93B7
const GL_COMPRESSED_RGBA_ASTC_10x5_KHR          = 0x93B8
const GL_COMPRESSED_RGBA_ASTC_10x6_KHR          = 0x93B9
const GL_COMPRESSED_RGBA_ASTC_10x8_KHR          = 0x93BA
const GL_COMPRESSED_RGBA_ASTC_10x10_KHR         = 0x93BB
const GL_COMPRESSED_RGBA_ASTC_12x10_KHR         = 0x93BC
const GL_COMPRESSED_RGBA_ASTC_12x12_KHR         = 0x93BD
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_4x4_KHR   = 0x93D0
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x4_KHR   = 0x93D1
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_5x5_KHR   = 0x93D2
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x5_KHR   = 0x93D3
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_6x6_KHR   = 0x93D4
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x5_KHR   = 0x93D5
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x6_KHR   = 0x93D6
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_8x8_KHR   = 0x93D7
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x5_KHR  = 0x93D8
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x6_KHR  = 0x93D9
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x8_KHR  = 0x93DA
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_10x10_KHR = 0x93DB
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x10_KHR = 0x93DC
const GL_COMPRESSED_SRGB8_ALPHA8_ASTC_12x12_KHR = 0x93DD

/* ------------------ GL_KHR_texture_compression_astc_ldr ------------------ */

const GL_KHR_texture_compression_astc_ldr = 1

/* --------------- GL_KHR_texture_compression_astc_sliced_3d --------------- */

const GL_KHR_texture_compression_astc_sliced_3d = 1
