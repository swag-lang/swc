#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const G_KEY_FILE_KEEP_COMMENTS     = 1_s32
const G_KEY_FILE_KEEP_TRANSLATIONS = 2_s32

#[Swag.CallingConvention(.C)]
alias g_key_file_new_fn            = func()->*void

#[Swag.CallingConvention(.C)]
alias g_key_file_unref_fn          = func(*void)

#[Swag.CallingConvention(.C)]
alias g_key_file_load_from_file_fn = func(*void, [*] const u8, s32, maybe *maybe *void)->s32

#[Swag.CallingConvention(.C)]
alias g_key_file_has_key_fn        = func(*void, [*] const u8, [*] const u8, maybe *maybe *void)->s32

#[Swag.CallingConvention(.C)]
alias g_key_file_set_string_fn     = func(*void, [*] const u8, [*] const u8, [*] const u8)

#[Swag.CallingConvention(.C)]
alias g_key_file_to_data_fn        = func(*void, maybe *u64, maybe *maybe *void)->maybe [*] u8

#[Swag.CallingConvention(.C)]
alias g_file_set_contents_fn       = func([*] const u8, [*] const u8, s64, maybe *maybe *void)->s32

#[Swag.CallingConvention(.C)]
alias g_markup_escape_text_fn      = func([*] const u8, s64)->maybe [*] u8

#[Swag.CallingConvention(.C)]
alias g_free_fn                    = func(maybe *void)
