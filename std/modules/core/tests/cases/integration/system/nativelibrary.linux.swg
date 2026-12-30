#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

#[Swag.CallingConvention(.C)]
alias UnaryDouble = func(f64)->f64

#[Swag.TestTag("integration.native")]
#test
{
    var library = expect NativeLibrary.load("libm.so.6")
    Swag.require(library.isOpen())
    let address = library.symbol("cos_suffix"[until 3])
    Swag.require(address != null)
    var cosine: UnaryDouble
    #[Swag.Trusted("The address is the one of cos in libm, which has this signature")]
    {
        cosine = cast(UnaryDouble, address)
    }

    let result = cosine(0)
    Swag.require(result == 1)
    Swag.require((unwrap library.load!{UnaryDouble}("cos"))(0) == 1)
    Swag.require(library.symbol("") == null)
    Swag.require(library.symbol("swag_missing_native_library_symbol") == null)
    Swag.require(library.load!{UnaryDouble}("swag_missing_native_library_symbol") == null)
    Swag.require(library.load!{UnaryDouble}("cos\0ignored") == null)

    library.close()
    Swag.require(not library.isOpen())
    Swag.require(library.symbol("cos") == null)
    Swag.require(library.load!{UnaryDouble}("cos") == null)
    library.close()
}

#[Swag.TestTag("integration.native")]
#test
{
    for path in ["", "/swag_missing_native_library.so"]
    {
        requireError(try NativeLibrary.load(path), Swag.SystemError)
    }
}
