{ Main window: search box on top, virtual result list, status bar.

  The form only coordinates. Scanning, searching, sorting and watching all run
  in background threads (Scanner, Searcher, FsWatcher); a timer polls them, so
  no thread ever calls into the GUI. Live changes are applied here, on the GUI
  thread, by IndexUpdater after the running search has been stopped. }
unit MainWindow;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, ComCtrls, StdCtrls, ExtCtrls, Menus,
  FileIndex, ScanConfig, Scanner, Searcher, ResultSort, FsWatcher;

type

  { TMainForm }

  TMainForm = class(TForm)
    EditSearch: TEdit;
    ListResults: TListView;
    MenuOpen: TMenuItem;
    MenuOpenFolder: TMenuItem;
    MenuCopyPath: TMenuItem;
    MenuSep: TMenuItem;
    MenuRescan: TMenuItem;
    PopupResults: TPopupMenu;
    StatusBar: TStatusBar;
    TimerPoll: TTimer;
    procedure EditSearchChange(Sender: TObject);
    procedure EditSearchKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ListResultsColumnClick(Sender: TObject; Column: TListColumn);
    procedure ListResultsData(Sender: TObject; Item: TListItem);
    procedure ListResultsDblClick(Sender: TObject);
    procedure ListResultsKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure MenuCopyPathClick(Sender: TObject);
    procedure MenuOpenClick(Sender: TObject);
    procedure MenuOpenFolderClick(Sender: TObject);
    procedure MenuRescanClick(Sender: TObject);
    procedure TimerPollTimer(Sender: TObject);
  private
    FIndex: TFileIndex;
    FScanner: TScanner;
    FSearcher: TSearcher;
    FWatcher: TFsWatcher;
    FConfig: TScanConfig;
    FResultText: string;
    FIcons: TImageList;
    FUpdateText: string;
    FResults: TEntryList;
    FSortColumn: TSortColumn;
    FSortDescending: Boolean;
    FScanStart: QWord;
    procedure StartScan;
    procedure StartSearch;
    procedure StopSearch;
    procedure StopWatcher;
    procedure ApplyLiveChanges;
    procedure ShowResults;
    procedure UpdateStatus;
    function SelectedEntry: Int32;
    procedure SetStatus(const AText: string);
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

uses
  LCLType, LCLIntf, Clipbrd, FormatUtils, IndexUpdater, FileIcons;

const
  // batch bursts of file-system events: apply once things are quiet for
  // QuietMs, but never let changes wait longer than MaxWaitMs
  QuietMs = 300;
  MaxWaitMs = 2000;

const
  ColumnSort: array[0..3] of TSortColumn = (scName, scPath, scSize, scModified);

{ TMainForm }

procedure TMainForm.FormCreate(Sender: TObject);
begin
  FSortColumn := scName;
  FConfig := DefaultScanConfig;
  FIcons := CreateFileIcons(Self);
  ListResults.SmallImages := FIcons;
  StartScan;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
begin
  StopSearch;
  StopWatcher;
  FreeAndNil(FScanner);
  FreeAndNil(FIndex);
end;

procedure TMainForm.StartScan;
begin
  if FScanner <> nil then
    Exit;
  StopWatcher;  // it reads the index that is about to be replaced
  FScanStart := GetTickCount64;
  FUpdateText := '';
  FScanner := TScanner.Create(FConfig);
  TimerPoll.Enabled := True;
end;

procedure TMainForm.StopSearch;
begin
  if FSearcher <> nil then
  begin
    FSearcher.Cancel;
    FreeAndNil(FSearcher);
  end;
end;

procedure TMainForm.StopWatcher;
begin
  FreeAndNil(FWatcher);
end;

procedure TMainForm.ApplyLiveChanges;
var
  Stats: TUpdateStats;
  Folders: TEntryList;
begin
  Folders := FWatcher.TakeChanges;
  StopSearch;  // the index is about to change
  Stats := ApplyChanges(FIndex, Folders, FConfig, FWatcher);
  if (Stats.Added > 0) or (Stats.Removed > 0) or (Stats.Changed > 0) then
    FUpdateText := Format('bijgewerkt %s: +%d  -%d  ~%d',
      [FormatDateTime('hh:nn:ss', Now), Stats.Added, Stats.Removed, Stats.Changed]);
  StartSearch;
end;

procedure TMainForm.StartSearch;
begin
  StopSearch;
  if FIndex = nil then
    Exit;
  FSearcher := TSearcher.Create(FIndex, EditSearch.Text, FSortColumn, FSortDescending);
  TimerPoll.Enabled := True;
end;

procedure TMainForm.TimerPollTimer(Sender: TObject);
var
  NewIndex: TFileIndex;
