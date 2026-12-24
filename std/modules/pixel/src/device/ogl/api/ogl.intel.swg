#global public
#global namespace Ogl

using Swag

/* ----------------------- GL_INTEL_blackhole_render ----------------------- */

const GL_INTEL_blackhole_render = 1
const GL_BLACKHOLE_RENDER_INTEL = 0x83FC

/* ------------------ GL_INTEL_conservative_rasterization ------------------ */

const GL_INTEL_conservative_rasterization = 1
const GL_CONSERVATIVE_RASTERIZATION_INTEL = 0x83FE

/* ----------------------- GL_INTEL_framebuffer_CMAA ----------------------- */

const GL_INTEL_framebuffer_CMAA = 1

// BEGIN GENERATED ogl.intel.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glApplyFramebufferAttachmentCMAAINTEL = func()
internal var ext_glApplyFramebufferAttachmentCMAAINTEL: maybe extType_glApplyFramebufferAttachmentCMAAINTEL
public func glApplyFramebufferAttachmentCMAAINTEL()
{
    let exfn_ = unwrap ext_glApplyFramebufferAttachmentCMAAINTEL
    exfn_()
}
// swc-format on
// END GENERATED

/* ---------------------- GL_INTEL_performance_query ----------------------- */

const GL_INTEL_performance_query                 = 1
const GL_PERFQUERY_SINGLE_CONTEXT_INTEL          = 0x00000000
const GL_PERFQUERY_GLOBAL_CONTEXT_INTEL          = 0x00000001
const GL_PERFQUERY_WAIT_INTEL                    = 0x83FB
const GL_PERFQUERY_FLUSH_INTEL                   = 0x83FA
const GL_PERFQUERY_DONOT_FLUSH_INTEL             = 0x83F9
const GL_PERFQUERY_COUNTER_EVENT_INTEL           = 0x94F0
const GL_PERFQUERY_COUNTER_DURATION_NORM_INTEL   = 0x94F1
const GL_PERFQUERY_COUNTER_DURATION_RAW_INTEL    = 0x94F2
const GL_PERFQUERY_COUNTER_THROUGHPUT_INTEL      = 0x94F3
const GL_PERFQUERY_COUNTER_RAW_INTEL             = 0x94F4
const GL_PERFQUERY_COUNTER_TIMESTAMP_INTEL       = 0x94F5
const GL_PERFQUERY_COUNTER_DATA_UINT32_INTEL     = 0x94F8
const GL_PERFQUERY_COUNTER_DATA_UINT64_INTEL     = 0x94F9
const GL_PERFQUERY_COUNTER_DATA_FLOAT_INTEL      = 0x94FA
const GL_PERFQUERY_COUNTER_DATA_DOUBLE_INTEL     = 0x94FB
const GL_PERFQUERY_COUNTER_DATA_BOOL32_INTEL     = 0x94FC
const GL_PERFQUERY_QUERY_NAME_LENGTH_MAX_INTEL   = 0x94FD
const GL_PERFQUERY_COUNTER_NAME_LENGTH_MAX_INTEL = 0x94FE
const GL_PERFQUERY_COUNTER_DESC_LENGTH_MAX_INTEL = 0x94FF
const GL_PERFQUERY_GPA_EXTENDED_COUNTERS_INTEL   = 0x9500

