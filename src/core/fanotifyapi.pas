{ Minimal Linux fanotify and file-handle bindings (linux/fanotify.h, fcntl.h).

  The functions come from glibc, so no per-architecture syscall numbers are
  needed. Linux only. }
unit FanotifyApi;

{$mode objfpc}{$H+}
{$packrecords c}

interface

{$IFDEF LINUX}

uses
  ctypes;

const
  // event mask bits
  FAN_MODIFY        = $00000002;
  FAN_ATTRIB        = $00000004;
  FAN_CLOSE_WRITE   = $00000008;
  FAN_MOVED_FROM    = $00000040;
  FAN_MOVED_TO      = $00000080;
  FAN_CREATE        = $00000100;
  FAN_DELETE        = $00000200;
  FAN_DELETE_SELF   = $00000400;
  FAN_MOVE_SELF     = $00000800;
  FAN_Q_OVERFLOW    = $00004000;
  FAN_EVENT_ON_CHILD = $08000000;
  FAN_ONDIR         = $40000000;

  // fanotify_init flags
  FAN_CLOEXEC       = $00000001;
  FAN_NONBLOCK      = $00000002;
  FAN_CLASS_NOTIF   = $00000000;
  FAN_REPORT_FID    = $00000200;
  FAN_REPORT_DIR_FID = $00000400;
  FAN_REPORT_NAME   = $00000800;
  FAN_REPORT_DFID_NAME = FAN_REPORT_DIR_FID or FAN_REPORT_NAME;

  // fanotify_mark flags
  FAN_MARK_ADD         = $00000001;
  FAN_MARK_REMOVE      = $00000002;
  FAN_MARK_DONT_FOLLOW = $00000004;
  FAN_MARK_ONLYDIR     = $00000008;
  FAN_MARK_INODE       = $00000000;
  FAN_MARK_FILESYSTEM  = $00000100;

  FANOTIFY_METADATA_VERSION = 3;

  // info record types
  FAN_EVENT_INFO_TYPE_FID       = 1;
  FAN_EVENT_INFO_TYPE_DFID_NAME = 2;
  FAN_EVENT_INFO_TYPE_DFID      = 3;

  AT_FDCWD = -100;
  MAX_HANDLE_SZ = 128;
  O_RDONLY = 0;
  O_LARGEFILE = $8000;

type
  TFanotifyEventMetadata = record
    event_len: cuint32;
    vers: cuint8;
    reserved: cuint8;
    metadata_len: cuint16;
    mask: cuint64;
    fd: cint32;
    pid: cint32;
  end;
  PFanotifyEventMetadata = ^TFanotifyEventMetadata;

  TFanotifyEventInfoHeader = record
    info_type: cuint8;
    pad: cuint8;
    len: cuint16;
  end;

  { fanotify_event_info_fid: header, fsid, then a struct file_handle; for
    DFID_NAME a null-terminated name follows the handle. }
  TFanotifyEventInfoFid = record
    hdr: TFanotifyEventInfoHeader;
    fsid: array[0..1] of cint32;
    // struct file_handle follows
  end;
  PFanotifyEventInfoFid = ^TFanotifyEventInfoFid;

  TFileHandle = record
    handle_bytes: cuint32;
    handle_type: cint32;
    f_handle: array[0..MAX_HANDLE_SZ - 1] of cuint8;
  end;
  PFileHandle = ^TFileHandle;

function fanotify_init(flags, event_f_flags: cuint): cint; cdecl;
  external 'c' name 'fanotify_init';
function fanotify_mark(fanotify_fd: cint; flags: cuint; mask: cuint64;
  dirfd: cint; pathname: PChar): cint; cdecl; external 'c' name 'fanotify_mark';
function name_to_handle_at(dirfd: cint; pathname: PChar; handle: PFileHandle;
  mount_id: pcint; flags: cint): cint; cdecl; external 'c' name 'name_to_handle_at';

{$ENDIF}

implementation

end.
