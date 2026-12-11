{ Console test for the core units (no GUI): indexes the file system, then
  runs a few searches and checks the wildcard and query parser.
  Usage: coretest [root]   (default root: /) }
program coretest;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, FileIndex, ScanConfig, Scanner, Searcher, ResultSort, Wildcard,
  SearchQuery, FormatUtils, FsWatcher, IndexUpdater, BaseUnix;

var
  Failures: Integer = 0;

procedure Check(ACond: Boolean; const AWhat: string);
begin
  if not ACond then
  begin
    WriteLn('FAIL: ', AWhat);
    Inc(Failures);
  end;
end;

procedure TestWildcard;
begin
  Check(WildMatch('*.pas', 'main.pas'), '*.pas matches main.pas');
  Check(not WildMatch('*.pas', 'main.pas.bak'), '*.pas not main.pas.bak');
  Check(WildMatch('a?c', 'abc'), 'a?c matches abc');
  Check(not WildMatch('a?c', 'ac'), 'a?c not ac');
  Check(WildMatch('*a*b*', 'xxaxxbxx'), '*a*b*');
  Check(WildMatch('*', ''), '* matches empty');
  Check(not WildMatch('abc', 'abcd'), 'abc not abcd');
end;

procedure TestTokens;
var
  T: TStringArray;
begin
  T := SplitQueryTokens('foo "bar baz"  ext:pas');
  Check(Length(T) = 3, 'three tokens');
  if Length(T) = 3 then
    Check(T[1] = 'bar baz', 'quoted token');
end;

procedure TestQuery;
var
  Idx: TFileIndex;
  Q: TQuery;
  Root, Src, F1, F2, D1: Int32;
begin
  Idx := TFileIndex.Create;
  try
    Root := Idx.Add('/', -1, 0, 0, [efDir]);
    Src := Idx.Add('src', Root, 0, 0, [efDir]);
    F1 := Idx.Add('Main.pas', Src, 100, 0, []);
    F2 := Idx.Add('notes.txt', Root, 5, 0, []);
    D1 := Idx.Add('backup', Src, 0, 0, [efDir]);
    Check(Idx.FullPath(F1) = '/src/Main.pas', 'full path');
    Check(Idx.FolderPath(F1) = '/src', 'folder path');
    Check(Idx.FolderPath(F2) = '/', 'folder of root child');

    Q := TQuery.Create('main');
    Check(Q.Matches(Idx, F1) and not Q.Matches(Idx, F2), 'substring, case-insensitive');
    Q.Free;
    Q := TQuery.Create('ext:pas;txt !notes');
    Check(Q.Matches(Idx, F1) and not Q.Matches(Idx, F2), 'ext + negation');
    Q.Free;
    Q := TQuery.Create('path:src/');
    Check(Q.Matches(Idx, F1) and not Q.Matches(Idx, F2), 'path:');
    Q.Free;
    Q := TQuery.Create('folder:');
    Check(Q.Matches(Idx, D1) and not Q.Matches(Idx, F1), 'folder:');
    Q.Free;
    Q := TQuery.Create('*.PAS');
    Check(Q.Matches(Idx, F1) and not Q.Matches(Idx, F2), 'wildcard uppercase');
    Q.Free;
  finally
    Idx.Free;
  end;
end;

{ Finds a live entry by full path, -1 if absent. }
function FindPath(AIndex: TFileIndex; const APath: string): Int32;
var
  I: Int32;
begin
  for I := 0 to AIndex.Count - 1 do
    if not AIndex.IsDeleted(I) and (AIndex.FullPath(I) = APath) then
      Exit(I);
  Result := -1;
end;

procedure WriteFile(const APath, AText: string);
var
  F: TextFile;
begin
  AssignFile(F, APath);
  Rewrite(F);
  Write(F, AText);
  CloseFile(F);
end;

{ Waits for the watcher to report changes, then applies them. }
function Settle(AIndex: TFileIndex; W: TFsWatcher; const ACfg: TScanConfig): TUpdateStats;
var
  T0: QWord;
begin
  Result := Default(TUpdateStats);
  T0 := GetTickCount64;
  while not W.ChangesPending(150, 1000) and (GetTickCount64 - T0 < 3000) do
    Sleep(20);
  Result := ApplyChanges(AIndex, W.TakeChanges, ACfg, W);
end;

procedure CheckNameOrder(AIndex: TFileIndex);
var
  I, Live: Int32;
begin
  Live := 0;
  for I := 0 to AIndex.Count - 1 do
    if not AIndex.IsDeleted(I) then
      Inc(Live);
  Check(AIndex.NameOrderCount = Live, Format('name order has every live entry (%d/%d)',
    [AIndex.NameOrderCount, Live]));
  for I := 1 to AIndex.NameOrderCount - 1 do
    if CompareStr(AIndex.Entry(AIndex.NameOrderAt(I - 1))^.NameLower,
      AIndex.Entry(AIndex.NameOrderAt(I))^.NameLower) > 0 then
    begin
      Check(False, 'name order sorted');
      Exit;
    end;
end;

procedure TestLive(const ATmp: string);
var
  Cfg: TScanConfig;
  Sc: TScanner;
  Idx: TFileIndex;
  W: TFsWatcher;
  St: TUpdateStats;
  T0: QWord;
  R: string;
