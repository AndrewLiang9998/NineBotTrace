"""Cross-platform local snapshot identity, using the same Windows handle API
for filenames and open streams. No fallback to size-only or zero identifiers.
POSIX callers retain lstat/fstat and descriptor-relative no-follow reads.
"""
import contextlib
import os
import stat
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class HandleStat:
    st_dev: int
    st_ino: int
    st_size: int
    st_mtime_ns: int
    st_ctime_ns: int
    st_mode: int


def fingerprint(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


if os.name == 'nt':
    import ctypes
    import msvcrt
    from ctypes import wintypes

    _kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    _create = _kernel.CreateFileW
    _create.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                        wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    _create.restype = wintypes.HANDLE
    _close = _kernel.CloseHandle
    _close.argtypes = [wintypes.HANDLE]
    _close.restype = wintypes.BOOL
    _query = _kernel.GetFileInformationByHandleEx
    _query.argtypes = [wintypes.HANDLE, ctypes.c_int, wintypes.LPVOID, wintypes.DWORD]
    _query.restype = wintypes.BOOL
    _file_type = _kernel.GetFileType
    _file_type.argtypes = [wintypes.HANDLE]
    _file_type.restype = wintypes.DWORD
    _INVALID_HANDLE = ctypes.c_void_p(-1).value
    _REPARSE = 0x400
    _DIRECTORY = 0x10
    _SHARE_ALL = 1 | 2 | 4
    _READ_ATTRIBUTES = 0x80
    _GENERIC_READ = 0x80000000
    _OPEN_EXISTING = 3
    _NO_FOLLOW = 0x00200000 | 0x02000000  # OPEN_REPARSE_POINT | BACKUP_SEMANTICS
    _EPOCH = 116444736000000000

    class _Basic(ctypes.Structure):
        _fields_ = [('created', ctypes.c_int64), ('accessed', ctypes.c_int64),
                    ('written', ctypes.c_int64), ('changed', ctypes.c_int64),
                    ('attributes', wintypes.DWORD)]

    class _Standard(ctypes.Structure):
        _fields_ = [('allocation', ctypes.c_int64), ('size', ctypes.c_int64),
                    ('links', wintypes.DWORD), ('delete_pending', ctypes.c_ubyte),
                    ('directory', ctypes.c_ubyte)]

    class _ID(ctypes.Structure):
        _fields_ = [('volume', ctypes.c_uint64), ('file_id', ctypes.c_ubyte * 16)]

    def _info(handle, cls, code):
        value = cls()
        if not _query(handle, code, ctypes.byref(value), ctypes.sizeof(value)):
            raise ctypes.WinError(ctypes.get_last_error())
        return value

    def _handle_stat(handle):
        if _file_type(handle) != 1:  # FILE_TYPE_DISK
            raise ValueError('non-disk source')
        basic = _info(handle, _Basic, 0)
        if basic.attributes & _REPARSE:
            raise ValueError('reparse point or symbolic link rejected')
        standard = _info(handle, _Standard, 1)
        identity = _info(handle, _ID, 18)  # FileIdInfo: 128-bit ID on NTFS/ReFS
        inode = int.from_bytes(bytes(identity.file_id), 'little')
        if not inode or standard.delete_pending or standard.size < 0:
            raise ValueError('unavailable or unstable file identity')
        directory = bool(basic.attributes & _DIRECTORY)
        if directory != bool(standard.directory):
            raise ValueError('inconsistent file type')
        return HandleStat(identity.volume, inode, standard.size,
                          (basic.written - _EPOCH) * 100,
                          (basic.changed - _EPOCH) * 100,
                          stat.S_IFDIR if directory else stat.S_IFREG)

    def _open_handle(path, access, share=_SHARE_ALL):
        h = _create(os.fsdecode(path), access, share, None, _OPEN_EXISTING, _NO_FOLLOW, None)
        if h in (None, _INVALID_HANDLE):
            raise ctypes.WinError(ctypes.get_last_error())
        return h

    @contextlib.contextmanager
    def _pinned_directory(path):
        # Do not share DELETE: prevent replacing this directory while a member is open.
        h = _open_handle(path, _READ_ATTRIBUTES, share=1 | 2)
        try:
            before = _handle_stat(h)
            if not stat.S_ISDIR(before.st_mode):
                raise ValueError('non-directory bundle ancestor')
            yield
            after = path_stat(path)
            if (after.st_dev, after.st_ino) != (before.st_dev, before.st_ino):
                raise ValueError('bundle directory replaced')
        finally:
            _close(h)


def path_stat(path):
    if os.name != 'nt':
        return os.lstat(path)
    h = _open_handle(path, _READ_ATTRIBUTES)
    try:
        return _handle_stat(h)
    finally:
        _close(h)


def fd_stat(fd):
    if os.name != 'nt':
        return os.fstat(fd)
    return _handle_stat(msvcrt.get_osfhandle(fd))


def open_read_fd(path):
    if os.name != 'nt':
        return os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0))
    h = _open_handle(path, _GENERIC_READ)
    try:
        if not stat.S_ISREG(_handle_stat(h).st_mode):
            raise ValueError('non-regular source')
        return msvcrt.open_osfhandle(h, os.O_RDONLY | os.O_BINARY)
    except BaseException:
        _close(h)
        raise


@contextlib.contextmanager
def open_windows_member(root, parts):
    """Hold verified non-reparse directories, then open the selected leaf only."""
    if os.name != 'nt':
        raise RuntimeError('Windows member reader used on POSIX')
    path = Path(root)
    with contextlib.ExitStack() as stack:
        stack.enter_context(_pinned_directory(path))
        for part in parts[:-1]:
            path = path / part
            stack.enter_context(_pinned_directory(path))
        path = path / parts[-1]
        fd = open_read_fd(path)
        with os.fdopen(fd, 'rb') as stream:
            info = fd_stat(stream.fileno())
            yield stream, info
            if fingerprint(fd_stat(stream.fileno())) != fingerprint(info) or fingerprint(path_stat(path)) != fingerprint(info):
                raise ValueError('bundle member changed during read')
