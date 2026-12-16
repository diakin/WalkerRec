{ WalkerRec - запись звука, который играет компьютер, в MP3 и проигрыватель WAV, MP3, OGG, FLAC.

  WalkerRec (11.12.2026), Lazarus (Free Pascal + LCL), Windows 7 и новее, 64 бита. Описание -
  README.md рядом, раздел 102 DEVELOPMENT.md. Сборка: build.sh (Linux, без lazbuild) или
  walkerrec.lpi в Lazarus (64-битном). }
program walkerrec;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, ccrt, mainform;

{$R walkerrec_res.res} { the icon and the manifest: walkerrec.rc, compiled by build.sh (windres) }

begin
  MaskFloatExceptions;
  RequireDerivedFormResource := False;
  Application.Title := 'WalkerRec';
  Application.Scaled := True;
  Application.Initialize;
  { CreateForm makes the window Application.MainForm: closing it ends the program. With
    TMainWindow.Create(Application) MainForm stayed nil, and after the cross the process stayed
    in memory without a window (11.12.2026). }
  Application.CreateForm(TMainWindow, MainWindow);
  Application.Run;
end.