// BEGIN GENERATED ogl.intel.swg 1
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginPerfQueryINTEL = func(queryHandle: GLuint)
internal var ext_glBeginPerfQueryINTEL: maybe extType_glBeginPerfQueryINTEL
public func glBeginPerfQueryINTEL(queryHandle: GLuint)
{
    let exfn_ = unwrap ext_glBeginPerfQueryINTEL
    exfn_(queryHandle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreatePerfQueryINTEL = func(queryId: GLuint, queryHandle: maybe *GLuint)
internal var ext_glCreatePerfQueryINTEL: maybe extType_glCreatePerfQueryINTEL
public func glCreatePerfQueryINTEL(queryId: GLuint, queryHandle: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreatePerfQueryINTEL
    exfn_(queryId, queryHandle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeletePerfQueryINTEL = func(queryHandle: GLuint)
internal var ext_glDeletePerfQueryINTEL: maybe extType_glDeletePerfQueryINTEL
public func glDeletePerfQueryINTEL(queryHandle: GLuint)
{
    let exfn_ = unwrap ext_glDeletePerfQueryINTEL
    exfn_(queryHandle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndPerfQueryINTEL = func(queryHandle: GLuint)
internal var ext_glEndPerfQueryINTEL: maybe extType_glEndPerfQueryINTEL
public func glEndPerfQueryINTEL(queryHandle: GLuint)
{
    let exfn_ = unwrap ext_glEndPerfQueryINTEL
    exfn_(queryHandle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFirstPerfQueryIdINTEL = func(queryId: maybe *GLuint)
internal var ext_glGetFirstPerfQueryIdINTEL: maybe extType_glGetFirstPerfQueryIdINTEL
public func glGetFirstPerfQueryIdINTEL(queryId: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetFirstPerfQueryIdINTEL
    exfn_(queryId)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNextPerfQueryIdINTEL = func(queryId: GLuint, nextQueryId: maybe *GLuint)
internal var ext_glGetNextPerfQueryIdINTEL: maybe extType_glGetNextPerfQueryIdINTEL
public func glGetNextPerfQueryIdINTEL(queryId: GLuint, nextQueryId: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetNextPerfQueryIdINTEL
    exfn_(queryId, nextQueryId)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfCounterInfoINTEL = func(queryId: GLuint, counterId: GLuint, counterNameLength: GLuint, counterName: maybe *GLchar, counterDescLength: GLuint, counterDesc: maybe *GLchar, counterOffset: maybe *GLuint, counterDataSize: maybe *GLuint, counterTypeEnum: maybe *GLuint, counterDataTypeEnum: maybe *GLuint, rawCounterMaxValue: maybe *GLuint64)
internal var ext_glGetPerfCounterInfoINTEL: maybe extType_glGetPerfCounterInfoINTEL
public func glGetPerfCounterInfoINTEL(queryId: GLuint, counterId: GLuint, counterNameLength: GLuint, counterName: maybe *GLchar, counterDescLength: GLuint, counterDesc: maybe *GLchar, counterOffset: maybe *GLuint, counterDataSize: maybe *GLuint, counterTypeEnum: maybe *GLuint, counterDataTypeEnum: maybe *GLuint, rawCounterMaxValue: maybe *GLuint64)
{
    let exfn_ = unwrap ext_glGetPerfCounterInfoINTEL
    exfn_(queryId, counterId, counterNameLength, counterName, counterDescLength, counterDesc, counterOffset, counterDataSize, counterTypeEnum, counterDataTypeEnum, rawCounterMaxValue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfQueryDataINTEL = func(queryHandle: GLuint, flags: GLuint, dataSize: GLsizei, data: maybe *void, bytesWritten: maybe *GLuint)
internal var ext_glGetPerfQueryDataINTEL: maybe extType_glGetPerfQueryDataINTEL
public func glGetPerfQueryDataINTEL(queryHandle: GLuint, flags: GLuint, dataSize: GLsizei, data: maybe *void, bytesWritten: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPerfQueryDataINTEL
    exfn_(queryHandle, flags, dataSize, data, bytesWritten)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfQueryIdByNameINTEL = func(queryName: maybe *GLchar, queryId: maybe *GLuint)
internal var ext_glGetPerfQueryIdByNameINTEL: maybe extType_glGetPerfQueryIdByNameINTEL
public func glGetPerfQueryIdByNameINTEL(queryName: maybe *GLchar, queryId: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPerfQueryIdByNameINTEL
    exfn_(queryName, queryId)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfQueryInfoINTEL = func(queryId: GLuint, queryNameLength: GLuint, queryName: maybe *GLchar, dataSize: maybe *GLuint, noCounters: maybe *GLuint, noInstances: maybe *GLuint, capsMask: maybe *GLuint)
internal var ext_glGetPerfQueryInfoINTEL: maybe extType_glGetPerfQueryInfoINTEL
public func glGetPerfQueryInfoINTEL(queryId: GLuint, queryNameLength: GLuint, queryName: maybe *GLchar, dataSize: maybe *GLuint, noCounters: maybe *GLuint, noInstances: maybe *GLuint, capsMask: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPerfQueryInfoINTEL
    exfn_(queryId, queryNameLength, queryName, dataSize, noCounters, noInstances, capsMask)
}
// swc-format on
// END GENERATED
