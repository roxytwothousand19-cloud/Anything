program anything;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,   { must come first: scanning and searching use threads }
  {$ENDIF}
  Interfaces, Forms, MainWindow;

{$R *.res}

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Title := 'Anything';
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
