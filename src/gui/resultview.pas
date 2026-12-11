{ Shows search results in a TDrawGrid: icon + name, folder, size, modified.

  The grid is virtual: it only knows the number of rows, and DrawCell paints
  the visible cells straight from the index. TListView with OwnerData was
  replaced because its GTK2 widgetset leaks a pixbuf and logs GLib warnings
  for every painted icon (Lazarus 4.8, gtk2wscustomlistview.inc).

  Row 0 is the header (drawn by the grid from Columns); result N is row N + 1. }
unit ResultView;

{$mode objfpc}{$H+}

interface

uses
  Classes, Controls, Grids, Graphics, FileIndex;

const
  ColName = 0;
  ColFolder = 1;
  ColSize = 2;
  ColModified = 3;

type
  TResultView = class
  private
    FGrid: TDrawGrid;
    FIcons: TImageList;
    FIndex: TFileIndex;
    FResults: TEntryList;
    FTitles: array[ColName..ColModified] of string;
    procedure DrawCell(Sender: TObject; aCol, aRow: Integer; aRect: TRect;
      aState: TGridDrawState);
    procedure MouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
  public
    constructor Create(AGrid: TDrawGrid; AIcons: TImageList);
    { Shows new results. AKeepSelection: keep the selected entry selected and
      roughly in the same place (after sorting or a live update); otherwise
      jump back to the top (new search text). }
    procedure SetResults(AIndex: TFileIndex; const AResults: TEntryList;
      AKeepSelection: Boolean);
    procedure Clear;
    { Entry of the selected row, -1 if none. }
    function SelectedEntry: Int32;
    { Entry under a point in grid coordinates, -1 if none (or on the header). }
    function EntryAt(X, Y: Integer): Int32;
    procedure SelectFirst;
    function ResultCount: Integer;
    { Shows an arrow in the header of the sorted column. }
    procedure SetSortIndicator(ACol: Integer; ADescending: Boolean);
  end;

implementation

uses
  SysUtils, Math, FormatUtils, FileIcons;

constructor TResultView.Create(AGrid: TDrawGrid; AIcons: TImageList);
var
  I: Integer;
begin
  FGrid := AGrid;
  FIcons := AIcons;
  for I := ColName to ColModified do
    FTitles[I] := FGrid.Columns[I].Title.Caption;
  FGrid.OnDrawCell := @DrawCell;
  FGrid.OnMouseDown := @MouseDown;
  Clear;
end;

procedure TResultView.Clear;
begin
  FResults := nil;
  FGrid.RowCount := FGrid.FixedRows;
end;

function TResultView.ResultCount: Integer;
begin
  Result := Length(FResults);
end;

procedure TResultView.SetResults(AIndex: TFileIndex; const AResults: TEntryList;
  AKeepSelection: Boolean);
var
  Selected: Int32;
  Offset, I, NewPos: Integer;
begin
  Selected := -1;
  Offset := 0;
  if AKeepSelection then
  begin
    Selected := SelectedEntry;
    Offset := FGrid.Row - FGrid.TopRow;
  end;

  FIndex := AIndex;
  FResults := AResults;
  FGrid.RowCount := FGrid.FixedRows + Length(FResults);

  NewPos := -1;
  if Selected >= 0 then
    for I := 0 to High(FResults) do
      if FResults[I] = Selected then
      begin
        NewPos := I;
        Break;
      end;

  if Length(FResults) = 0 then
    Exit;
  if NewPos >= 0 then
  begin
    FGrid.Row := FGrid.FixedRows + NewPos;
    FGrid.TopRow := Max(FGrid.FixedRows, FGrid.Row - Offset);
  end
  else
  begin
    FGrid.Row := FGrid.FixedRows;
    FGrid.TopRow := FGrid.FixedRows;
  end;
  FGrid.Invalidate;
end;

function TResultView.SelectedEntry: Int32;
var
  Pos: Integer;
begin
  Pos := FGrid.Row - FGrid.FixedRows;
  if (FIndex = nil) or (Pos < 0) or (Pos >= Length(FResults)) then
    Result := -1
  else
    Result := FResults[Pos];
end;

function TResultView.EntryAt(X, Y: Integer): Int32;
var
  C, R, Pos: Integer;
begin
  Result := -1;
  FGrid.MouseToCell(X, Y, C, R);
  Pos := R - FGrid.FixedRows;
  if (FIndex <> nil) and (Pos >= 0) and (Pos < Length(FResults)) then
    Result := FResults[Pos];
end;

procedure TResultView.SelectFirst;
begin
  if Length(FResults) > 0 then
    FGrid.Row := FGrid.FixedRows;
end;

procedure TResultView.SetSortIndicator(ACol: Integer; ADescending: Boolean);
var
  I: Integer;
begin
  for I := ColName to ColModified do
    if I = ACol then
    begin
      if ADescending then
        FGrid.Columns[I].Title.Caption := FTitles[I] + ' ▼'
      else
        FGrid.Columns[I].Title.Caption := FTitles[I] + ' ▲';
    end
    else
      FGrid.Columns[I].Title.Caption := FTitles[I];
end;

procedure TResultView.MouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  C, R: Integer;
begin
  // right click selects the row first, so the popup menu acts on it
  if Button = mbRight then
  begin
    FGrid.MouseToCell(X, Y, C, R);
    if (R >= FGrid.FixedRows) and (R < FGrid.RowCount) then
      FGrid.Row := R;
  end;
end;

procedure TResultView.DrawCell(Sender: TObject; aCol, aRow: Integer;
  aRect: TRect; aState: TGridDrawState);
var
  Pos, Pad, IconSize, Icon: Integer;
  Idx: Int32;
  E: PFileEntry;
  C: TCanvas;
  TS: TTextStyle;
  S: string;
  R: TRect;
begin
  // header and background are drawn by the grid (PrepareCanvas has already
  // set the colours for selected and normal rows)
  if aRow < FGrid.FixedRows then
    Exit;
  Pos := aRow - FGrid.FixedRows;
  if (FIndex = nil) or (Pos >= Length(FResults)) then
    Exit;
  Idx := FResults[Pos];
  E := FIndex.Entry(Idx);
  C := FGrid.Canvas;

  TS := C.TextStyle;
  TS.Layout := tlCenter;
  TS.SingleLine := True;
  TS.EndEllipsis := True;
  TS.Clipping := True;
  TS.Opaque := False;
  TS.Alignment := taLeftJustify;

  Pad := FGrid.Scale96ToForm(4);
  R := aRect;
  Inc(R.Left, Pad);
  Dec(R.Right, Pad);

  case aCol of
    ColName:
      begin
        IconSize := FGrid.Scale96ToForm(16);
        if efDir in E^.Flags then
          Icon := IconFolder
        else
          Icon := IconFile;
        FIcons.DrawForPPI(C, R.Left, R.Top + (R.Height - IconSize) div 2, Icon,
          16, FGrid.Font.PixelsPerInch, FGrid.GetCanvasScaleFactor);
        Inc(R.Left, IconSize + Pad);
        S := E^.Name;
      end;
    ColFolder:
      S := FIndex.FolderPath(Idx);
    ColSize:
      begin
        TS.Alignment := taRightJustify;
        if efDir in E^.Flags then
          S := ''
        else
          S := FormatSize(E^.Size);
      end;
    ColModified:
      S := FormatUnixTime(E^.MTime);
  else
    S := '';
  end;
  C.TextRect(R, R.Left, R.Top, S, TS);
end;

end.
