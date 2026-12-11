{ Formatting of sizes, dates and counts for display. }
unit FormatUtils;

{$mode objfpc}{$H+}

interface

function FormatSize(ABytes: Int64): string;
function FormatUnixTime(AUnixTime: Int64): string;
function FormatCount(ACount: Int64): string;

implementation

uses
  SysUtils, DateUtils;

function FormatSize(ABytes: Int64): string;
const
  Units: array[0..4] of string = ('B', 'KB', 'MB', 'GB', 'TB');
var
  V: Double;
  U: Integer;
begin
  if ABytes < 1024 then
    Exit(IntToStr(ABytes) + ' B');
  V := ABytes;
  U := 0;
  while (V >= 1024) and (U < High(Units)) do
  begin
    V := V / 1024;
    Inc(U);
  end;
  if V < 10 then
    Result := FormatFloat('0.0', V) + ' ' + Units[U]
  else
    Result := FormatFloat('0', V) + ' ' + Units[U];
end;

function FormatUnixTime(AUnixTime: Int64): string;
begin
  Result := FormatDateTime('yyyy-mm-dd hh:nn', UnixToDateTime(AUnixTime, False));
end;

function FormatCount(ACount: Int64): string;
begin
  Result := FormatFloat('#,##0', ACount);
end;

end.
