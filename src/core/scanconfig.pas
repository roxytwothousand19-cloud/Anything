{ What to index: the root folders and the folders to skip.

  The defaults leave out virtual and system file systems that contain no real
  files (/proc, /sys, ...) and, on macOS, the duplicate view of the data volume
  under /System/Volumes. }
unit ScanConfig;

{$mode objfpc}{$H+}

interface

type
  TScanConfig = record
    Roots: array of string;
    Excludes: array of string;  // exact folder paths, without trailing '/'
    ThreadCount: Integer;
  end;

function DefaultScanConfig: TScanConfig;
function IsExcluded(const AConfig: TScanConfig; const APath: string): Boolean;

implementation

uses
  Classes;

function DefaultScanConfig: TScanConfig;
begin
  Result.Roots := ['/'];
  {$IFDEF DARWIN}
  Result.Excludes := ['/dev', '/System/Volumes', '/private/var/vm',
    '/private/var/db/uuidtext', '/.Spotlight-V100', '/.fseventsd'];
  {$ELSE}
  Result.Excludes := ['/proc', '/sys', '/dev', '/run', '/snap',
    '/var/lib/docker', '/var/lib/snapd'];
  {$ENDIF}
  { Scanning is mostly waiting for the disk, so more threads than cores helps,
    but beyond ~8 the gain is small. }
  Result.ThreadCount := TThread.ProcessorCount;
  if Result.ThreadCount < 4 then
    Result.ThreadCount := 4
  else if Result.ThreadCount > 8 then
    Result.ThreadCount := 8;
end;

function IsExcluded(const AConfig: TScanConfig; const APath: string): Boolean;
var
  S: string;
begin
  for S in AConfig.Excludes do
    if S = APath then
      Exit(True);
  Result := False;
end;

end.
