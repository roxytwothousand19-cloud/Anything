{ Live watching on Linux with fanotify.

  Two modes, chosen automatically:
  - Whole file system (FAN_MARK_FILESYSTEM): one mark per mounted file system,
    no limits. Needs CAP_SYS_ADMIN (root, or `setcap cap_sys_admin+ep`).
  - Per folder (inode marks): works unprivileged on kernel 5.13+, one mark per
    folder, up to /proc/sys/fs/fanotify/max_user_marks folders.

  Events are reported with FAN_REPORT_DFID_NAME: the file handle of the folder
  in which something changed, plus the name. A handle is turned back into an
  index entry with a map built at startup from name_to_handle_at, which needs
  no privileges (open_by_handle_at, the usual route, does).

  The watcher only reports changed folders; IndexUpdater re-reads them. }
unit FanotifyWatcher;

{$mode objfpc}{$H+}

interface

{$IFDEF LINUX}

uses
  Classes, SyncObjs, Generics.Collections, FileIndex, FsWatcher;

type
  TFanotifyMode = (fmNone, fmFilesystem, fmPerFolder);

  TFanotifyWatcher = class(TFsWatcher)
  private
    FFd: Integer;
    FMode: TFanotifyMode;
    FMapLock: TCriticalSection;
    FFolderByKey: specialize TDictionary<string, Int32>;
    FDevs: array of QWord;          // device numbers seen, parallel to FFsids
    FFsids: array of string;        // fsid (8 bytes) per device
    FMarkedFolders: Integer;
    FMarkLimitHit: Boolean;
    function FsidForDev(ADev: QWord; const APath: string; out AFsid: string): Boolean;
    function KeyForPath(const APath: string; out AKey: string; out ADev: QWord): Boolean;
    function MarkFilesystem(const APath: string; out AErrno: Integer): Boolean;
    function MarkFolder(const APath: string): Boolean;
    procedure Setup;
    procedure HandleEvents(ABuf: PByte; ALen: Integer);
    procedure UpdateDescription;
  protected
    procedure Execute; override;
  public
    constructor Create(AIndex: TFileIndex);
    destructor Destroy; override;
    procedure FolderAdded(AFolder: Int32; const APath: string); override;
  end;

{$ENDIF}

implementation

{$IFDEF LINUX}

uses
  SysUtils, BaseUnix, Unix, ctypes, FanotifyApi, FormatUtils;

const
  // what we want to hear about; FAN_ONDIR: also for folders, not only files
  WatchMask = FAN_CREATE or FAN_DELETE or FAN_MOVED_FROM or FAN_MOVED_TO
    or FAN_CLOSE_WRITE or FAN_ATTRIB or FAN_ONDIR;
  ReadBufSize = 64 * 1024;
  PollTimeoutMs = 200;

function __errno_location: pcint; cdecl; external 'c' name '__errno_location';

function LibcErrno: Integer;
begin
  Result := __errno_location()^;
end;

{ fsid + handle type + handle bytes, as an opaque binary string }
function MakeKey(const AFsid: string; AHandleType: cint32; AHandle: PByte;
  AHandleBytes: cuint32): string;
begin
  SetLength(Result, 8 + 4 + AHandleBytes);
  Move(AFsid[1], Result[1], 8);
  Move(AHandleType, Result[9], 4);
  if AHandleBytes > 0 then
    Move(AHandle^, Result[13], AHandleBytes);
end;

{ TFanotifyWatcher }

constructor TFanotifyWatcher.Create(AIndex: TFileIndex);
begin
  FFd := -1;
  FMapLock := TCriticalSection.Create;
  FFolderByKey := specialize TDictionary<string, Int32>.Create;
  inherited Create(AIndex);
end;

destructor TFanotifyWatcher.Destroy;
begin
  Terminate;
  WaitFor;
  if FFd >= 0 then
    fpClose(FFd);
  FFolderByKey.Free;
  FMapLock.Free;
  inherited Destroy;
end;

function TFanotifyWatcher.FsidForDev(ADev: QWord; const APath: string;
  out AFsid: string): Boolean;
var
  I: Integer;
  Info: TStatfs;
begin
  for I := 0 to High(FDevs) do
    if FDevs[I] = ADev then
    begin
      AFsid := FFsids[I];
      Exit(True);
    end;
  if fpStatFS(PChar(APath), @Info) <> 0 then
    Exit(False);
  SetLength(AFsid, 8);
  Move(Info.fsid[0], AFsid[1], 8);
  I := Length(FDevs);
  SetLength(FDevs, I + 1);
  SetLength(FFsids, I + 1);
  FDevs[I] := ADev;
  FFsids[I] := AFsid;
  Result := True;
