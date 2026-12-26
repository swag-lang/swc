#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Creates a desktop application object from a desktop-entry filename.
//
// Object and allocated-string ownership follows GLib. See https://docs.gtk.org/gio/
// and https://docs.gtk.org/glib/; callers load the optional library explicitly.
#[Swag.CallingConvention(.C)]
alias g_desktop_app_info_new_from_filename_fn = func([*] const u8)->maybe *void

#[Swag.CallingConvention(.C)]
alias g_app_info_add_supports_type_fn         = func(*void, [*] const u8, maybe *maybe *void)->s32

#[Swag.CallingConvention(.C)]
alias g_app_info_set_as_default_for_type_fn   = func(*void, [*] const u8, maybe *maybe *void)->s32

#[Swag.CallingConvention(.C)]
alias g_content_type_guess_fn                 = func(maybe [*] const u8, maybe [*] const u8, u64, maybe *s32)->maybe [*] u8

#[Swag.CallingConvention(.C)]
alias g_object_unref_fn                       = func(*void)
