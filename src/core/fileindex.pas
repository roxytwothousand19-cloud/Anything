{ In-memory index of all files and folders.

  Every entry stores only its own name plus the index of its parent folder.
  Root entries (Parent = -1) store their complete path as name, e.g. '/'.

  A parent is always added before its children, so Finish can compute the path
  of every folder in a single forward pass. From then on a full path is one
  string concatenation instead of a walk up the tree.

  Live updates (IndexUpdater) may change the index after Finish: entries are
  then appended (folder paths kept up to date) or flagged efDeleted, never
  moved or removed, so entry numbers stay valid.

  Thread safety: the scanner adds entries under its own lock. After Finish the
  index is read by searches without locking; whoever changes it (the GUI, via
  IndexUpdater) must make sure no search is running at that moment. }
unit FileIndex;

{$mode objfpc}{$H+}

interface

type
  TEntryFlag = (efDir, efSymlink, efDeleted);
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

  TEntryList = array of Int32;

  TFileIndex = class
  private
    FEntries: array of TFileEntry;
    FCount: Int32;
    FDirCount: Int32;
    FDeletedCount: Int32;
    FDirPaths: array of string;       // per entry; only set for folders
    FDirPathsLower: array of string;  // lowercase variant, for path searches
    FFinished: Boolean;
    FNameOrder: TEntryList;           // all entries, sorted by name
    procedure SetDirPath(AIndex: Int32);
  public
    { Appends an entry and returns its index. Not thread-safe. }
    function Add(const AName: string; AParent: Int32; ASize, AMTime: Int64;
      AFlags: TEntryFlags): Int32;
    { Pointer into the entry table. Only valid while no entries are added. }
    function Entry(AIndex: Int32): PFileEntry; inline;
    function IsDir(AIndex: Int32): Boolean; inline;
    function IsDeleted(AIndex: Int32): Boolean; inline;
    { Full path of the entry itself. }
    function FullPath(AIndex: Int32): string;
    { Full path of the folder that contains the entry. }
    function FolderPath(AIndex: Int32): string;
    { Lowercase full path; fast only after Finish. }
    function FullPathLower(AIndex: Int32): string;
    { Call once after the scan: frees spare capacity, caches folder paths. }
    procedure Finish;

    { Live updates }
    procedure UpdateStat(AIndex: Int32; ASize, AMTime: Int64);
    { Flags the entry as deleted (not its children; see IndexUpdater). }
    procedure MarkDeleted(AIndex: Int32);

    { Name order: the permutation of all entries sorted by name. Computed by
      the scanner and IndexUpdater, which own the sorting code. Lets
      name-sorted searches skip sorting. }
    procedure SetNameOrder(const AOrder: TEntryList);
    function NameOrder: TEntryList;
    function NameOrderAt(APos: Int32): Int32; inline;
    function NameOrderCount: Int32;

    property Count: Int32 read FCount;
    property DirCount: Int32 read FDirCount;
    { Entries not flagged as deleted. }
    function LiveCount: Int32;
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
  if FFinished then
  begin
    // live update: keep the folder path cache in step with the entries
    if Length(FDirPaths) < Length(FEntries) then
    begin
      SetLength(FDirPaths, Length(FEntries));
      SetLength(FDirPathsLower, Length(FEntries));
    end;
    if efDir in AFlags then
      SetDirPath(Result);
  end;
end;

function TFileIndex.Entry(AIndex: Int32): PFileEntry;
begin
  Result := @FEntries[AIndex];
end;

function TFileIndex.IsDir(AIndex: Int32): Boolean;
begin
  Result := efDir in FEntries[AIndex].Flags;
end;

function TFileIndex.IsDeleted(AIndex: Int32): Boolean;
begin
  Result := efDeleted in FEntries[AIndex].Flags;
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

procedure TFileIndex.SetDirPath(AIndex: Int32);
var
  P: Int32;
begin
  P := FEntries[AIndex].Parent;
  if P < 0 then
  begin
    FDirPaths[AIndex] := FEntries[AIndex].Name;
    FDirPathsLower[AIndex] := FEntries[AIndex].NameLower;
  end
  else
  begin
    FDirPaths[AIndex] := JoinPath(FDirPaths[P], FEntries[AIndex].Name);
    FDirPathsLower[AIndex] := JoinPath(FDirPathsLower[P], FEntries[AIndex].NameLower);
  end;
end;

procedure TFileIndex.Finish;
var
  I: Int32;
begin
  SetLength(FEntries, FCount);
  SetLength(FDirPaths, FCount);
  SetLength(FDirPathsLower, FCount);
  for I := 0 to FCount - 1 do
    if efDir in FEntries[I].Flags then
      SetDirPath(I);
  FFinished := True;
end;

procedure TFileIndex.UpdateStat(AIndex: Int32; ASize, AMTime: Int64);
begin
  FEntries[AIndex].Size := ASize;
  FEntries[AIndex].MTime := AMTime;
end;

procedure TFileIndex.MarkDeleted(AIndex: Int32);
begin
  if efDeleted in FEntries[AIndex].Flags then
    Exit;
  Include(FEntries[AIndex].Flags, efDeleted);
  Inc(FDeletedCount);
  if efDir in FEntries[AIndex].Flags then
    Dec(FDirCount);
end;

procedure TFileIndex.SetNameOrder(const AOrder: TEntryList);
begin
  FNameOrder := AOrder;
end;

function TFileIndex.NameOrder: TEntryList;
begin
  Result := FNameOrder;
end;

function TFileIndex.NameOrderAt(APos: Int32): Int32;
begin
  Result := FNameOrder[APos];
end;

function TFileIndex.NameOrderCount: Int32;
begin
  Result := Length(FNameOrder);
end;

function TFileIndex.LiveCount: Int32;
begin
  Result := FCount - FDeletedCount;
end;

end.