end;

function TFanotifyWatcher.KeyForPath(const APath: string; out AKey: string;
  out ADev: QWord): Boolean;
var
  St: Stat;
  H: TFileHandle;
  MountId: cint;
  Fsid: string;
begin
  Result := False;
  AKey := '';
  ADev := 0;
  if fpLstat(PChar(APath), St) <> 0 then
    Exit;
  ADev := St.st_dev;
  if not FsidForDev(ADev, APath, Fsid) then
    Exit;
  H.handle_bytes := MAX_HANDLE_SZ;
  if name_to_handle_at(AT_FDCWD, PChar(APath), @H, @MountId, 0) <> 0 then
    Exit;
  AKey := MakeKey(Fsid, H.handle_type, @H.f_handle[0], H.handle_bytes);
  Result := True;
end;

function TFanotifyWatcher.MarkFilesystem(const APath: string; out AErrno: Integer): Boolean;
begin
  Result := fanotify_mark(FFd, FAN_MARK_ADD or FAN_MARK_FILESYSTEM, WatchMask,
    AT_FDCWD, PChar(APath)) = 0;
  if Result then
    AErrno := 0
  else
    AErrno := LibcErrno;
end;

function TFanotifyWatcher.MarkFolder(const APath: string): Boolean;
begin
  if FMarkLimitHit then
    Exit(False);
  Result := fanotify_mark(FFd, FAN_MARK_ADD or FAN_MARK_ONLYDIR or FAN_MARK_DONT_FOLLOW,
    WatchMask or FAN_EVENT_ON_CHILD, AT_FDCWD, PChar(APath)) = 0;
  if Result then
    Inc(FMarkedFolders)
  else if LibcErrno = ESysENOSPC then
    FMarkLimitHit := True;  // max_user_marks reached: stop trying
end;

procedure TFanotifyWatcher.Setup;
var
  I, Err: Int32;
  Path, Key: string;
  Dev: QWord;
  MarkedDevs: array of QWord;
  DevMarked, Ok: Boolean;
  J: Integer;
begin
  FFd := fanotify_init(FAN_CLASS_NOTIF or FAN_REPORT_DFID_NAME or FAN_CLOEXEC
    or FAN_NONBLOCK, O_RDONLY or O_LARGEFILE);
  if FFd < 0 then
  begin
    SetDescription(Format('live bijwerken niet beschikbaar (fanotify_init: %s)',
      [SysErrorMessage(LibcErrno)]));
    Exit;
  end;

  FMode := fmNone;
  MarkedDevs := nil;
  for I := 0 to FIndex.Count - 1 do
  begin
    if Terminated then
      Exit;
    if not FIndex.IsDir(I) or FIndex.IsDeleted(I) then
      Continue;
    Path := FIndex.FullPath(I);
    if not KeyForPath(Path, Key, Dev) then
      Continue;  // file system without file handles (e.g. some FUSE)

    if FMode <> fmPerFolder then
    begin
      // one filesystem mark per device; the first failure with EPERM means
      // we lack CAP_SYS_ADMIN, so fall back to per-folder marks
      DevMarked := False;
      for J := 0 to High(MarkedDevs) do
        if MarkedDevs[J] = Dev then
          DevMarked := True;
      if not DevMarked then
      begin
        SetLength(MarkedDevs, Length(MarkedDevs) + 1);
        MarkedDevs[High(MarkedDevs)] := Dev;
        Ok := MarkFilesystem(Path, Err);
        if Ok then
          FMode := fmFilesystem
        else if (Err = ESysEPERM) and (FMode = fmNone) then
          FMode := fmPerFolder;
        // other errors: this file system cannot be watched, keep going
      end;
    end;
    if FMode = fmPerFolder then
      if not MarkFolder(Path) then
        Continue;

    FMapLock.Enter;
    try
      FFolderByKey.AddOrSetValue(Key, I);
    finally
      FMapLock.Leave;
    end;
  end;
end;

procedure TFanotifyWatcher.UpdateDescription;
begin
  case FMode of
    fmFilesystem:
      SetDescription('live: fanotify, hele bestandssysteem');
    fmPerFolder:
      if FMarkLimitHit then
        SetDescription(Format('live: fanotify per map, %s mappen (limiet bereikt, '
          + 'rest niet live)', [FormatCount(FMarkedFolders)]))
      else
        SetDescription(Format('live: fanotify per map, %s mappen',
          [FormatCount(FMarkedFolders)]));
  else
    if FFd >= 0 then
      SetDescription('live bijwerken niet beschikbaar (geen bestandssysteem met file handles)');
  end;
