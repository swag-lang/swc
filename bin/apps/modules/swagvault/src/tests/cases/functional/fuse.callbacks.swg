#global if #os == Swag.TargetOs.Linux and #command == Swag.CompilerCommand.Test
#global private

using Core

// Tests the adapter at the same typed callback boundary used by libfuse, without a mount.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("vault-fuse-%.bin", Guid64.random()))
    defer discard catch File.delete(path)
    var owner: Fuse.MountedVolume
    owner.uid        = Linux.geteuid()
    owner.gid        = Linux.getegid()
    owner.volume     = expect Volume.create(path, "fuse test password", MinimumSize)
    owner.volumeOpen = true
    var info: Linux.fuse_file_info
    Swag.require(Fuse.callbackMkdir(ref owner, "/dir".buffer, 0x1C0) == 0)
    Swag.require(Fuse.callbackCreate(ref owner, "/dir/data".buffer, 0x180, ref info) == 0)
    Swag.require(Fuse.callbackWrite(ref owner, null, "hello".buffer, 5, 0, ref info) == 5)
    Swag.require(Fuse.callbackFsync(ref owner, null, 0, ref info) == 0)
    var bytes: [8] u8
    Swag.require(Fuse.callbackRead(ref owner, null, bytes.buffer, 8, 0, ref info) == 5)
    Swag.require(Slice.equals(bytes[until 5], cast([..] const u8, "hello")))
    Swag.require(Fuse.callbackRename(ref owner, "/dir/data".buffer, "/renamed".buffer, 0) == 0)
    Swag.require(Fuse.callbackRename(ref owner, "/renamed".buffer, "/renamed".buffer, 1) == -Linux.EEXIST)
    Swag.require(Fuse.callbackRename(ref owner, "/renamed".buffer, "/dir".buffer, 0) == -Linux.EISDIR)
    var attributes: Linux.stat
    Swag.require(Fuse.callbackGetattr(ref owner, "/renamed".buffer, ref attributes, null) == 0)
    Swag.require(attributes.st_size == 5 and
                 attributes.st_uid == owner.uid and
                 (attributes.st_mode & 0xFFF) == 0x180)
    Swag.require(Fuse.callbackChmod(ref owner, null, 0x1A4, ref info) == -Linux.ENOTSUP)
    Swag.require(Fuse.callbackChown(ref owner, null, owner.uid + 1, owner.gid, ref info) == -Linux.EPERM)
    Swag.require(Fuse.callbackChmod(ref owner, null, 0x100, ref info) == 0)
    Swag.require(Fuse.callbackWrite(ref owner, null, "x".buffer, 1, 0, ref info) == -Linux.EACCES)
    Swag.require(Fuse.callbackChmod(ref owner, null, 0x180, ref info) == 0)
    Swag.require(Fuse.callbackTruncate(ref owner, null, 3, ref info) == 0)
    var times: [2] Linux.timespec = [{tv_sec: 1_234_567_890, tv_nsec: 123_456_700}, {tv_sec: 1_234_567_891, tv_nsec: 987_654_300}]
    Swag.require(Fuse.callbackUtimens(ref owner, null, times.buffer, ref info) == 0)
    Swag.require(Fuse.callbackGetattr(ref owner, "/renamed".buffer, ref attributes, null) == 0)
    Swag.require(attributes.st_mtim.tv_sec == times[1].tv_sec and attributes.st_mtim.tv_nsec == times[1].tv_nsec)
    Swag.require(Fuse.callbackCreate(ref owner, "/bad\\name".buffer, 0x180, ref info) == -Linux.EINVAL)
    Swag.require(Fuse.callbackRmdir(ref owner, "/renamed".buffer) == -Linux.ENOTDIR)
    Swag.require(Fuse.callbackUnlink(ref owner, "/dir".buffer) == -Linux.EISDIR)
    expect owner.close()
    owner.volume     = expect Volume.open(path, "fuse test password", true)
    owner.volumeOpen = true
    Swag.require(Fuse.callbackGetattr(ref owner, "/renamed".buffer, ref attributes, null) == 0 and attributes.st_size == 3)
    Swag.require(Fuse.callbackCreate(ref owner, "/forbidden".buffer, 0x180, ref info) == -Linux.EROFS)
    Swag.require(Fuse.callbackOpen(ref owner, "/renamed".buffer, ref info) == 0)
    Swag.require(Fuse.callbackRead(ref owner, null, bytes.buffer, 8, 0, ref info) == 3)
    Swag.require(Slice.equals(bytes[until 3], cast([..] const u8, "hel")))
    expect owner.close()
}

// The host inode lock protects actual concurrent Volume handles, independently of FUSE.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("vault-fuse-lock-%.bin", Guid64.random()))
    defer discard catch File.delete(path)
    var first = expect Volume.create(path, "inode lock password", MinimumSize)
    var error: Swag.Error
    discard catch Volume.open(path, "inode lock password") into error
    Swag.require(error.value() is Error)
    if error.value() is Error as typed
    {
        Swag.require(typed.kind == .AccessDenied)
    }

    discard catch Volume.open(path, "inode lock password", true) into error
    Swag.require(error.value() is Error)
    first.close()
    var reader       = expect Volume.open(path, "inode lock password", true)
    var secondReader = expect Volume.open(path, "inode lock password", true)
    discard catch Volume.open(path, "inode lock password") into error
    Swag.require(error.value() is Error)
    reader.close()
    secondReader.close()
    first = expect Volume.open(path, "inode lock password")
    first.close()
}
