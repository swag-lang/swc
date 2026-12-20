#global public
#global namespace Ogl

using Swag

/* ---------------- GL_AMD_framebuffer_multisample_advanced ---------------- */

const GL_AMD_framebuffer_multisample_advanced      = 1
const GL_RENDERBUFFER_STORAGE_SAMPLES_AMD          = 0x91B2
const GL_MAX_COLOR_FRAMEBUFFER_SAMPLES_AMD         = 0x91B3
const GL_MAX_COLOR_FRAMEBUFFER_STORAGE_SAMPLES_AMD = 0x91B4
const GL_MAX_DEPTH_STENCIL_FRAMEBUFFER_SAMPLES_AMD = 0x91B5
const GL_NUM_SUPPORTED_MULTISAMPLE_MODES_AMD       = 0x91B6
const GL_SUPPORTED_MULTISAMPLE_MODES_AMD           = 0x91B7

// BEGIN GENERATED ogl.amd.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorageMultisampleAdvancedAMD = func(renderbuffer: GLuint, samples: GLsizei, storageSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorageMultisampleAdvancedAMD: maybe extType_glNamedRenderbufferStorageMultisampleAdvancedAMD
public func glNamedRenderbufferStorageMultisampleAdvancedAMD(renderbuffer: GLuint, samples: GLsizei, storageSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorageMultisampleAdvancedAMD
    exfn_(renderbuffer, samples, storageSamples, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glRenderbufferStorageMultisampleAdvancedAMD = func(target: GLenum, samples: GLsizei, storageSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glRenderbufferStorageMultisampleAdvancedAMD: maybe extType_glRenderbufferStorageMultisampleAdvancedAMD
public func glRenderbufferStorageMultisampleAdvancedAMD(target: GLenum, samples: GLsizei, storageSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glRenderbufferStorageMultisampleAdvancedAMD
    exfn_(target, samples, storageSamples, internalformat, width, height)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_AMD_performance_monitor ----------------------- */

const GL_AMD_performance_monitor      = 1
const GL_COUNTER_TYPE_AMD             = 0x8BC0
const GL_COUNTER_RANGE_AMD            = 0x8BC1
const GL_UNSIGNED_INT64_AMD           = 0x8BC2
const GL_PERCENTAGE_AMD               = 0x8BC3
const GL_PERFMON_RESULT_AVAILABLE_AMD = 0x8BC4
const GL_PERFMON_RESULT_SIZE_AMD      = 0x8BC5
const GL_PERFMON_RESULT_AMD           = 0x8BC6

// BEGIN GENERATED ogl.amd.swg 1
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginPerfMonitorAMD = func(monitor: GLuint)
internal var ext_glBeginPerfMonitorAMD: maybe extType_glBeginPerfMonitorAMD
public func glBeginPerfMonitorAMD(monitor: GLuint)
{
    let exfn_ = unwrap ext_glBeginPerfMonitorAMD
    exfn_(monitor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeletePerfMonitorsAMD = func(n: GLsizei, monitors: maybe *GLuint)
internal var ext_glDeletePerfMonitorsAMD: maybe extType_glDeletePerfMonitorsAMD
public func glDeletePerfMonitorsAMD(n: GLsizei, monitors: maybe *GLuint)
{
    let exfn_ = unwrap ext_glDeletePerfMonitorsAMD
    exfn_(n, monitors)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndPerfMonitorAMD = func(monitor: GLuint)
internal var ext_glEndPerfMonitorAMD: maybe extType_glEndPerfMonitorAMD
public func glEndPerfMonitorAMD(monitor: GLuint)
{
    let exfn_ = unwrap ext_glEndPerfMonitorAMD
    exfn_(monitor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenPerfMonitorsAMD = func(n: GLsizei, monitors: maybe *GLuint)
internal var ext_glGenPerfMonitorsAMD: maybe extType_glGenPerfMonitorsAMD
public func glGenPerfMonitorsAMD(n: GLsizei, monitors: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenPerfMonitorsAMD
    exfn_(n, monitors)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorCounterDataAMD = func(monitor: GLuint, pname: GLenum, dataSize: GLsizei, data: maybe *GLuint, bytesWritten: maybe *GLint)
internal var ext_glGetPerfMonitorCounterDataAMD: maybe extType_glGetPerfMonitorCounterDataAMD
public func glGetPerfMonitorCounterDataAMD(monitor: GLuint, pname: GLenum, dataSize: GLsizei, data: maybe *GLuint, bytesWritten: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetPerfMonitorCounterDataAMD
    exfn_(monitor, pname, dataSize, data, bytesWritten)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorCounterInfoAMD = func(group: GLuint, counter: GLuint, pname: GLenum, data: maybe *void)
internal var ext_glGetPerfMonitorCounterInfoAMD: maybe extType_glGetPerfMonitorCounterInfoAMD
public func glGetPerfMonitorCounterInfoAMD(group: GLuint, counter: GLuint, pname: GLenum, data: maybe *void)
{
    let exfn_ = unwrap ext_glGetPerfMonitorCounterInfoAMD
    exfn_(group, counter, pname, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorCounterStringAMD = func(group: GLuint, counter: GLuint, bufSize: GLsizei, length: maybe *GLsizei, counterString: maybe *GLchar)
internal var ext_glGetPerfMonitorCounterStringAMD: maybe extType_glGetPerfMonitorCounterStringAMD
public func glGetPerfMonitorCounterStringAMD(group: GLuint, counter: GLuint, bufSize: GLsizei, length: maybe *GLsizei, counterString: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetPerfMonitorCounterStringAMD
    exfn_(group, counter, bufSize, length, counterString)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorCountersAMD = func(group: GLuint, numCounters: maybe *GLint, maxActiveCounters: maybe *GLint, counterSize: GLsizei, counters: maybe *GLuint)
internal var ext_glGetPerfMonitorCountersAMD: maybe extType_glGetPerfMonitorCountersAMD
public func glGetPerfMonitorCountersAMD(group: GLuint, numCounters: maybe *GLint, maxActiveCounters: maybe *GLint, counterSize: GLsizei, counters: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPerfMonitorCountersAMD
    exfn_(group, numCounters, maxActiveCounters, counterSize, counters)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorGroupStringAMD = func(group: GLuint, bufSize: GLsizei, length: maybe *GLsizei, groupString: maybe *GLchar)
internal var ext_glGetPerfMonitorGroupStringAMD: maybe extType_glGetPerfMonitorGroupStringAMD
public func glGetPerfMonitorGroupStringAMD(group: GLuint, bufSize: GLsizei, length: maybe *GLsizei, groupString: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetPerfMonitorGroupStringAMD
    exfn_(group, bufSize, length, groupString)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPerfMonitorGroupsAMD = func(numGroups: maybe *GLint, groupsSize: GLsizei, groups: maybe *GLuint)
internal var ext_glGetPerfMonitorGroupsAMD: maybe extType_glGetPerfMonitorGroupsAMD
public func glGetPerfMonitorGroupsAMD(numGroups: maybe *GLint, groupsSize: GLsizei, groups: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetPerfMonitorGroupsAMD
    exfn_(numGroups, groupsSize, groups)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSelectPerfMonitorCountersAMD = func(monitor: GLuint, enable: GLboolean, group: GLuint, numCounters: GLint, counterList: maybe *GLuint)
internal var ext_glSelectPerfMonitorCountersAMD: maybe extType_glSelectPerfMonitorCountersAMD
public func glSelectPerfMonitorCountersAMD(monitor: GLuint, enable: GLboolean, group: GLuint, numCounters: GLint, counterList: maybe *GLuint)
{
    let exfn_ = unwrap ext_glSelectPerfMonitorCountersAMD
    exfn_(monitor, enable, group, numCounters, counterList)
}
// swc-format on
// END GENERATED
