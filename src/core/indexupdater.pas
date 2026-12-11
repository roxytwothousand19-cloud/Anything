{ Applies live changes to the index: re-reads the folders a watcher reported
  and brings their entries in line with what is on disk.

  - New entries are appended; new folders are read recursively (a folder moved
    in from elsewhere arrives as a single event) and registered with the
    watcher before they are read, so nothing created meanwhile is missed.
  - Vanished entries are flagged efDeleted, folders including everything
    below them. Because a parent always has a lower index than its children,
    one forward pass over the index is enough to flag whole subtrees.
  - The name order is updated by merging in the new entries (O(n + k log k)).

  Runs on the GUI thread; no search may run at the same time. }
unit IndexUpdater;

{$mode objfpc}{$H+}

interface

uses
  FileIndex, ScanConfig, FsWatcher;

type
  TUpdateStats = record
    FoldersRead: Integer;
    Added: Integer;
    Removed: Integer;
    Changed: Integer;
  end;

function ApplyChanges(AIndex: TFileIndex; const AFolders: TEntryList;
  const AConfig: TScanConfig; AWatcher: TFsWatcher): TUpdateStats;

implementation

uses
  Generics.Collections, DirReader, ResultSort;

type
  TChildMap = specialize TDictionary<string, Int32>;

  TUpdater = class
    Index: TFileIndex;
    Config: TScanConfig;
    Watcher: TFsWatcher;
    Stats: TUpdateStats;
    Added: TEntryList;
    AddedCount: Integer;
    DeletedDirs: Boolean;
    Items: TDirItems;
    procedure NoteAdded(AEntry: Int32);
    procedure Delete(AEntry: Int32);
    function AddItem(AFolder: Int32; const AItem: TDirItem): Int32;
    procedure ReadNewFolderTree(AFolder: Int32);
    procedure SyncFolder(AFolder: Int32; AChildren: TChildMap);
    procedure PropagateDeletes;
  end;

procedure TUpdater.NoteAdded(AEntry: Int32);
begin
  if AddedCount = Length(Added) then
    SetLength(Added, AddedCount * 2 + 64);
  Added[AddedCount] := AEntry;
  Inc(AddedCount);
end;

procedure TUpdater.Delete(AEntry: Int32);
begin
  if Index.IsDeleted(AEntry) then
    Exit;  // reported both by itself and by its parent
  Index.MarkDeleted(AEntry);
  Inc(Stats.Removed);
  if Index.IsDir(AEntry) then
    DeletedDirs := True;  // children are flagged later in PropagateDeletes
end;

function TUpdater.AddItem(AFolder: Int32; const AItem: TDirItem): Int32;
begin
  Result := Index.Add(AItem.Name, AFolder, AItem.Size, AItem.MTime, AItem.Flags);
  NoteAdded(Result);
  Inc(Stats.Added);
end;

{ Reads a folder that was just added, and everything below it. }
procedure TUpdater.ReadNewFolderTree(AFolder: Int32);
var
  Queue: TEntryList;
  QCount, I, N: Integer;
  Folder, NewIdx: Int32;
  Path: string;
  Sub: TDirItems;  // own buffer: the caller is still iterating Items
begin
  Sub := nil;
  Queue := nil;
  QCount := 0;
  SetLength(Queue, 16);
  Queue[0] := AFolder;
  QCount := 1;
  while QCount > 0 do
  begin
    Dec(QCount);
    Folder := Queue[QCount];
    Path := Index.FullPath(Folder);
    if IsExcluded(Config, Path) then
      Continue;
    if Watcher <> nil then
      Watcher.FolderAdded(Folder, Path);  // watch first, then read
    N := ReadDirectory(Path, Sub);
    Inc(Stats.FoldersRead);
    for I := 0 to N - 1 do
    begin
      NewIdx := AddItem(Folder, Sub[I]);
      if efDir in Sub[I].Flags then
      begin
        if QCount = Length(Queue) then
          SetLength(Queue, QCount * 2);
        Queue[QCount] := NewIdx;
        Inc(QCount);
      end;
    end;
  end;
end;