begin
  R := ATmp + '/anything-live';
  ExecuteProcess('/bin/rm', ['-rf', R]);
  ForceDirectories(R + '/a/b');
  WriteFile(R + '/a/one.txt', 'x');
  WriteFile(R + '/a/b/two.txt', 'x');

  Cfg := DefaultScanConfig;
  Cfg.Roots := [R];
  Sc := TScanner.Create(Cfg);
  Sc.WaitFor;
  Idx := Sc.TakeIndex;
  Sc.Free;
  W := CreateWatcher(Idx);
  if W = nil then
  begin
    WriteLn('Live test: no watcher on this platform');
    Idx.Free;
    Exit;
  end;
  try
    T0 := GetTickCount64;
    while not W.Ready and (GetTickCount64 - T0 < 5000) do
      Sleep(10);
    WriteLn('Live test: ', W.Description);
    Check(Pos('live:', W.Description) = 1, 'watcher active');

    WriteFile(R + '/a/new.txt', 'hello');
    St := Settle(Idx, W, Cfg);
    Check(FindPath(Idx, R + '/a/new.txt') >= 0, 'created file appears');
    WriteLn(Format('  create file:   +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    WriteFile(R + '/a/new.txt', 'hello world, longer');
    St := Settle(Idx, W, Cfg);
    Check(Idx.Entry(FindPath(Idx, R + '/a/new.txt'))^.Size = 19, 'size updated');
    WriteLn(Format('  modify file:   +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    // a whole tree moved in from outside the index arrives as one event
    ForceDirectories(ATmp + '/anything-outside/x/y');
    WriteFile(ATmp + '/anything-outside/x/y/deep.txt', 'x');
    RenameFile(ATmp + '/anything-outside/x', R + '/a/b/x');
    St := Settle(Idx, W, Cfg);
    Check(FindPath(Idx, R + '/a/b/x/y/deep.txt') >= 0, 'moved-in tree indexed');
    WriteLn(Format('  move tree in:  +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    // new folder must be watched too
    WriteFile(R + '/a/b/x/y/later.txt', 'x');
    St := Settle(Idx, W, Cfg);
    Check(FindPath(Idx, R + '/a/b/x/y/later.txt') >= 0, 'file in new folder appears');
    WriteLn(Format('  in new folder: +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    RenameFile(R + '/a/one.txt', R + '/a/b/renamed.txt');
    St := Settle(Idx, W, Cfg);
    Check((FindPath(Idx, R + '/a/one.txt') < 0)
      and (FindPath(Idx, R + '/a/b/renamed.txt') >= 0), 'rename across folders');
    WriteLn(Format('  rename:        +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    ExecuteProcess('/bin/rm', ['-rf', R + '/a/b']);
    St := Settle(Idx, W, Cfg);
    Check((FindPath(Idx, R + '/a/b') < 0) and (FindPath(Idx, R + '/a/b/x/y/deep.txt') < 0),
      'deleted tree gone');
    Check(FindPath(Idx, R + '/a/new.txt') >= 0, 'sibling kept');
    WriteLn(Format('  delete tree:   +%d -%d ~%d', [St.Added, St.Removed, St.Changed]));

    CheckNameOrder(Idx);
    Check(not W.NeedsRescan, 'no overflow');
  finally
    W.Free;
    Idx.Free;
    ExecuteProcess('/bin/rm', ['-rf', R, ATmp + '/anything-outside']);
  end;
end;

procedure RunSearch(AIndex: TFileIndex; const AText: string; ACol: TSortColumn);
var
  S: TSearcher;
  I: Integer;
begin
  S := TSearcher.Create(AIndex, AText, ACol, False);
  try
    S.WaitFor;
    Check(S.Done, 'search done: ' + AText);
    WriteLn(Format('  %-22s %10s results  %5d ms', ['"' + AText + '"',
      FormatCount(Length(S.Results)), S.ElapsedMs]));
    for I := 0 to High(S.Results) do
      if I >= 3 then Break
      else WriteLn('      ', AIndex.FullPath(S.Results[I]));
  finally
    S.Free;
  end;
end;

var
  Cfg: TScanConfig;
  Sc: TScanner;
  Idx: TFileIndex;
  W: TFsWatcher;
  T0: QWord;
begin
  TestWildcard;
  TestTokens;
  TestQuery;
  WriteLn('Unit tests: ', Failures, ' failure(s)');
  if GetEnvironmentVariable('TMPDIR') <> '' then
    TestLive(GetEnvironmentVariable('TMPDIR'))
  else
    TestLive('/tmp');
  WriteLn('After live test: ', Failures, ' failure(s)');

  Cfg := DefaultScanConfig;
  if ParamCount >= 1 then
    Cfg.Roots := [ParamStr(1)];
  WriteLn('Scanning ', Cfg.Roots[0], ' with ', Cfg.ThreadCount, ' threads...');
  T0 := GetTickCount64;
  Sc := TScanner.Create(Cfg);
  Sc.WaitFor;
  Idx := Sc.TakeIndex;
  Sc.Free;
  WriteLn(Format('Indexed %s entries (%s folders) in %.1f s',
    [FormatCount(Idx.Count), FormatCount(Idx.DirCount), (GetTickCount64 - T0) / 1000]));

  T0 := GetTickCount64;
  W := CreateWatcher(Idx);
  if W <> nil then
  begin
    while not W.Ready do
      Sleep(10);
    WriteLn(Format('Watcher ready in %.1f s: %s', [(GetTickCount64 - T0) / 1000, W.Description]));
    W.Free;
  end;

  RunSearch(Idx, '', scName);
  RunSearch(Idx, 'pascaloopyloop', scName);
  RunSearch(Idx, '*.lpi', scPath);
  RunSearch(Idx, 'ext:png;jpg', scSize);
  RunSearch(Idx, 'path:/usr/share !icons', scName);
  RunSearch(Idx, '', scModified);
  Idx.Free;

  if Failures > 0 then
    Halt(1);
end.
