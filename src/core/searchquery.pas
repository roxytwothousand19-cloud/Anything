{ Parses a search string and tests index entries against it.

  Syntax (case-insensitive, all terms must match):
    word          name contains "word"
    *.pas  a?c    name matches the wildcard pattern (whole name)
    "two words"   quoted text is one term, spaces included
    !word         negation: name must NOT match
    ext:pas;lfm   extension is one of the listed ones
    path:src/gui  full path contains the text (slower: builds the path)
    file:         only files
    folder:       only folders
  A term containing '/' is treated as path: automatically. }
unit SearchQuery;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, FileIndex;

type
  TTermKind = (tkNameContains, tkNameWildcard, tkPathContains, tkPathWildcard,
    tkExtension, tkFilesOnly, tkFoldersOnly);

  TTerm = record
    Kind: TTermKind;
    Text: string;              // lowercase
    Extensions: array of string; // for tkExtension, lowercase, without '.'
    Negate: Boolean;
  end;

  TQuery = class
  private
    FTerms: array of TTerm;
    FNeedsPath: Boolean;
    procedure AddTerm(const ARaw: string);
  public
    constructor Create(const AText: string);
    function Matches(AIndex: TFileIndex; AEntry: Int32): Boolean;
    function IsEmpty: Boolean;
  end;

{ Splits on spaces, keeping "quoted parts" together (quotes removed). }
function SplitQueryTokens(const AText: string): TStringArray;

implementation

uses
  StrUtils, LazUTF8, Wildcard;


function SplitQueryTokens(const AText: string): TStringArray;
var
  I, N: Integer;
  Cur: string;
  InQuote: Boolean;

  procedure Flush;
  begin
    if Cur <> '' then
    begin
      SetLength(Result, N + 1);
      Result[N] := Cur;
      Inc(N);
      Cur := '';
    end;
  end;

begin
  Result := nil;
  N := 0;
  Cur := '';
  InQuote := False;
  for I := 1 to Length(AText) do
    case AText[I] of
      '"': InQuote := not InQuote;
      ' ', #9:
        if InQuote then
          Cur := Cur + AText[I]
        else
          Flush;
    else
      Cur := Cur + AText[I];
    end;
  Flush;
end;

{ 'pas;.lfm,txt' -> ['pas', 'lfm', 'txt'] }
function SplitExtensions(const AList: string): TStringArray;
var
  I, N: Integer;
  Cur: string;
begin
  Result := nil;
  N := 0;
  Cur := '';
  for I := 1 to Length(AList) + 1 do
    if (I > Length(AList)) or (AList[I] in [';', ',']) then
    begin
      if (Cur <> '') and (Cur[1] = '.') then
        Delete(Cur, 1, 1);
      if Cur <> '' then
      begin
        SetLength(Result, N + 1);
        Result[N] := Cur;
        Inc(N);
      end;
      Cur := '';
    end
    else
      Cur := Cur + AList[I];
end;

{ True if ALowerName ends with '.' + AExt (and is not just a hidden-file
  name like ".bashrc" for ext "bashrc"). Allocation free. }
function HasExtension(const ALowerName, AExt: string): Boolean;
var
  NL, EL: Integer;
begin
  NL := Length(ALowerName);
  EL := Length(AExt);
  Result := (NL > EL + 1) and (ALowerName[NL - EL] = '.')
    and (CompareByte(ALowerName[NL - EL + 1], AExt[1], EL) = 0);
end;

{ TQuery }

constructor TQuery.Create(const AText: string);
var
  Tok: string;
begin
  for Tok in SplitQueryTokens(AText) do
    AddTerm(Tok);
end;

procedure TQuery.AddTerm(const ARaw: string);
var
  T: TTerm;
  S: string;
begin
  S := UTF8LowerCase(ARaw);
  T := Default(TTerm);
  if (S <> '') and (S[1] = '!') then
  begin
    T.Negate := True;
    Delete(S, 1, 1);
  end;
  if S = '' then
    Exit;

  if S = 'file:' then
    T.Kind := tkFilesOnly
  else if S = 'folder:' then
    T.Kind := tkFoldersOnly
  else if AnsiStartsStr('ext:', S) then
  begin
    T.Kind := tkExtension;
    T.Extensions := SplitExtensions(Copy(S, 5, MaxInt));
  end
  else
  begin
    if AnsiStartsStr('path:', S) then
    begin
      Delete(S, 1, 5);
      T.Kind := tkPathContains;
    end
    else if Pos('/', S) > 0 then
      T.Kind := tkPathContains
    else
      T.Kind := tkNameContains;
    if S = '' then
      Exit;
    if HasWildcards(S) then
    begin
      if T.Kind = tkPathContains then
        T.Kind := tkPathWildcard
      else
        T.Kind := tkNameWildcard;
    end;
    T.Text := S;
  end;

  if T.Kind in [tkPathContains, tkPathWildcard] then
    FNeedsPath := True;
  SetLength(FTerms, Length(FTerms) + 1);
  FTerms[High(FTerms)] := T;
end;

function TQuery.IsEmpty: Boolean;
begin
  Result := Length(FTerms) = 0;
end;

function TQuery.Matches(AIndex: TFileIndex; AEntry: Int32): Boolean;
var
  E: PFileEntry;
  PathLower, X: string;
  I: Integer;
  Hit: Boolean;
begin
  E := AIndex.Entry(AEntry);
  if FNeedsPath then
    PathLower := AIndex.FullPathLower(AEntry)
  else
    PathLower := '';

  for I := 0 to High(FTerms) do
  begin
    with FTerms[I] do
    begin
      case Kind of
        tkNameContains: Hit := Pos(Text, E^.NameLower) > 0;
        tkNameWildcard: Hit := WildMatch(Text, E^.NameLower);
        tkPathContains: Hit := Pos(Text, PathLower) > 0;
        tkPathWildcard: Hit := WildMatch('*' + Text + '*', PathLower);
        tkFilesOnly: Hit := not (efDir in E^.Flags);
        tkFoldersOnly: Hit := efDir in E^.Flags;
        tkExtension:
          begin
            Hit := False;
            if not (efDir in E^.Flags) then
              for X in Extensions do
                if HasExtension(E^.NameLower, X) then
                begin
                  Hit := True;
                  Break;
                end;
          end;
      end;
      if Hit = Negate then
        Exit(False);
    end;
  end;
  Result := True;
end;

end.
