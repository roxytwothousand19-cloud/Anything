{ Platform-neutral base for live file-system watching.

  A watcher runs in its own thread and reports which indexed folders changed;
  it never touches the index entries itself. The GUI periodically takes the set
  of changed folders (TakeChanges) and lets IndexUpdater re-read them.

  When the watcher loses track (event queue overflow) it sets NeedsRescan; the
  only safe answer then is a full rescan.

  Platform implementations: FanotifyWatcher (Linux). CreateWatcher returns nil
  where live watching is not available. }
unit FsWatcher;

{$mode objfpc}{$H+}

interface

uses
  Classes, SyncObjs, FileIndex;

type
  TFsWatcher = class(TThread)
  private
    FLock: TCriticalSection;
    FChanged: array of Boolean;  // per entry index: folder needs a re-read
    FChangedList: TEntryList;
    FChangedCount: Integer;
    FLastChangeTick: QWord;
    FFirstChangeTick: QWord;
    FNeedsRescan: Boolean;
    FDescription: string;
    FReady: Boolean;
  protected
    FIndex: TFileIndex;
    { Called from the watcher thread when the content of a folder changed. }
    procedure FolderChanged(AFolder: Int32);
    procedure SetNeedsRescan;
    procedure SetDescription(const AText: string);
    procedure SetReady;
  public
    constructor Create(AIndex: TFileIndex);
    destructor Destroy; override;
    { Folders that changed since the last call; clears the set. GUI thread. }
    function TakeChanges: TEntryList;
    { True when changes are waiting and things have been quiet for AQuietMs
      (or changes have been waiting for AMaxWaitMs), so bursts are batched. }
    function ChangesPending(AQuietMs, AMaxWaitMs: QWord): Boolean;
    { Tells the watcher about a folder that IndexUpdater just added, so it is
      watched too. Called from the GUI thread while no search runs. }
    procedure FolderAdded(AFolder: Int32; const APath: string); virtual; abstract;
    function NeedsRescan: Boolean;
    { Human-readable state, e.g. 'live: fanotify per folder, 29,770 folders'. }
    function Description: string;
    { True once the initial setup (marks, folder ids) is complete. }
    property Ready: Boolean read FReady;
  end;

{ Creates the watcher for this platform, or nil if there is none. The watcher
  reads the index during its setup; the index must not change until Ready. }
function CreateWatcher(AIndex: TFileIndex): TFsWatcher;

implementation

uses
  SysUtils
  {$IFDEF LINUX}, FanotifyWatcher{$ENDIF};

function CreateWatcher(AIndex: TFileIndex): TFsWatcher;
begin
  {$IFDEF LINUX}
  Result := TFanotifyWatcher.Create(AIndex);
  {$ELSE}
  Result := nil;
  {$ENDIF}
end;

constructor TFsWatcher.Create(AIndex: TFileIndex);
begin
  FIndex := AIndex;
  FLock := TCriticalSection.Create;
  FDescription := 'live updates: starting...';
  inherited Create(False);
end;

destructor TFsWatcher.Destroy;
begin
  Terminate;
  WaitFor;
  FLock.Free;
  inherited Destroy;
end;

procedure TFsWatcher.FolderChanged(AFolder: Int32);
var
  Now: QWord;
begin
  FLock.Enter;
  try
    if AFolder >= Length(FChanged) then
      SetLength(FChanged, AFolder + AFolder div 2 + 1024);
    Now := GetTickCount64;
    if FChangedCount = 0 then
      FFirstChangeTick := Now;
    FLastChangeTick := Now;
    if FChanged[AFolder] then
      Exit;
    FChanged[AFolder] := True;
    if FChangedCount = Length(FChangedList) then
      SetLength(FChangedList, FChangedCount * 2 + 64);
    FChangedList[FChangedCount] := AFolder;
    Inc(FChangedCount);
  finally
    FLock.Leave;
  end;
end;

function TFsWatcher.TakeChanges: TEntryList;
var
  I: Integer;
begin
  FLock.Enter;
  try
    Result := Copy(FChangedList, 0, FChangedCount);
    for I := 0 to FChangedCount - 1 do
      FChanged[FChangedList[I]] := False;
    FChangedCount := 0;
  finally
    FLock.Leave;
  end;
end;

function TFsWatcher.ChangesPending(AQuietMs, AMaxWaitMs: QWord): Boolean;
var
  Now: QWord;
begin
  FLock.Enter;
  try
    Now := GetTickCount64;
    Result := (FChangedCount > 0) and ((Now - FLastChangeTick >= AQuietMs)
      or (Now - FFirstChangeTick >= AMaxWaitMs));
  finally
    FLock.Leave;
  end;
end;

procedure TFsWatcher.SetNeedsRescan;
begin
  FLock.Enter;
  FNeedsRescan := True;
  FLock.Leave;
end;

function TFsWatcher.NeedsRescan: Boolean;
begin
  FLock.Enter;
  Result := FNeedsRescan;
  FLock.Leave;
end;

procedure TFsWatcher.SetDescription(const AText: string);
begin
  FLock.Enter;
  FDescription := AText;
  FLock.Leave;
end;

function TFsWatcher.Description: string;
begin
  FLock.Enter;
  Result := FDescription;
  FLock.Leave;
end;

procedure TFsWatcher.SetReady;
begin
  FReady := True;
end;

end.
