{ In-memory index of all files and folders.

  Every entry stores only its own name plus the index of its parent folder, so
  a full path is rebuilt on demand by walking up the parent chain. Root entries
  (Parent = -1) store their complete path as name, e.g. '/' or '/home/user'.

  A parent is always added before its children, so after the scan Finish can
  compute the path of every folder in a single forward pass. From then on a
  full path is one string concatenation instead of a walk up the tree.

  Thread safety: the scanner adds entries under its own lock. Once Finish has
  been called the index is never modified again, so searches and the GUI can
  read it from any thread without locking. }
unit FileIndex;

{$mode objfpc}{$H+}

interface

type
  TEntryFlag = (efDir, efSymlink);
  TEntryFlags = set of TEntryFlag;

  TFileEntry = record
    Name: string;       // as on disk
    NameLower: string;  // lowercase copy, used for case-insensitive matching
    Parent: Int32;      // index of parent folder, -1 for a root
    Size: Int64;        // bytes; 0 for folders
    MTime: Int64;       // last modification, Unix time (UTC)
    Flags: TEntryFlags;
  end;
  PFileEntry = ^TFileEntry;

  TFileIndex = class
  private
    FEntries: array of TFileEntry;
    FCount: Int32;
    FDirCount: Int32;
    FDirPaths: array of string;       // per entry; only set for folders
    FDirPathsLower: array of string;  // lowercase variant, for path searches
    FFinished: Boolean;
    FNameOrder: array of Int32;       // all entries, sorted by name
  public
    { Appends an entry and returns its index. Not thread-safe. }
    function Add(const AName: string; AParent: Int32; ASize, AMTime: Int64;
      AFlags: TEntryFlags): Int32;
    { Pointer into the entry table. Only valid while no entries are added. }
    function Entry(AIndex: Int32): PFileEntry; inline;
    function IsDir(AIndex: Int32): Boolean; inline;
    { Full path of the entry itself. }
    function FullPath(AIndex: Int32): string;
    { Full path of the folder that contains the entry. }
    function FolderPath(AIndex: Int32): string;
    { Lowercase full path; fast only after Finish. }
    function FullPathLower(AIndex: Int32): string;
    { Call once after the scan: frees spare capacity, caches folder paths. }
    procedure Finish;
    { Stores the permutation of all entries sorted by name (set by the scanner,
      which owns the sorting code). Lets name-sorted searches skip sorting. }
    procedure SetNameOrder(const AOrder: array of Int32);
    function NameOrderAt(APos: Int32): Int32; inline;
    function HasNameOrder: Boolean;
    property Count: Int32 read FCount;
    property DirCount: Int32 read FDirCount;
  end;

{ Joins a folder path and a name with exactly one '/' between them. }
function JoinPath(const AFolder, AName: string): string;

implementation

uses
  LazUTF8;

function JoinPath(const AFolder, AName: string): string;
begin
  if (AFolder <> '') and (AFolder[Length(AFolder)] = '/') then
    Result := AFolder + AName
  else
    Result := AFolder + '/' + AName;
end;

function TFileIndex.Add(const AName: string; AParent: Int32; ASize,
  AMTime: Int64; AFlags: TEntryFlags): Int32;
begin
  if FCount = Length(FEntries) then
  begin
    if FCount < 1024 then
      SetLength(FEntries, 1024)
    else
      SetLength(FEntries, FCount + FCount div 2);
  end;
  Result := FCount;
  with FEntries[Result] do
  begin
    Name := AName;
    NameLower := UTF8LowerCase(AName);
    Parent := AParent;
    Size := ASize;
    MTime := AMTime;
    Flags := AFlags;
  end;
  Inc(FCount);
  if efDir in AFlags then
    Inc(FDirCount);
end;

function TFileIndex.Entry(AIndex: Int32): PFileEntry;
begin
  Result := @FEntries[AIndex];
end;

function TFileIndex.IsDir(AIndex: Int32): Boolean;
begin
  Result := efDir in FEntries[AIndex].Flags;
end;

function TFileIndex.FullPath(AIndex: Int32): string;
begin
  if FEntries[AIndex].Parent < 0 then
    Result := FEntries[AIndex].Name
  else
    Result := JoinPath(FolderPath(AIndex), FEntries[AIndex].Name);
end;

function TFileIndex.FolderPath(AIndex: Int32): string;
var
  P: Int32;
begin
  P := FEntries[AIndex].Parent;
  if P < 0 then
    Result := ''
  else if FFinished then
    Result := FDirPaths[P]
  else
    Result := FullPath(P);
end;

function TFileIndex.FullPathLower(AIndex: Int32): string;
var
  P: Int32;
begin
  P := FEntries[AIndex].Parent;
  if P < 0 then
    Result := FEntries[AIndex].NameLower
  else if FFinished then
    Result := JoinPath(FDirPathsLower[P], FEntries[AIndex].NameLower)
  else
    Result := UTF8LowerCase(FullPath(AIndex));
end;

procedure TFileIndex.SetNameOrder(const AOrder: array of Int32);
var
  I: Integer;
begin
  SetLength(FNameOrder, Length(AOrder));
  for I := 0 to High(AOrder) do
    FNameOrder[I] := AOrder[I];
end;

function TFileIndex.NameOrderAt(APos: Int32): Int32;
begin
  Result := FNameOrder[APos];
end;

function TFileIndex.HasNameOrder: Boolean;
begin
  Result := Length(FNameOrder) = FCount;
end;

procedure TFileIndex.Finish;
var
  I, P: Int32;
begin
  SetLength(FEntries, FCount);
  SetLength(FDirPaths, FCount);
  SetLength(FDirPathsLower, FCount);
  for I := 0 to FCount - 1 do
    if efDir in FEntries[I].Flags then
    begin
      P := FEntries[I].Parent;
      if P < 0 then
      begin
        FDirPaths[I] := FEntries[I].Name;
        FDirPathsLower[I] := FEntries[I].NameLower;
      end
      else
      begin
        FDirPaths[I] := JoinPath(FDirPaths[P], FEntries[I].Name);
        FDirPathsLower[I] := JoinPath(FDirPathsLower[P], FEntries[I].NameLower);
      end;
    end;
  FFinished := True;
end;

end.