begin
  if FScanner <> nil then
  begin
    if FScanner.Finished then
    begin
      NewIndex := FScanner.TakeIndex;
      FreeAndNil(FScanner);
      // the old index may still be in use by a running search
      StopSearch;
      FResults := nil;
      ListResults.Items.Count := 0;
      FIndex.Free;
      FIndex := NewIndex;
      FResultText := Format('index klaar in %.1f s', [(GetTickCount64 - FScanStart) / 1000]);
      FWatcher := CreateWatcher(FIndex);
      StartSearch;
    end
    else
      SetStatus(Format('Indexeren... %s items', [FormatCount(FScanner.EntryCount)]));
  end;

  if (FWatcher <> nil) and FWatcher.Ready then
  begin
    if FWatcher.NeedsRescan then
    begin
      // events were lost: the index can no longer be trusted
      StartScan;
      Exit;
    end;
    if FWatcher.ChangesPending(QuietMs, MaxWaitMs) then
      ApplyLiveChanges;
  end;

  if (FSearcher <> nil) and FSearcher.Done then
  begin
    FResults := FSearcher.Results;
    FResultText := Format('%s resultaten (%d ms)',
      [FormatCount(Length(FResults)), FSearcher.ElapsedMs]);
    FreeAndNil(FSearcher);
    ShowResults;
  end;

  if (FScanner = nil) and (FIndex <> nil) then
    UpdateStatus;
  TimerPoll.Enabled := (FScanner <> nil) or (FSearcher <> nil) or (FWatcher <> nil);
end;

procedure TMainForm.UpdateStatus;
var
  S: string;
begin
  S := FResultText + '  -  ' + FormatCount(FIndex.LiveCount) + ' items';
  if FWatcher <> nil then
    S := S + '  -  ' + FWatcher.Description
  else
    S := S + '  -  niet live (F5 = opnieuw indexeren)';
  if FUpdateText <> '' then
    S := S + '  -  ' + FUpdateText;
  SetStatus(S);
end;

procedure TMainForm.ShowResults;
begin
  ListResults.Items.BeginUpdate;
  try
    ListResults.Items.Count := Length(FResults);
  finally
    ListResults.Items.EndUpdate;
  end;
  ListResults.Invalidate;
end;

procedure TMainForm.ListResultsData(Sender: TObject; Item: TListItem);
var
  Idx: Int32;
  E: PFileEntry;
begin
  if (FIndex = nil) or (Item.Index >= Length(FResults)) then
    Exit;
  Idx := FResults[Item.Index];
  E := FIndex.Entry(Idx);
  Item.Caption := E^.Name;
  if efDir in E^.Flags then
    Item.ImageIndex := IconFolder
  else
    Item.ImageIndex := IconFile;
  Item.SubItems.Add(FIndex.FolderPath(Idx));
  if efDir in E^.Flags then
    Item.SubItems.Add('')
  else
    Item.SubItems.Add(FormatSize(E^.Size));
  Item.SubItems.Add(FormatUnixTime(E^.MTime));
end;

procedure TMainForm.ListResultsColumnClick(Sender: TObject; Column: TListColumn);
var
  NewCol: TSortColumn;
begin
  NewCol := ColumnSort[Column.Index];
  if NewCol = FSortColumn then
    FSortDescending := not FSortDescending
  else
  begin
    FSortColumn := NewCol;
    // sizes and dates: largest / newest first is usually what you want
    FSortDescending := NewCol in [scSize, scModified];
  end;
  StartSearch;
end;

procedure TMainForm.EditSearchChange(Sender: TObject);
begin
  StartSearch;
end;

procedure TMainForm.EditSearchKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  if (Key = VK_DOWN) and (ListResults.Items.Count > 0) then
  begin
    ListResults.SetFocus;
    if ListResults.ItemIndex < 0 then
      ListResults.ItemIndex := 0;
    Key := 0;
  end;
end;

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_F5 then
  begin
    MenuRescanClick(nil);
    Key := 0;
  end
  else if Key = VK_ESCAPE then
  begin
    EditSearch.SetFocus;
    EditSearch.SelectAll;
    Key := 0;
  end;
end;

procedure TMainForm.ListResultsKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    if ssCtrl in Shift then
      MenuOpenFolderClick(nil)
    else
      MenuOpenClick(nil);
    Key := 0;
  end;
end;

procedure TMainForm.ListResultsDblClick(Sender: TObject);
begin
  MenuOpenClick(nil);
end;

function TMainForm.SelectedEntry: Int32;
begin
  if (FIndex = nil) or (ListResults.ItemIndex < 0)
    or (ListResults.ItemIndex >= Length(FResults)) then
    Result := -1
  else
    Result := FResults[ListResults.ItemIndex];
end;

procedure TMainForm.MenuOpenClick(Sender: TObject);
var
  Idx: Int32;
begin
  Idx := SelectedEntry;
  if Idx >= 0 then
    OpenDocument(FIndex.FullPath(Idx));
end;

procedure TMainForm.MenuOpenFolderClick(Sender: TObject);
var
  Idx: Int32;
begin
  Idx := SelectedEntry;
  if Idx >= 0 then
    OpenDocument(FIndex.FolderPath(Idx));
end;

procedure TMainForm.MenuCopyPathClick(Sender: TObject);
var
  Idx: Int32;
begin
  Idx := SelectedEntry;
  if Idx >= 0 then
    Clipboard.AsText := FIndex.FullPath(Idx);
end;

procedure TMainForm.MenuRescanClick(Sender: TObject);
begin
  StartScan;
end;

procedure TMainForm.SetStatus(const AText: string);
begin
  if StatusBar.SimpleText <> AText then
    StatusBar.SimpleText := AText;
end;

end.
