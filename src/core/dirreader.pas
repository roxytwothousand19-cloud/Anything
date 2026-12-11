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

end.
