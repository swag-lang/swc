# Swag Vault {version}

Swag Vault keeps files in an encrypted container, which it shows as a drive. A drive needs a driver of the system.

On Windows, open `swagvault.exe`. The program is not signed, so Windows can show a warning the first time: choose "More info",
then "Run anyway".

The driver on Windows is WinFsp. When it is missing, Swag Vault offers to install it from `winfsp.msi`, and Windows asks for the
rights of an administrator. You can also open `winfsp.msi` yourself first. Keep all the files of this folder together.

On Linux, run `./swagvault`. It needs X11 or XWayland and the packages `libegl1 libgl1 libxcursor1 libxtst6 libxkbcommon-x11-0`,
`libfaudio0` for sound and `libcurl4` for the network (names of Debian and Ubuntu).
The driver on Linux is FUSE: install the package `fuse3`.
