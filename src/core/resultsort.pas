{ Sorts a list of entry indexes by one of the result columns, and keeps the
  index's precomputed name order up to date during live updates.

  Uses a merge sort, so equal items keep their order and the worst case stays
  O(n log n) even for millions of results. }
unit ResultSort;

{$mode objfpc}{$H+}

interface

uses
  FileIndex;

type
  TSortColumn = (scName, scPath, scSize, scModified);

procedure SortEntries(AIndex: TFileIndex; var AList: TEntryList;
  AColumn: TSortColumn; ADescending: Boolean; const ACancelled: PBoolean = nil);

{ Returns the index's name order with AAdded (unsorted) merged in and every
  entry flagged as deleted left out. O(n + k log k). }
function MergeIntoNameOrder(AIndex: TFileIndex; AAdded: TEntryList): TEntryList;

implementation

uses
  SysUtils;

type
  TSorter = class
    Index: TFileIndex;
    Column: TSortColumn;
    Descending: Boolean;
    Paths: array of string;   // only filled for scPath, indexed by entry
    Cancelled: PBoolean;
    function Compare(A, B: Int32): Integer;
    procedure MergeSort(var AList, ATmp: TEntryList; ALo, AHi: Integer);
  end;

function CompareInt64(A, B: Int64): Integer; inline;
begin
  if A < B then
    Result := -1
  else if A > B then
    Result := 1
  else
    Result := 0;
end;

function TSorter.Compare(A, B: Int32): Integer;
var
  EA, EB: PFileEntry;
begin
  EA := Index.Entry(A);
  EB := Index.Entry(B);
  case Column of
    scName: Result := CompareStr(EA^.NameLower, EB^.NameLower);
    scPath: Result := CompareStr(Paths[A], Paths[B]);
    scSize: Result := CompareInt64(EA^.Size, EB^.Size);
    scModified: Result := CompareInt64(EA^.MTime, EB^.MTime);
  end;
  // folders before files, then by name, as a stable tie-break
  if Result = 0 then
    Result := Ord(efDir in EB^.Flags) - Ord(efDir in EA^.Flags);
  if (Result = 0) and (Column <> scName) then
    Result := CompareStr(EA^.NameLower, EB^.NameLower);
  if Descending then
    Result := -Result;
end;

procedure TSorter.MergeSort(var AList, ATmp: TEntryList; ALo, AHi: Integer);
var
  Mid, I, J, K: Integer;
begin
  if AHi - ALo < 1 then
    Exit;
  if (Cancelled <> nil) and Cancelled^ then
    Exit;
  Mid := (ALo + AHi) div 2;
  MergeSort(AList, ATmp, ALo, Mid);
  MergeSort(AList, ATmp, Mid + 1, AHi);
  if Compare(AList[Mid], AList[Mid + 1]) <= 0 then
    Exit;  // already in order
  I := ALo;
  J := Mid + 1;
  K := ALo;
  while (I <= Mid) and (J <= AHi) do
  begin
    if Compare(AList[I], AList[J]) <= 0 then
    begin
      ATmp[K] := AList[I];
      Inc(I);
    end
    else
    begin
      ATmp[K] := AList[J];
      Inc(J);
    end;
    Inc(K);
  end;
  while I <= Mid do
  begin
    ATmp[K] := AList[I];
    Inc(I);
    Inc(K);
  end;
  while J <= AHi do
  begin
    ATmp[K] := AList[J];
    Inc(J);
    Inc(K);
  end;
  for K := ALo to AHi do
    AList[K] := ATmp[K];
end;

procedure SortEntries(AIndex: TFileIndex; var AList: TEntryList;
  AColumn: TSortColumn; ADescending: Boolean; const ACancelled: PBoolean);
var
  S: TSorter;
  Tmp: TEntryList;
  I: Integer;
begin
  if Length(AList) < 2 then
    Exit;
  S := TSorter.Create;
  try
    S.Index := AIndex;
    S.Column := AColumn;
    S.Descending := ADescending;
    S.Cancelled := ACancelled;
    if AColumn = scPath then
    begin
      // building paths once is far cheaper than inside every comparison
      SetLength(S.Paths, AIndex.Count);
      for I := 0 to High(AList) do
        S.Paths[AList[I]] := AIndex.FolderPath(AList[I]);
    end;
    SetLength(Tmp, Length(AList));
    S.MergeSort(AList, Tmp, 0, High(AList));
  finally
    S.Free;
  end;
end;

function MergeIntoNameOrder(AIndex: TFileIndex; AAdded: TEntryList): TEntryList;
var
  S: TSorter;
  Old: TEntryList;
  I, J, N: Integer;

  procedure Put(AEntry: Int32);
  begin
    if not AIndex.IsDeleted(AEntry) then
    begin
      Result[N] := AEntry;
      Inc(N);
    end;
  end;

begin
  Result := nil;
  SortEntries(AIndex, AAdded, scName, False);
  Old := AIndex.NameOrder;
  SetLength(Result, Length(Old) + Length(AAdded));
  N := 0;
  I := 0;
  J := 0;
  S := TSorter.Create;
  try
    S.Index := AIndex;
    S.Column := scName;
    while (I < Length(Old)) and (J < Length(AAdded)) do
      if S.Compare(Old[I], AAdded[J]) <= 0 then
      begin
        Put(Old[I]);
        Inc(I);
      end
      else
      begin
        Put(AAdded[J]);
        Inc(J);
      end;
  finally
    S.Free;
  end;
  while I < Length(Old) do
  begin
    Put(Old[I]);
    Inc(I);
  end;
  while J < Length(AAdded) do
  begin
    Put(AAdded[J]);
    Inc(J);
  end;
  SetLength(Result, N);
end;

end.
