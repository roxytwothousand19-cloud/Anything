{ Wildcard matching with '*' (any run of characters) and '?' (one character).

  Works on bytes: '?' matches one byte, so it does not match a single
  multi-byte UTF-8 character. '*' works fine with UTF-8. }
unit Wildcard;

{$mode objfpc}{$H+}

interface

function HasWildcards(const S: string): Boolean;
{ True if the whole of S matches APattern. }
function WildMatch(const APattern, S: string): Boolean;

implementation

function HasWildcards(const S: string): Boolean;
begin
  Result := (Pos('*', S) > 0) or (Pos('?', S) > 0);
end;

function WildMatch(const APattern, S: string): Boolean;
var
  P, T, StarP, StarT, PLen, TLen: Integer;
begin
  // Iterative matcher with single backtrack point: O(len(P) * len(S)) worst case.
  PLen := Length(APattern);
  TLen := Length(S);
  P := 1;
  T := 1;
  StarP := 0;
  StarT := 0;
  while T <= TLen do
  begin
    if (P <= PLen) and ((APattern[P] = '?') or (APattern[P] = S[T])) then
    begin
      Inc(P);
      Inc(T);
    end
    else if (P <= PLen) and (APattern[P] = '*') then
    begin
      StarP := P;
      StarT := T;
      Inc(P);
    end
    else if StarP > 0 then
    begin
      P := StarP + 1;
      Inc(StarT);
      T := StarT;
    end
    else
      Exit(False);
  end;
  while (P <= PLen) and (APattern[P] = '*') do
    Inc(P);
  Result := P > PLen;
end;

end.
