#global #[Swag.StrictSafety]

#import("gui", location: "swag@std")
#import("gpu", location: "swag@std")
#import("audio", location: "swag@std")
#import("truetype", location: "swag@std")
#import("video", location: "swag@std")
#import("net", location: "swag@std")
#import("prism", location: "swag@std")

#static if #os == Swag.TargetOs.Windows
{
    #import("win32", location: "swag@std")
}

#run
{
    with let cfg = unwrap Swag.compiler().getBuildCfg()
    {
        .moduleVersion  = #swcversion
        .moduleRevision = #swcrevision
        .moduleBuildNum = #swcbuildnum
        .backendKind    = .Executable
        .backendSubKind = .Default

        .name              = "swagscope"
        .resAppName        = "Swag Scope"
        .resAppDescription = "Fast universal file viewer"
        .resAppIcoFileName = "datas/appicon.ico"
        .ignoreInWorkspace = false

        // A shipped application is launched from its own directory, so the link places the
        // shared libraries it needs beside it.
        .publishDependencies = true
    }
}
