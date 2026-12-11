{ Builds a TFileIndex by walking the file system with several threads.

  A coordinator thread (TScanner) owns a queue of folders still to read. Worker
  threads take a folder from the queue, read it without holding any lock, and
  then add its entries to the index and its subfolders to the queue in one
  short locked step. The scan is done when the queue is empty and no worker is
  still reading a folder.

  Only POSIX calls from BaseUnix are used, so this works on Linux and macOS.
  Symbolic links are indexed but never followed. }
unit Scanner;

{$mode objfpc}{$H+}

interface

uses
  Classes, SyncObjs, FileIndex, ScanConfig;

type
  TScanner = class(TThread)
  private
    FConfig: TScanConfig;
    FIndex: TFileIndex;
    FLock: TCriticalSection;
    FWorkReady: TEventObject;
    FQueuePaths: array of string;
    FQueueIndexes: array of Int32;
    FQueueCount: Integer;
    FBusy: Integer;          // folders taken from the queue, not yet finished
    FFinished: Boolean;
    function TakeFolder(out APath: string; out AIndex: Int32): Boolean;
    procedure PushFolder(const APath: string; AIndex: Int32);
    procedure ReadFolder(const APath: string; AIndex: Int32);
  protected
    procedure Execute; override;
  public
    constructor Create(const AConfig: TScanConfig);
    destructor Destroy; override;
    { Number of entries indexed so far; safe to read from any thread. }
    function EntryCount: Int32;
    { True once the scan has completed (or was cancelled). }
    property Finished: Boolean read FFinished;
    { Hands the finished index to the caller, who then owns it. }
    function TakeIndex: TFileIndex;
  end;

implementation

uses
  SysUtils, BaseUnix, ResultSort;

type
  TScanWorker = class(TThread)
  private
    FOwner: TScanner;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TScanner);
  end;

  TDirItem = record
    Name: string;
    Size: Int64;
    MTime: Int64;
    Flags: TEntryFlags;
  end;

{ TScanWorker }

constructor TScanWorker.Create(AOwner: TScanner);
begin
  FOwner := AOwner;
  inherited Create(False);
end;

procedure TScanWorker.Execute;
var
  Path: string;
  Idx: Int32;
begin
  while FOwner.TakeFolder(Path, Idx) do
    FOwner.ReadFolder(Path, Idx);
end;

{ TScanner }

constructor TScanner.Create(const AConfig: TScanConfig);
begin
  FConfig := AConfig;
  FIndex := TFileIndex.Create;
  FLock := TCriticalSection.Create;
  FWorkReady := TEventObject.Create(nil, True, False, '');
  inherited Create(False);
end;

destructor TScanner.Destroy;
begin
  Terminate;
  WaitFor;
  FIndex.Free;
  FWorkReady.Free;
  FLock.Free;
  inherited Destroy;
end;

function TScanner.EntryCount: Int32;
begin
  Result := FIndex.Count;
end;

function TScanner.TakeIndex: TFileIndex;
begin
  Result := FIndex;
  FIndex := TFileIndex.Create;
end;

procedure TScanner.PushFolder(const APath: string; AIndex: Int32);
begin
  // caller holds FLock
  if FQueueCount = Length(FQueuePaths) then
  begin
    SetLength(FQueuePaths, FQueueCount * 2 + 64);
    SetLength(FQueueIndexes, FQueueCount * 2 + 64);
  end;
  FQueuePaths[FQueueCount] := APath;
  FQueueIndexes[FQueueCount] := AIndex;
  Inc(FQueueCount);
  FWorkReady.SetEvent;
end;

function TScanner.TakeFolder(out APath: string; out AIndex: Int32): Boolean;
begin
  repeat
    FLock.Enter;
    try
      if Terminated then
        Exit(False);
      if FQueueCount > 0 then
      begin
        // LIFO: depth-first keeps the queue small
        Dec(FQueueCount);
        APath := FQueuePaths[FQueueCount];
        FQueuePaths[FQueueCount] := '';
        AIndex := FQueueIndexes[FQueueCount];
        Inc(FBusy);
        Exit(True);
      end;
      if FBusy = 0 then
      begin
        // nothing queued and nobody can add more: wake the others and stop
        FWorkReady.SetEvent;
        Exit(False);
      end;
      FWorkReady.ResetEvent;
    finally
      FLock.Leave;
    end;
    FWorkReady.WaitFor(50);
  until False;
end;

procedure TScanner.ReadFolder(const APath: string; AIndex: Int32);
var
  Dir: PDir;
  Ent: PDirent;
  St: Stat;
  Items: array of TDirItem;
  ItemCount, I: Integer;
  Name, Full: string;
  NewIdx: Int32;
begin
  ItemCount := 0;
  Items := nil;
  Dir := fpOpendir(PChar(APath));
  if Dir <> nil then
  begin
    repeat
      Ent := fpReaddir(Dir^);
      if Ent = nil then
        Break;
      Name := StrPas(PChar(@Ent^.d_name[0]));
      if (Name = '.') or (Name = '..') then
        Continue;
      Full := JoinPath(APath, Name);
      if fpLstat(PChar(Full), St) <> 0 then
        Continue;
      if ItemCount = Length(Items) then
        SetLength(Items, ItemCount * 2 + 16);
      with Items[ItemCount] do
      begin
        Name := StrPas(PChar(@Ent^.d_name[0]));
        MTime := St.st_mtime;
        Flags := [];
        if fpS_ISDIR(St.st_mode) then
        begin
          Include(Flags, efDir);
          Size := 0;
        end
        else
          Size := St.st_size;
        if fpS_ISLNK(St.st_mode) then
          Include(Flags, efSymlink);
      end;
      Inc(ItemCount);
    until Terminated;
    fpClosedir(Dir^);
  end;

  FLock.Enter;
  try
    for I := 0 to ItemCount - 1 do
      with Items[I] do
      begin
        NewIdx := FIndex.Add(Name, AIndex, Size, MTime, Flags);
        if efDir in Flags then
        begin
          Full := JoinPath(APath, Name);
          if not IsExcluded(FConfig, Full) then
            PushFolder(Full, NewIdx);
        end;
      end;
    Dec(FBusy);
    if (FBusy = 0) and (FQueueCount = 0) then
      FWorkReady.SetEvent;
  finally
    FLock.Leave;
  end;
end;

procedure TScanner.Execute;
var
  Workers: array of TScanWorker;
  Order: TEntryList;
  Root: string;
  St: Stat;
  I: Integer;
begin
  FLock.Enter;
  try
    for Root in FConfig.Roots do
      if fpStat(PChar(Root), St) = 0 then
        PushFolder(Root, FIndex.Add(Root, -1, 0, St.st_mtime, [efDir]));
  finally
    FLock.Leave;
  end;

  SetLength(Workers, FConfig.ThreadCount);
  for I := 0 to High(Workers) do
    Workers[I] := TScanWorker.Create(Self);
  for I := 0 to High(Workers) do
  begin
    Workers[I].WaitFor;
    Workers[I].Free;
  end;

  FIndex.Finish;
  if not Terminated then
  begin
    // sort once by name, so the default (name-sorted) searches need no sort
    SetLength(Order, FIndex.Count);
    for I := 0 to High(Order) do
      Order[I] := I;
    SortEntries(FIndex, Order, scName, False);
    FIndex.SetNameOrder(Order);
  end;
  FFinished := True;
end;

end.
