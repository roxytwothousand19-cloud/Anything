{ Reads the contents of one folder: name, size, mtime and type of each entry.

  Used by the full scan (Scanner) and by live updates (IndexUpdater). Only
  POSIX calls from BaseUnix, so it works on Linux and macOS. Symbolic links
  are reported as links (lstat), never followed. }
unit DirReader;

{$mode objfpc}{$H+}

interface

uses
  FileIndex;

type
  TDirItem = record
    Name: string;
    Size: Int64;
    MTime: Int64;
    Flags: TEntryFlags;
  end;
  TDirItems = array of TDirItem;

{ Fills AItems with the entries of APath ('.' and '..' left out) and returns
  their number. AItems may be longer than the result. Returns -1 if the folder
  cannot be opened (gone, no permission). }
function ReadDirectory(const APath: string; var AItems: TDirItems): Integer;

{ Stats a single path without following links. False if it does not exist. }
function StatPath(const APath: string; out AItem: TDirItem): Boolean;

implementation

uses
  SysUtils, BaseUnix;

procedure FillFromStat(const St: Stat; var AItem: TDirItem);
begin
  AItem.MTime := St.st_mtime;
  AItem.Flags := [];
  if fpS_ISDIR(St.st_mode) then
  begin
    Include(AItem.Flags, efDir);
    AItem.Size := 0;
  end
  else
    AItem.Size := St.st_size;
  if fpS_ISLNK(St.st_mode) then
    Include(AItem.Flags, efSymlink);
end;

function StatPath(const APath: string; out AItem: TDirItem): Boolean;
var
  St: Stat;
begin
  AItem := Default(TDirItem);
  Result := fpLstat(PChar(APath), St) = 0;
  if Result then
  begin
    AItem.Name := ExtractFileName(APath);
    FillFromStat(St, AItem);
  end;
end;

{$IFDEF DARWIN}
{ macOS: getattrlistbulk returns name, type, size and mtime of many entries in
  one call, instead of one lstat per entry. That is several times faster on
  APFS. Links are not followed, like lstat. }

type
  TAttrList = packed record
    BitmapCount: Word;
    Reserved: Word;
    CommonAttr, VolAttr, DirAttr, FileAttr, ForkAttr: LongWord;
  end;
  TAttributeSet = packed record
    CommonAttr, VolAttr, DirAttr, FileAttr, ForkAttr: LongWord;
  end;
  TAttrReference = packed record
    Offset: LongInt;     // from the start of this record
    Length: LongWord;    // including the terminating #0
  end;

const
  ATTR_BIT_MAP_COUNT = 5;
  ATTR_CMN_NAME = $00000001;
  ATTR_CMN_OBJTYPE = $00000008;
  ATTR_CMN_MODTIME = $00000400;
  ATTR_CMN_ERROR = $20000000;
  ATTR_CMN_RETURNED_ATTRS = $80000000;
  ATTR_DIR_MOUNTSTATUS = $00000004;
  DIR_MNTSTATUS_MNTPOINT = $00000001;
  ATTR_FILE_DATALENGTH = $00000200;
  VDIR = 2;
  VLNK = 5;
  BulkBufferSize = 128 * 1024;

function getattrlistbulk(dirfd: LongInt; alist: Pointer; attrbuf: Pointer;
  bufsize: PtrUInt; options: QWord): LongInt; cdecl; external 'c';

function ReadDirectory(const APath: string; var AItems: TDirItems): Integer;
var
  Fd, Count, I: LongInt;
  List: TAttrList;
  Buf, Entry, Field: PByte;
  Returned: TAttributeSet;
  NameRef: TAttrReference;
  ErrorCode, ObjType, MountStatus: LongWord;
  ModSec, DataLength: Int64;
  InRoot: Boolean;
  St: Stat;