procedure TUpdater.SyncFolder(AFolder: Int32; AChildren: TChildMap);
var
  Path: string;
  N, I: Integer;
  Child, NewIdx: Int32;
  E: PFileEntry;
  Seen: specialize THashSet<Int32>;
  Pair: specialize TPair<string, Int32>;
  Dummy: TDirItem;
begin
  Path := Index.FullPath(AFolder);
  N := ReadDirectory(Path, Items);
  if N < 0 then
  begin
    // gone: flag it (its parent's event may not come if the parent is not
    // watched); no permission: leave it as it is
    if not StatPath(Path, Dummy) then
      Delete(AFolder);
    Exit;
  end;
  Inc(Stats.FoldersRead);

  Seen := specialize THashSet<Int32>.Create;
  try
    for I := 0 to N - 1 do
    begin
      if AChildren.TryGetValue(Items[I].Name, Child) then
      begin
        Seen.Add(Child);
        E := Index.Entry(Child);
        if (efDir in E^.Flags) = (efDir in Items[I].Flags) then
        begin
          if (E^.Size <> Items[I].Size) or (E^.MTime <> Items[I].MTime) then
          begin
            Index.UpdateStat(Child, Items[I].Size, Items[I].MTime);
            Inc(Stats.Changed);
          end;
          Continue;
        end;
        // file became folder or vice versa: replace the entry
        Delete(Child);
      end;
      NewIdx := AddItem(AFolder, Items[I]);
      if efDir in Items[I].Flags then
        ReadNewFolderTree(NewIdx);
    end;

    for Pair in AChildren do
      if not Seen.Contains(Pair.Value) then
        Delete(Pair.Value);
  finally
    Seen.Free;
  end;
end;

procedure TUpdater.PropagateDeletes;
var
  I, P: Int32;
begin
  if not DeletedDirs then
    Exit;
  for I := 0 to Index.Count - 1 do
  begin
    P := Index.Entry(I)^.Parent;
    if (P >= 0) and Index.IsDeleted(P) and not Index.IsDeleted(I) then
    begin
      Index.MarkDeleted(I);
      Inc(Stats.Removed);
    end;
  end;
end;

function ApplyChanges(AIndex: TFileIndex; const AFolders: TEntryList;
  const AConfig: TScanConfig; AWatcher: TFsWatcher): TUpdateStats;
var
  U: TUpdater;
  Slot: array of Int32;       // entry -> position in Folders, or -1
  Folders: TEntryList;
  Children: array of TChildMap;
  I, K, Count: Int32;
  P: Int32;
begin
  U := TUpdater.Create;
  try
    U.Index := AIndex;
    U.Config := AConfig;
    U.Watcher := AWatcher;
    U.Stats := Default(TUpdateStats);
    Count := AIndex.Count;

    // keep only folders that still exist in the index
    Folders := nil;
    SetLength(Slot, Count);
    for I := 0 to Count - 1 do
      Slot[I] := -1;
    for P in AFolders do
      if (P < Count) and AIndex.IsDir(P) and not AIndex.IsDeleted(P)
        and (Slot[P] < 0) then
      begin
        Slot[P] := Length(Folders);
        SetLength(Folders, Length(Folders) + 1);
        Folders[High(Folders)] := P;
      end;
    if Length(Folders) = 0 then
      Exit(U.Stats);

    // current children of those folders, in one pass over the index
    SetLength(Children, Length(Folders));
    for K := 0 to High(Folders) do
      Children[K] := TChildMap.Create;
    try
      for I := 0 to Count - 1 do
      begin
        P := AIndex.Entry(I)^.Parent;
        if (P >= 0) and (Slot[P] >= 0) and not AIndex.IsDeleted(I) then
          Children[Slot[P]].AddOrSetValue(AIndex.Entry(I)^.Name, I);
      end;

      for K := 0 to High(Folders) do
        if not AIndex.IsDeleted(Folders[K]) then
          U.SyncFolder(Folders[K], Children[K]);
    finally
      for K := 0 to High(Children) do
        Children[K].Free;
    end;

    U.PropagateDeletes;
    if (U.AddedCount > 0) or (U.Stats.Removed > 0) then
      AIndex.SetNameOrder(MergeIntoNameOrder(AIndex,
        Copy(U.Added, 0, U.AddedCount)));
    Result := U.Stats;
  finally
    U.Free;
  end;
end;

end.
