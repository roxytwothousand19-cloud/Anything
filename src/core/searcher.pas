{ Runs one search in a background thread so typing never blocks the GUI.

  The GUI starts a new TSearcher for every change of the search text and
  cancels the previous one. A searcher reads the index without locking; the
  GUI must make sure the index is not freed while a searcher still runs. }
unit Searcher;

{$mode objfpc}{$H+}

interface

uses
  Classes, FileIndex, SearchQuery, ResultSort;

type
  TSearcher = class(TThread)
  private
    FIndex: TFileIndex;
    FQuery: TQuery;
    FSortColumn: TSortColumn;
    FDescending: Boolean;
    FResults: TEntryList;
    FDone: Boolean;
    FCancelled: Boolean;
    FElapsedMs: Int64;
  protected
    procedure Execute; override;
  public
    constructor Create(AIndex: TFileIndex; const AText: string;
      ASortColumn: TSortColumn; ADescending: Boolean);
    destructor Destroy; override;
    { Stops the search as soon as possible and waits for the thread. }
    procedure Cancel;
    property Done: Boolean read FDone;
    property Results: TEntryList read FResults;
    property ElapsedMs: Int64 read FElapsedMs;
  end;

implementation

uses
  SysUtils;

constructor TSearcher.Create(AIndex: TFileIndex; const AText: string;
  ASortColumn: TSortColumn; ADescending: Boolean);
begin
  FIndex := AIndex;
  FQuery := TQuery.Create(AText);
  FSortColumn := ASortColumn;
  FDescending := ADescending;
  inherited Create(False);
end;

destructor TSearcher.Destroy;
begin
  Cancel;
  FQuery.Free;
  inherited Destroy;
end;

procedure TSearcher.Cancel;
begin
  FCancelled := True;
  Terminate;
  WaitFor;
end;

procedure TSearcher.Execute;
var
  I, Idx, N, Count: Int32;
  StartTick: QWord;
  Presorted, MatchAll: Boolean;
  Hits: array of Boolean;
begin
  StartTick := GetTickCount64;
  Count := FIndex.Count;
  MatchAll := FQuery.IsEmpty;
  Presorted := (FSortColumn = scName) and FIndex.HasNameOrder;
  SetLength(FResults, Count);
  N := 0;

  // 1. Filter in memory order (cache friendly). Mark hits, or collect them
  //    directly when they still need sorting anyway.
  if not MatchAll then
  begin
    if Presorted then
      SetLength(Hits, Count);
    for I := 0 to Count - 1 do
    begin
      if ((I and $FFFF) = 0) and Terminated then
        Exit;
      if FQuery.Matches(FIndex, I) then
        if Presorted then
          Hits[I] := True
        else
        begin
          FResults[N] := I;
          Inc(N);
        end;
    end;
  end;

  // 2. Name order is precomputed by the scanner: walking it yields the hits
  //    already sorted. Other columns are sorted afterwards.
  if Presorted then
    for I := 0 to Count - 1 do
    begin
      if FDescending then
        Idx := FIndex.NameOrderAt(Count - 1 - I)
      else
        Idx := FIndex.NameOrderAt(I);
      if MatchAll or Hits[Idx] then
      begin
        FResults[N] := Idx;
        Inc(N);
      end;
    end
  else if MatchAll then
  begin
    for I := 0 to Count - 1 do
      FResults[I] := I;
    N := Count;
  end;
  SetLength(FResults, N);

  if not Presorted then
    SortEntries(FIndex, FResults, FSortColumn, FDescending, @FCancelled);
  if Terminated then
    Exit;
  FElapsedMs := GetTickCount64 - StartTick;
  FDone := True;
end;

end.