begin
  InRoot := APath = '/';
  Fd := fpOpen(PChar(APath), O_RDONLY or O_NONBLOCK);
  if Fd < 0 then
    Exit(-1);
  List := Default(TAttrList);
  List.BitmapCount := ATTR_BIT_MAP_COUNT;
  List.CommonAttr := ATTR_CMN_RETURNED_ATTRS or ATTR_CMN_NAME or
    ATTR_CMN_ERROR or ATTR_CMN_OBJTYPE or ATTR_CMN_MODTIME;
  List.DirAttr := ATTR_DIR_MOUNTSTATUS;
  List.FileAttr := ATTR_FILE_DATALENGTH;
  Result := 0;
  Buf := GetMem(BulkBufferSize);
  try
    repeat
      Count := getattrlistbulk(Fd, @List, Buf, BulkBufferSize, 0);
      if Count < 0 then
      begin
        if Result = 0 then
          Result := -1;  // not a folder, no permission, ...
        Break;
      end;
      Entry := Buf;
      for I := 1 to Count do
      begin
        // layout: length, returned attrs, [error], name, objtype, mtime,
        // then [mount status] for folders or [size] for files
        Field := Entry + SizeOf(LongWord);
        Move(Field^, Returned, SizeOf(Returned));
        Inc(Field, SizeOf(Returned));
        ErrorCode := 0;
        if Returned.CommonAttr and ATTR_CMN_ERROR <> 0 then
        begin
          Move(Field^, ErrorCode, SizeOf(ErrorCode));
          Inc(Field, SizeOf(LongWord));
        end;
        if (ErrorCode = 0) and (Returned.CommonAttr and ATTR_CMN_NAME <> 0) then
        begin
          if Result = Length(AItems) then
            SetLength(AItems, Result * 2 + 16);
          with AItems[Result] do
          begin
            Move(Field^, NameRef, SizeOf(NameRef));
            SetString(Name, PChar(Field + NameRef.Offset), NameRef.Length - 1);
            Inc(Field, SizeOf(TAttrReference));
            ObjType := 0;
            if Returned.CommonAttr and ATTR_CMN_OBJTYPE <> 0 then
            begin
              Move(Field^, ObjType, SizeOf(ObjType));
              Inc(Field, SizeOf(LongWord));
            end;
            ModSec := 0;
            if Returned.CommonAttr and ATTR_CMN_MODTIME <> 0 then
            begin
              Move(Field^, ModSec, SizeOf(ModSec));  // timespec.tv_sec
              Inc(Field, 16);                         // sizeof(timespec)
            end;
            MountStatus := 0;
            if Returned.DirAttr and ATTR_DIR_MOUNTSTATUS <> 0 then
              Move(Field^, MountStatus, SizeOf(MountStatus));
            DataLength := 0;
            if Returned.FileAttr and ATTR_FILE_DATALENGTH <> 0 then
              Move(Field^, DataLength, SizeOf(DataLength));
            MTime := ModSec;
            Flags := [];
            Size := 0;
            if ObjType = VDIR then
              Include(Flags, efDir)
            else
              Size := DataLength;
            if ObjType = VLNK then
              Include(Flags, efSymlink);
            { A mount point, or a firmlink in / (/Users, /Applications, ...),
              reports the folder it covers; lstat sees the real one. }
            if (efDir in Flags) and
              (InRoot or (MountStatus and DIR_MNTSTATUS_MNTPOINT <> 0)) and
              (fpLstat(PChar(JoinPath(APath, Name)), St) = 0) then
              MTime := St.st_mtime;
          end;
          Inc(Result);
        end;
        Inc(Entry, PLongWord(Entry)^);
      end;
    until Count = 0;
  finally
    FreeMem(Buf);
    fpClose(Fd);
  end;
end;

{$ELSE}

function ReadDirectory(const APath: string; var AItems: TDirItems): Integer;
var
  Dir: PDir;
  Ent: PDirent;
  St: Stat;
  Name: string;
begin
  Dir := fpOpendir(PChar(APath));
  if Dir = nil then
    Exit(-1);
  Result := 0;
  try
    repeat
      Ent := fpReaddir(Dir^);
      if Ent = nil then
        Break;
      Name := StrPas(PChar(@Ent^.d_name[0]));
      if (Name = '.') or (Name = '..') then
        Continue;
      if fpLstat(PChar(JoinPath(APath, Name)), St) <> 0 then
        Continue;  // removed between readdir and lstat
      if Result = Length(AItems) then
        SetLength(AItems, Result * 2 + 16);
      AItems[Result].Name := Name;
      FillFromStat(St, AItems[Result]);
      Inc(Result);
    until False;
  finally
    fpClosedir(Dir^);
  end;
end;

{$ENDIF}

end.
