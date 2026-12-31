#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Core

// A mistake in a function of a library stops at the call of the program that led there.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", """

        #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
        {
        func strlen(text: *const u8)->u64
        }

        #main
        {
        Swag.print(strlen(cast(*const u8, 4096_u64)), "\\n")
        }

        """)
    let actual = work.run("run -f a.swg -s")
    Swag.require(Utf8.startsWith(cast([..] const u8, actual), "a.swg:9:18-19: error[safety_err_runtime]: value is null"), actual.toString())
}