end;

procedure TFanotifyWatcher.FolderAdded(AFolder: Int32; const APath: string);
var
  Key: string;
  Dev: QWord;
begin
  if (FFd < 0) or (FMode = fmNone) then
    Exit;
  FMapLock.Enter;  // also guards FDevs/FFsids and the mark counters
  try
    if FMode = fmPerFolder then
      if not MarkFolder(APath) then
        Exit;
    if KeyForPath(APath, Key, Dev) then
      FFolderByKey.AddOrSetValue(Key, AFolder);
  finally
    FMapLock.Leave;
  end;
  if FMode = fmPerFolder then
    UpdateDescription;
end;

procedure TFanotifyWatcher.HandleEvents(ABuf: PByte; ALen: Integer);
var
  Off, InfoOff, EventEnd: Integer;
  Meta: PFanotifyEventMetadata;
  Hdr: ^TFanotifyEventInfoHeader;
  Fid: PFanotifyEventInfoFid;
  HandleBytes: cuint32;
  HandleType: cint32;
  Fsid, Key: string;
  Folder: Int32;
begin
  Off := 0;
  while Off + SizeOf(TFanotifyEventMetadata) <= ALen do
  begin
    Meta := PFanotifyEventMetadata(ABuf + Off);
    if (Meta^.event_len < SizeOf(TFanotifyEventMetadata))
      or (Off + Integer(Meta^.event_len) > ALen) then
      Break;
    EventEnd := Off + Integer(Meta^.event_len);

    if Meta^.vers <> FANOTIFY_METADATA_VERSION then
      SetNeedsRescan
    else if (Meta^.mask and FAN_Q_OVERFLOW) <> 0 then
      SetNeedsRescan  // events were lost
    else
    begin
      InfoOff := Off + Meta^.metadata_len;
      while InfoOff + SizeOf(TFanotifyEventInfoFid) + 8 <= EventEnd do
      begin
        Hdr := Pointer(ABuf + InfoOff);
        if Hdr^.len = 0 then
          Break;
        if Hdr^.info_type in [FAN_EVENT_INFO_TYPE_DFID_NAME, FAN_EVENT_INFO_TYPE_DFID] then
        begin
          Fid := Pointer(Hdr);
          SetLength(Fsid, 8);
          Move(Fid^.fsid[0], Fsid[1], 8);
          // struct file_handle right after the fsid (may be unaligned)
          Move((ABuf + InfoOff + SizeOf(TFanotifyEventInfoFid))^, HandleBytes, 4);
          Move((ABuf + InfoOff + SizeOf(TFanotifyEventInfoFid) + 4)^, HandleType, 4);
          if (HandleBytes <= MAX_HANDLE_SZ) and (InfoOff + SizeOf(TFanotifyEventInfoFid)
            + 8 + Integer(HandleBytes) <= EventEnd) then
          begin
            Key := MakeKey(Fsid, HandleType,
              ABuf + InfoOff + SizeOf(TFanotifyEventInfoFid) + 8, HandleBytes);
            FMapLock.Enter;
            try
              if not FFolderByKey.TryGetValue(Key, Folder) then
                Folder := -1;
            finally
              FMapLock.Leave;
            end;
            if Folder >= 0 then
              FolderChanged(Folder);
            // unknown folder: not indexed (excluded) or not yet known
          end;
        end;
        Inc(InfoOff, Hdr^.len);
      end;
    end;
    // with fid reporting there is no event fd to close (fd = FAN_NOFD)
    if Meta^.fd >= 0 then
      fpClose(Meta^.fd);
    Off := EventEnd;
  end;
end;

procedure TFanotifyWatcher.Execute;
var
  Buf: array of Byte;
  Pfd: TPollFd;
  N: TSsize;
begin
  Setup;
  UpdateDescription;
  SetReady;
  if (FFd < 0) or (FMode = fmNone) then
    Exit;

  SetLength(Buf, ReadBufSize);
  while not Terminated do
  begin
    Pfd.fd := FFd;
    Pfd.events := POLLIN;
    Pfd.revents := 0;
    if fpPoll(@Pfd, 1, PollTimeoutMs) <= 0 then
      Continue;
    repeat
      N := fpRead(FFd, Buf[0], ReadBufSize);
      if N > 0 then
        HandleEvents(@Buf[0], N);
    until (N <= 0) or Terminated;
  end;
end;

{$ENDIF}

end.
