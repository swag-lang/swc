#global #[Swag.StrictSafety]

using Core

// What each command of Swag Vault is for, in the language of the application.
//
// The lens shows it under the command line of a command, and MCP lists it as the description of
// the command. [[Gui.Lens.View.addHelp]] registers this function with the lens; a test of the
// application checks that every command of its window has one.
func commandHelp(id: string)->string
{
    switch id
    {
    case "vault.new":              return appStrings().help_New
    case "vault.options":          return appStrings().help_Options
    case "vault.idleTimeout":      return appStrings().help_IdleTimeout
    case "vault.showWindow":       return appStrings().help_ShowWindow
    case "vault.unmountAll":       return appStrings().help_UnmountAll
    case "vault.quit":             return appStrings().help_Quit
    case "vault.resident":         return appStrings().ui_ResidentHelp
    case "vault.sessionStartup":   return appStrings().ui_SessionStartupHelp
    case "vault.privacyMode":      return appStrings().ui_PrivacyModeHelp
    case "vault.unmountOnLock":    return appStrings().ui_UnmountOnLockHelp
    case "vault.unmountOnSuspend": return appStrings().ui_UnmountOnSuspendHelp
    case "vault.unmountOnIdle":    return appStrings().help_UnmountOnIdle
    case "vault.shortcuts":        return appStrings().help_Shortcuts
    case "vault.installWinFsp":    return appStrings().help_InstallWinFsp
    }

    return ""
}
