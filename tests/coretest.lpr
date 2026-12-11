{ Console test for the core units (no GUI): indexes the file system, then
  runs a few searches and checks the wildcard and query parser.
  Usage: coretest [root]   (default root: /) }
program coretest;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, FileIndex, ScanConfig, Scanner, Searcher, ResultSort, Wildcard,
  SearchQuery, FormatUtils;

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
  T0: QWord;
begin
  TestWildcard;
  TestTokens;
  TestQuery;
  WriteLn('Unit tests: ', Failures, ' failure(s)');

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
