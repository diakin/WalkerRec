{ mainform - WalkerRec (11.12.2026): the window - files and folders, the player, the recording.

  The controls are created in code (as in walker/panel), so the form has no .lfm. }
unit mainform;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Graphics, Dialogs,
  LCLType, audiotools, audiocodecs, recorder, loopback, player;

type
  TMainWindow = class(TForm)
  private
    { navigation }
    FPanelTop: TPanel;
    FButtonUp, FButtonAppDir, FButtonMusic, FButtonRefresh: TButton;
    FEditPath: TEdit;
    FList: TListView;
    { player }
    FPanelPlay: TPanel;
    FLabelTrack, FLabelTime, FLabelVolume: TLabel;
    FTrackPos, FTrackVolume: TTrackBar;
    FButtonStart, FButtonPause, FButtonStop, FButtonBegin, FButtonEnd: TButton;
    FCheckQueue: TCheckBox;
    { recording }
    FPanelRec: TGroupBox;
    FButtonRecord, FButtonRecStop: TButton;
    FCheckSound, FCheckContinuous, FCheckMono: TCheckBox;
    FLabelThreshold, FLabelLevel, FLabelRecStatus, FLabelBitrate, FLabelDevice: TLabel;
    FTrackThreshold: TTrackBar;
    FComboBitrate, FComboDevice: TComboBox;
    FLevel: TProgressBar;
    FTimer: TTimer;

    FFolder: string;       { '' - the list of drives }
    FPlayer: TAudioPlayer;
    FCapture: TLoopbackCapture;
    FDevices: TRenderDevices;
    FQueue: TStringList;
    FQueueIndex: Integer;
    FHandledSerial: Integer;
    FUpdatingTrack, FSeeking: Boolean;
    FFilesDone: Integer;
    FLastTotal: Int64;
    FLastRate: Integer;

    function Px(value: Integer): Integer;
    function MakeButton(host: TWinControl; const title: string; handler: TNotifyEvent): TButton;
    procedure CreateControls;
    procedure LayoutControls(Sender: TObject);
    procedure ShowFolder(const folder: string; const selectName: string = '');
    procedure OpenItem(item: TListItem);
    procedure BuildQueue;
    procedure PlayFile(const fileName: string);
    procedure PlayQueueIndex(index: Integer);
    procedure StopRecording(const reason: string);
    function SelectedAudioFile: string;
    function RecordFolder: string;

    procedure ButtonUpClick(Sender: TObject);
    procedure ButtonAppDirClick(Sender: TObject);
    procedure ButtonMusicClick(Sender: TObject);
    procedure ButtonRefreshClick(Sender: TObject);
    procedure EditPathKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ListDblClick(Sender: TObject);
    procedure ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ButtonStartClick(Sender: TObject);
    procedure ButtonPauseClick(Sender: TObject);
    procedure ButtonStopClick(Sender: TObject);
    procedure ButtonBeginClick(Sender: TObject);
    procedure ButtonEndClick(Sender: TObject);
    procedure TrackPosMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure TrackPosMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure TrackPosChange(Sender: TObject);
    procedure TrackVolumeChange(Sender: TObject);
    procedure TrackThresholdChange(Sender: TObject);
    procedure CheckSoundChange(Sender: TObject);
    procedure ButtonRecordClick(Sender: TObject);
    procedure ButtonRecStopClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure WindowClose(Sender: TObject; var CloseAction: TCloseAction);
  public
    constructor Create(TheOwner: TComponent); override;
    destructor Destroy; override;
  end;

var
  MainWindow: TMainWindow;

function MusicFolder: string;
function ProgramFolder: string;

implementation

const
  CSIDL_MYMUSIC = 13;
  APP_TITLE = 'WalkerRec — запись и проигрывание звука';

function SHGetFolderPathW(owner: HWND; folder: Integer; token: THandle; flags: DWORD;
  path: PWideChar): HRESULT; stdcall; external 'shell32.dll';

function MusicFolder: string;
var
  buffer: array[0..MAX_PATH] of WideChar;
begin
  FillChar(buffer, SizeOf(buffer), 0);
  if Succeeded(SHGetFolderPathW(0, CSIDL_MYMUSIC, 0, 0, @buffer[0])) then
    Result := UTF8Encode(UnicodeString(PWideChar(@buffer[0])))
  else
    Result := '';
  if (Result = '') or not DirectoryExists(Result) then
    Result := ProgramFolder;
end;

function ProgramFolder: string;
begin
  Result := ExtractFileDir(Application.ExeName);
end;

function SameFolder(const first, second: string): Boolean;
begin
  Result := (first <> '') and (second <> '') and
    SameText(IncludeTrailingPathDelimiter(first), IncludeTrailingPathDelimiter(second));
end;

function FormatSize(size: Int64): string;
begin
  if size < 1024 then
    Result := IntToStr(size) + ' Б'
  else if size < 1024 * 1024 then
    Result := FormatFloat('0.0', size / 1024) + ' КБ'
  else if size < Int64(1024) * 1024 * 1024 then
    Result := FormatFloat('0.0', size / (1024 * 1024)) + ' МБ'
  else
    Result := FormatFloat('0.00', size / (1024 * 1024 * 1024)) + ' ГБ';
end;

{ TMainWindow }

constructor TMainWindow.Create(TheOwner: TComponent);
begin
  inherited CreateNew(TheOwner, 0);
  Caption := APP_TITLE;
  Position := poScreenCenter;
  Width := Px(980);
  Height := Px(680);
  Constraints.MinWidth := Px(760);
  Constraints.MinHeight := Px(480);
  KeyPreview := False;
  OnClose := @WindowClose;
  FQueue := TStringList.Create;
  FQueueIndex := -1;
  FHandledSerial := -1;
  CreateControls;
  OnResize := @LayoutControls;
  FPlayer := TAudioPlayer.Create;
  FPlayer.SetVolume(FTrackVolume.Position / 100);
  ShowFolder(ProgramFolder);
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 100;
  FTimer.OnTimer := @TimerTick;
  FTimer.Enabled := True;
  LayoutControls(nil);
end;

destructor TMainWindow.Destroy;
begin
  FQueue.Free;
  inherited Destroy;
end;

function TMainWindow.Px(value: Integer): Integer;
begin
  Result := MulDiv(value, Screen.PixelsPerInch, 96);
end;

function TMainWindow.MakeButton(host: TWinControl; const title: string; handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := host;
  Result.Caption := title;
  Result.OnClick := handler;
  Result.Height := Px(26);
end;

procedure TMainWindow.CreateControls;
var
  column: TListColumn;
  index: Integer;
  error: string;
begin
  { --- navigation --- }
  FPanelTop := TPanel.Create(Self);
  FPanelTop.Parent := Self;
  FPanelTop.Align := alTop;
  FPanelTop.Height := Px(36);
  FPanelTop.BevelOuter := bvNone;
  FButtonUp := MakeButton(FPanelTop, 'Вверх', @ButtonUpClick);
  FButtonAppDir := MakeButton(FPanelTop, 'Папка программы', @ButtonAppDirClick);
  FButtonMusic := MakeButton(FPanelTop, 'Музыка', @ButtonMusicClick);
  FButtonRefresh := MakeButton(FPanelTop, 'Обновить', @ButtonRefreshClick);
  FEditPath := TEdit.Create(Self);
  FEditPath.Parent := FPanelTop;
  FEditPath.OnKeyDown := @EditPathKeyDown;
  FEditPath.Hint := 'Путь к папке; Enter - перейти';
  FEditPath.ShowHint := True;

  { --- recording (bottom) --- }
  FPanelRec := TGroupBox.Create(Self);
  FPanelRec.Parent := Self;
  FPanelRec.Align := alBottom;
  FPanelRec.Height := Px(132);
  FPanelRec.Caption := ' Запись того, что играет компьютер (в MP3) ';
  FButtonRecord := MakeButton(FPanelRec, 'Запись', @ButtonRecordClick);
  FButtonRecord.Font.Style := [fsBold];
  FButtonRecStop := MakeButton(FPanelRec, 'Остановить запись', @ButtonRecStopClick);
  FButtonRecStop.Enabled := False;
  FCheckSound := TCheckBox.Create(Self);
  FCheckSound.AutoSize := False;
  FCheckSound.Parent := FPanelRec;
  FCheckSound.Caption := 'Начинать по звуку, останавливать через 1 с тишины';
  FCheckSound.Checked := True;
  FCheckSound.OnChange := @CheckSoundChange;
  FCheckContinuous := TCheckBox.Create(Self);
  FCheckContinuous.AutoSize := False;
  FCheckContinuous.Parent := FPanelRec;
  FCheckContinuous.Caption := 'После остановки ждать следующий звук (новый файл)';
  FCheckMono := TCheckBox.Create(Self);
  FCheckMono.AutoSize := False;
  FCheckMono.Parent := FPanelRec;
  FCheckMono.Caption := 'Моно';
  FLabelThreshold := TLabel.Create(Self);
  FLabelThreshold.Parent := FPanelRec;
  FTrackThreshold := TTrackBar.Create(Self);
  FTrackThreshold.Parent := FPanelRec;
  FTrackThreshold.Min := -70;
  FTrackThreshold.Max := -20;
  FTrackThreshold.Position := -50;
  FTrackThreshold.Frequency := 10;
  FTrackThreshold.OnChange := @TrackThresholdChange;
  FTrackThreshold.Hint := 'Звук громче порога начинает запись; тише порога 1 с - останавливает';
  FTrackThreshold.ShowHint := True;
  FLabelBitrate := TLabel.Create(Self);
  FLabelBitrate.Parent := FPanelRec;
  FLabelBitrate.Caption := 'кбит/с:';
  FComboBitrate := TComboBox.Create(Self);
  FComboBitrate.Parent := FPanelRec;
  FComboBitrate.Style := csDropDownList;
  FComboBitrate.Items.CommaText := '128,160,192,256,320';
  FComboBitrate.ItemIndex := 2;
  FLabelDevice := TLabel.Create(Self);
  FLabelDevice.Parent := FPanelRec;
  FLabelDevice.Caption := 'Устройство:';
  FComboDevice := TComboBox.Create(Self);
  FComboDevice.Parent := FPanelRec;
  FComboDevice.Style := csDropDownList;
  if ListRenderDevices(FDevices, error) then
  begin
    for index := 0 to High(FDevices) do
      FComboDevice.Items.Add(FDevices[index].Name);
    FComboDevice.ItemIndex := 0;
  end
  else
  begin
    FComboDevice.Items.Add('нет устройств: ' + error);
    FComboDevice.ItemIndex := 0;
  end;
  FLevel := TProgressBar.Create(Self);
  FLevel.Parent := FPanelRec;
  FLevel.Min := 0;
  FLevel.Max := 600;
  FLevel.Smooth := True;
  FLabelLevel := TLabel.Create(Self);
  FLabelLevel.Parent := FPanelRec;
  FLabelLevel.Caption := 'Уровень: -';
  FLabelRecStatus := TLabel.Create(Self);
  FLabelRecStatus.Parent := FPanelRec;
  FLabelRecStatus.Caption := 'Файлы записи сохраняются в открытую папку (если в неё нельзя писать - в «Музыку»).';
  TrackThresholdChange(nil);

  { --- player (above the recording) --- }
  FPanelPlay := TPanel.Create(Self);
  FPanelPlay.Parent := Self;
  FPanelPlay.Align := alBottom;
  FPanelPlay.Height := Px(104);
  FPanelPlay.BevelOuter := bvNone;
  FLabelTrack := TLabel.Create(Self);
  FLabelTrack.Parent := FPanelPlay;
  FLabelTrack.Caption := 'Файл не выбран: двойной щелчок по файлу - играть';
  FLabelTrack.Font.Style := [fsBold];
  FTrackPos := TTrackBar.Create(Self);
  FTrackPos.Parent := FPanelPlay;
  FTrackPos.Min := 0;
  FTrackPos.Max := 1000;
  FTrackPos.TickStyle := tsNone;
  FTrackPos.PageSize := 50;
  FTrackPos.LineSize := 10;
  FTrackPos.OnMouseDown := @TrackPosMouseDown;
  FTrackPos.OnMouseUp := @TrackPosMouseUp;
  FTrackPos.OnChange := @TrackPosChange;
  FLabelTime := TLabel.Create(Self);
  FLabelTime.Parent := FPanelPlay;
  FLabelTime.Caption := '00:00 / 00:00';
  FButtonBegin := MakeButton(FPanelPlay, 'В начало', @ButtonBeginClick);
  FButtonStart := MakeButton(FPanelPlay, 'Старт', @ButtonStartClick);
  FButtonStart.Font.Style := [fsBold];
  FButtonPause := MakeButton(FPanelPlay, 'Пауза', @ButtonPauseClick);
  FButtonStop := MakeButton(FPanelPlay, 'Стоп', @ButtonStopClick);
  FButtonEnd := MakeButton(FPanelPlay, 'В конец', @ButtonEndClick);
  FCheckQueue := TCheckBox.Create(Self);
  FCheckQueue.AutoSize := False;
  FCheckQueue.Parent := FPanelPlay;
  FCheckQueue.Caption := 'Играть файлы папки по очереди';
  FCheckQueue.Checked := True;
  FLabelVolume := TLabel.Create(Self);
  FLabelVolume.Parent := FPanelPlay;
  FLabelVolume.Caption := 'Громкость:';
  FTrackVolume := TTrackBar.Create(Self);
  FTrackVolume.Parent := FPanelPlay;
  FTrackVolume.Min := 0;
  FTrackVolume.Max := 100;
  FTrackVolume.Position := 100;
  FTrackVolume.TickStyle := tsNone;
  FTrackVolume.OnChange := @TrackVolumeChange;

  { --- files (the rest) --- }
  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Align := alClient;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.HideSelection := False;
  FList.OnDblClick := @ListDblClick;
  FList.OnKeyDown := @ListKeyDown;
  column := FList.Columns.Add;
  column.Caption := 'Имя';
  column.Width := Px(470);
  column := FList.Columns.Add;
  column.Caption := 'Тип';
  column.Width := Px(90);
  column := FList.Columns.Add;
  column.Caption := 'Размер';
  column.Width := Px(100);
  column.Alignment := taRightJustify;
  column := FList.Columns.Add;
  column.Caption := 'Изменён';
  column.Width := Px(140);
end;

procedure TMainWindow.LayoutControls(Sender: TObject);
var
  posX, areaWidth, row: Integer;
begin
  { navigation }
  posX := Px(6);
  FButtonUp.SetBounds(posX, Px(5), Px(70), Px(26));
  Inc(posX, Px(74));
  FButtonAppDir.SetBounds(posX, Px(5), Px(130), Px(26));
  Inc(posX, Px(134));
  FButtonMusic.SetBounds(posX, Px(5), Px(80), Px(26));
  Inc(posX, Px(84));
  FButtonRefresh.SetBounds(posX, Px(5), Px(84), Px(26));
  Inc(posX, Px(90));
  FEditPath.SetBounds(posX, Px(6), FPanelTop.ClientWidth - posX - Px(6), Px(24));

  { player }
  areaWidth := FPanelPlay.ClientWidth;
  FLabelTrack.SetBounds(Px(8), Px(6), areaWidth - Px(16), Px(18));
  FLabelTime.SetBounds(areaWidth - Px(132), Px(34), Px(124), Px(18));
  FTrackPos.SetBounds(Px(4), Px(28), areaWidth - Px(140), Px(30));
  row := Px(66);
  posX := Px(8);
  FButtonBegin.SetBounds(posX, row, Px(84), Px(28));
  Inc(posX, Px(88));
  FButtonStart.SetBounds(posX, row, Px(84), Px(28));
  Inc(posX, Px(88));
  FButtonPause.SetBounds(posX, row, Px(84), Px(28));
  Inc(posX, Px(88));
  FButtonStop.SetBounds(posX, row, Px(84), Px(28));
  Inc(posX, Px(88));
  FButtonEnd.SetBounds(posX, row, Px(84), Px(28));
  Inc(posX, Px(100));
  FCheckQueue.SetBounds(posX, row + Px(4), Px(250), Px(22));
  FTrackVolume.SetBounds(areaWidth - Px(160), row, Px(152), Px(30));
  FLabelVolume.SetBounds(areaWidth - Px(250), row + Px(6), Px(86), Px(18));

  { recording }
  areaWidth := FPanelRec.ClientWidth;
  FButtonRecord.SetBounds(Px(8), Px(4), Px(110), Px(30));
  FButtonRecStop.SetBounds(Px(124), Px(4), Px(150), Px(30));
  FCheckSound.SetBounds(Px(290), Px(2), Px(420), Px(20));
  FCheckContinuous.SetBounds(Px(290), Px(22), Px(420), Px(20));
  FCheckMono.SetBounds(Px(720), Px(2), Px(80), Px(20));
  FLabelBitrate.SetBounds(Px(720), Px(26), Px(52), Px(18));
  FComboBitrate.SetBounds(Px(774), Px(22), Px(70), Px(24));
  FLabelThreshold.SetBounds(Px(8), Px(48), Px(150), Px(18));
  FTrackThreshold.SetBounds(Px(156), Px(42), Px(200), Px(30));
  FLabelDevice.SetBounds(Px(370), Px(50), Px(80), Px(18));
  FComboDevice.SetBounds(Px(452), Px(46), areaWidth - Px(460), Px(24));
  FLevel.SetBounds(Px(8), Px(78), Px(348), Px(16));
  FLabelLevel.SetBounds(Px(370), Px(78), Px(260), Px(18));
  FLabelRecStatus.SetBounds(Px(8), Px(98), areaWidth - Px(16), Px(18));
end;

procedure TMainWindow.ShowFolder(const folder: string; const selectName: string);
var
  search: TSearchRec;
  folders, files: TStringList;
  item: TListItem;
  index: Integer;
  drives: array[0..511] of AnsiChar;
  drive: PAnsiChar;
  path, info: string;
begin
  path := folder;
  if (path <> '') and not DirectoryExists(path) then
  begin
    MessageDlg('Папка не найдена: ' + path, mtWarning, [mbOK], 0);
    Exit;
  end;
  if path <> '' then
    path := ExcludeTrailingPathDelimiter(ExpandFileName(path));
  if (Length(path) = 2) and (path[2] = ':') then
    path := path + '\';
  FFolder := path;
  FList.Items.BeginUpdate;
  try
    FList.Items.Clear;
    if path = '' then
    begin
      { the drives }
      FEditPath.Text := '';
      Caption := APP_TITLE + ' — диски';
      FillChar(drives, SizeOf(drives), 0);
      GetLogicalDriveStringsA(SizeOf(drives) - 1, drives);
      drive := drives;
      while drive^ <> #0 do
      begin
        item := FList.Items.Add;
        item.Caption := string(drive);
        item.SubItems.Add('[диск]');
        item.Data := Pointer(1);
        Inc(drive, StrLen(drive) + 1);
      end;
      Exit;
    end;
    FEditPath.Text := path;
    Caption := APP_TITLE + ' — ' + path;
    item := FList.Items.Add;
    item.Caption := '..';
    item.SubItems.Add('[вверх]');
    item.Data := Pointer(1);
    folders := TStringList.Create;
    files := TStringList.Create;
    try
      folders.Sorted := True;
      files.Sorted := True;
      folders.CaseSensitive := False;
      files.CaseSensitive := False;
      if FindFirst(IncludeTrailingPathDelimiter(path) + '*', faAnyFile, search) = 0 then
      begin
        repeat
          if (search.Name = '.') or (search.Name = '..') then
            Continue;
          if search.Attr and faDirectory <> 0 then
          begin
            if search.Attr and faHidden = 0 then
              folders.Add(search.Name);
          end
          else if IsAudioFile(search.Name) then
            files.AddObject(search.Name + #9 + IntToStr(search.Size) + #9 +
              FormatDateTime('dd.mm.yyyy hh:nn', FileDateToDateTime(search.Time)), nil);
        until FindNext(search) <> 0;
        FindClose(search);
      end;
      for index := 0 to folders.Count - 1 do
      begin
        item := FList.Items.Add;
        item.Caption := folders[index];
        item.SubItems.Add('[папка]');
        item.Data := Pointer(1);
      end;
      for index := 0 to files.Count - 1 do
      begin
        item := FList.Items.Add;
        item.Caption := Copy(files[index], 1, Pos(#9, files[index]) - 1);
        item.SubItems.Add(UpperCase(Copy(ExtractFileExt(item.Caption), 2, 10)));
        info := Copy(files[index], Pos(#9, files[index]) + 1, MaxInt);
        item.SubItems.Add(FormatSize(StrToInt64Def(Copy(info, 1, Pos(#9, info) - 1), 0)));
        item.SubItems.Add(Copy(info, Pos(#9, info) + 1, MaxInt));
        item.Data := nil;
      end;
    finally
      folders.Free;
      files.Free;
    end;
  finally
    FList.Items.EndUpdate;
  end;
  if selectName <> '' then
    for index := 0 to FList.Items.Count - 1 do
      if SameText(FList.Items[index].Caption, selectName) then
      begin
        FList.Selected := FList.Items[index];
        FList.Items[index].MakeVisible(False);
        Break;
      end;
  if (FList.Selected = nil) and (FList.Items.Count > 0) then
    FList.Selected := FList.Items[0];
end;

procedure TMainWindow.OpenItem(item: TListItem);
var
  itemName, parentFolder: string;
begin
  if item = nil then
    Exit;
  itemName := item.Caption;
  if FFolder = '' then
    ShowFolder(itemName)
  else if itemName = '..' then
    ButtonUpClick(nil)
  else if item.Data <> nil then
    ShowFolder(IncludeTrailingPathDelimiter(FFolder) + itemName)
  else
  begin
    parentFolder := FFolder;
    PlayFile(IncludeTrailingPathDelimiter(parentFolder) + itemName);
  end;
end;

{ the queue: the audio files of the open folder, in the order of the list }
procedure TMainWindow.BuildQueue;
var
  index: Integer;
begin
  FQueue.Clear;
  if FFolder = '' then
    Exit;
  for index := 0 to FList.Items.Count - 1 do
    if FList.Items[index].Data = nil then
      FQueue.Add(IncludeTrailingPathDelimiter(FFolder) + FList.Items[index].Caption);
end;

procedure TMainWindow.PlayFile(const fileName: string);
begin
  BuildQueue;
  FQueueIndex := FQueue.IndexOf(fileName);
  if FQueueIndex < 0 then
  begin
    FQueue.Add(fileName);
    FQueueIndex := FQueue.Count - 1;
  end;
  PlayQueueIndex(FQueueIndex);
end;

procedure TMainWindow.PlayQueueIndex(index: Integer);
var
  fileName: string;
  item: Integer;
begin
  if (index < 0) or (index >= FQueue.Count) then
    Exit;
  FQueueIndex := index;
  fileName := FQueue[index];
  FPlayer.Open(fileName, True);
  FLabelTrack.Caption := ExtractFileName(fileName);
  { the file in the list, if its folder is open }
  if SameFolder(ExtractFileDir(fileName), FFolder) then
    for item := 0 to FList.Items.Count - 1 do
      if SameText(FList.Items[item].Caption, ExtractFileName(fileName)) then
      begin
        FList.Selected := FList.Items[item];
        FList.Items[item].MakeVisible(False);
        Break;
      end;
end;

function TMainWindow.SelectedAudioFile: string;
begin
  Result := '';
  if (FList.Selected <> nil) and (FList.Selected.Data = nil) and (FFolder <> '') then
    Result := IncludeTrailingPathDelimiter(FFolder) + FList.Selected.Caption;
end;

procedure TMainWindow.ButtonUpClick(Sender: TObject);
var
  parentFolder, current: string;
begin
  if FFolder = '' then
    Exit;
  current := ExcludeTrailingPathDelimiter(FFolder);
  parentFolder := ExtractFileDir(current);
  if (parentFolder = '') or SameText(IncludeTrailingPathDelimiter(parentFolder), IncludeTrailingPathDelimiter(FFolder)) then
    ShowFolder('', '') { from the root of a drive: the drives }
  else
    ShowFolder(parentFolder, ExtractFileName(current));
end;

procedure TMainWindow.ButtonAppDirClick(Sender: TObject);
begin
  ShowFolder(ProgramFolder);
end;

procedure TMainWindow.ButtonMusicClick(Sender: TObject);
begin
  ShowFolder(MusicFolder);
end;

procedure TMainWindow.ButtonRefreshClick(Sender: TObject);
var
  selected: string;
begin
  selected := '';
  if FList.Selected <> nil then
    selected := FList.Selected.Caption;
  ShowFolder(FFolder, selected);
end;

procedure TMainWindow.EditPathKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    ShowFolder(Trim(FEditPath.Text));
  end;
end;

procedure TMainWindow.ListDblClick(Sender: TObject);
begin
  OpenItem(FList.Selected);
end;

procedure TMainWindow.ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    OpenItem(FList.Selected);
  end
  else if Key = VK_BACK then
  begin
    Key := 0;
    ButtonUpClick(nil);
  end;
end;

procedure TMainWindow.ButtonStartClick(Sender: TObject);
var
  status: TPlayerStatus;
  selected: string;
begin
  status := FPlayer.Snapshot;
  selected := SelectedAudioFile;
  if (selected <> '') and not SameText(selected, status.FileName) then
    PlayFile(selected)
  else if status.State = psEmpty then
  begin
    if selected <> '' then
      PlayFile(selected)
    else
    begin
      { nothing chosen: the first audio file of the folder }
      BuildQueue;
      PlayQueueIndex(0);
    end;
  end
  else
    FPlayer.Play;
end;

procedure TMainWindow.ButtonPauseClick(Sender: TObject);
var
  status: TPlayerStatus;
begin
  status := FPlayer.Snapshot;
  if status.State = psPaused then
    FPlayer.Play
  else
    FPlayer.Pause;
end;

procedure TMainWindow.ButtonStopClick(Sender: TObject);
begin
  FPlayer.Stop;
end;

procedure TMainWindow.ButtonBeginClick(Sender: TObject);
begin
  FPlayer.SeekTo(0);
end;

procedure TMainWindow.ButtonEndClick(Sender: TObject);
begin
  FPlayer.SeekEnd;
end;

procedure TMainWindow.TrackPosMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  FSeeking := True;
end;

procedure TMainWindow.TrackPosMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  FSeeking := False;
  if FLastTotal > 0 then
    FPlayer.SeekTo(Round(FTrackPos.Position / FTrackPos.Max * FLastTotal));
end;

procedure TMainWindow.TrackPosChange(Sender: TObject);
begin
  if FUpdatingTrack or (FLastTotal <= 0) or (FLastRate <= 0) then
    Exit;
  if FSeeking then
    FLabelTime.Caption := FormatTime(FTrackPos.Position / FTrackPos.Max * FLastTotal / FLastRate) +
      ' / ' + FormatTime(FLastTotal / FLastRate)
  else
    FPlayer.SeekTo(Round(FTrackPos.Position / FTrackPos.Max * FLastTotal)); { the keyboard }
end;

procedure TMainWindow.TrackVolumeChange(Sender: TObject);
begin
  if FPlayer <> nil then
    FPlayer.SetVolume(FTrackVolume.Position / 100);
end;

procedure TMainWindow.TrackThresholdChange(Sender: TObject);
begin
  FLabelThreshold.Caption := 'Порог звука: ' + IntToStr(FTrackThreshold.Position) + ' дБ';
end;

procedure TMainWindow.CheckSoundChange(Sender: TObject);
begin
  FCheckContinuous.Enabled := FCheckSound.Checked;
  FTrackThreshold.Enabled := FCheckSound.Checked;
end;

function TMainWindow.RecordFolder: string;
begin
  Result := FFolder;
  if Result = '' then
    Result := MusicFolder;
end;

procedure TMainWindow.ButtonRecordClick(Sender: TObject);
var
  settings: TRecordSettings;
  deviceId: UnicodeString;
begin
  if FCapture <> nil then
    Exit;
  settings := Default(TRecordSettings);
  settings.Folder := RecordFolder;
  settings.FallbackFolder := MusicFolder;
  settings.Bitrate := StrToIntDef(FComboBitrate.Text, 192);
  settings.Mono := FCheckMono.Checked;
  settings.StartBySound := FCheckSound.Checked;
  settings.Continuous := FCheckContinuous.Checked;
  settings.ThresholdDb := FTrackThreshold.Position;
  deviceId := '';
  if (FComboDevice.ItemIndex >= 0) and (FComboDevice.ItemIndex <= High(FDevices)) then
    deviceId := FDevices[FComboDevice.ItemIndex].Id;
  FFilesDone := 0;
  FCapture := TLoopbackCapture.Create(deviceId, settings);
  FButtonRecord.Enabled := False;
  FButtonRecStop.Enabled := True;
  FCheckSound.Enabled := False;
  FCheckContinuous.Enabled := False;
  FCheckMono.Enabled := False;
  FComboBitrate.Enabled := False;
  FComboDevice.Enabled := False;
  FTrackThreshold.Enabled := False;
  FLabelRecStatus.Caption := 'Открывается устройство...';
end;

procedure TMainWindow.StopRecording(const reason: string);
var
  status: TRecordStatus;
  haveStatus: Boolean;
  message: string;
begin
  if FCapture = nil then
    Exit;
  FCapture.Terminate;
  FCapture.WaitFor; { the file is finished in the capture thread }
  haveStatus := FCapture.Status(status);
  message := reason;
  if FCapture.Error <> '' then
    message := 'Ошибка: ' + FCapture.Error
  else if haveStatus and (status.Error <> '') then
    message := 'Ошибка: ' + status.Error;
  if haveStatus and (status.LastFile <> '') then
    message := Trim(message + ' Сохранено: ' + status.LastFile);
  FreeAndNil(FCapture);
  FButtonRecord.Enabled := True;
  FButtonRecStop.Enabled := False;
  FCheckSound.Enabled := True;
  FCheckMono.Enabled := True;
  FComboBitrate.Enabled := True;
  FComboDevice.Enabled := True;
  CheckSoundChange(nil);
  FLevel.Position := 0;
  FLabelLevel.Caption := 'Уровень: -';
  FLabelRecStatus.Caption := message;
  if haveStatus and (status.LastFile <> '') and
     SameFolder(ExtractFileDir(status.LastFile), FFolder) then
    ShowFolder(FFolder, ExtractFileName(status.LastFile));
end;

procedure TMainWindow.ButtonRecStopClick(Sender: TObject);
begin
  StopRecording('Запись остановлена.');
end;

procedure TMainWindow.TimerTick(Sender: TObject);
var
  play: TPlayerStatus;
  rec: TRecordStatus;
  level: Integer;
  message: string;
begin
  { --- player --- }
  play := FPlayer.Snapshot;
  FLastTotal := play.Total;
  FLastRate := play.Rate;
  if play.Error <> '' then
    FLabelTrack.Caption := play.Error
  else if play.FileName <> '' then
  begin
    message := ExtractFileName(play.FileName);
    if play.FormatText <> '' then
      message := message + '   (' + play.FormatText + ')';
    case play.State of
      psPaused: message := message + ' — пауза';
      psStopped: message := message + ' — стоп';
      psFinished: message := message + ' — конец';
    end;
    FLabelTrack.Caption := message;
  end;
  if not FSeeking and (play.Rate > 0) then
  begin
    FUpdatingTrack := True;
    try
      if play.Total > 0 then
        FTrackPos.Position := Round(play.Position / play.Total * FTrackPos.Max)
      else
        FTrackPos.Position := 0;
    finally
      FUpdatingTrack := False;
    end;
    if play.Total >= 0 then
      FLabelTime.Caption := FormatTime(play.Position / play.Rate) + ' / ' + FormatTime(play.Total / play.Rate)
    else
      FLabelTime.Caption := FormatTime(play.Position / play.Rate);
  end;
  FButtonPause.Caption := 'Пауза';
  if play.State = psPaused then
    FButtonPause.Caption := 'Продолжить';
  { the end of a file: the next one of the folder }
  if (play.State = psFinished) and (play.Serial <> FHandledSerial) then
  begin
    FHandledSerial := play.Serial;
    if FCheckQueue.Checked and (FQueueIndex >= 0) and (FQueueIndex < FQueue.Count - 1) then
      PlayQueueIndex(FQueueIndex + 1);
  end;
  { a broken file in the queue: the next one }
  if (play.State = psEmpty) and (play.Error <> '') and (play.Serial <> FHandledSerial) then
  begin
    FHandledSerial := play.Serial;
    if FCheckQueue.Checked and (FQueueIndex >= 0) and (FQueueIndex < FQueue.Count - 1) then
      PlayQueueIndex(FQueueIndex + 1);
  end;

  { --- recording --- }
  if FCapture = nil then
    Exit;
  if FCapture.Error <> '' then
  begin
    StopRecording('');
    Exit;
  end;
  if not FCapture.Status(rec) then
  begin
    if FCapture.Finished then
      StopRecording('');
    Exit;
  end;
  level := Round((rec.PeakDb + 60) * 10);
  if level < 0 then
    level := 0;
  if level > 600 then
    level := 600;
  FLevel.Position := level;
  if rec.PeakDb <= -99 then
    FLabelLevel.Caption := 'Уровень: тишина'
  else
    FLabelLevel.Caption := 'Уровень: ' + FormatFloat('0.0', rec.PeakDb) + ' дБ';
  case rec.State of
    rsWaiting:
      message := 'Ожидание звука (порог ' + IntToStr(FTrackThreshold.Position) + ' дБ)...';
    rsRecording:
      begin
        message := 'Запись: ' + ExtractFileName(rec.FileName) + ' — ' + FormatTime(rec.Seconds);
        if rec.Clipped then
          message := message + ' (были перегрузки)';
      end;
  else
    message := '';
  end;
  if rec.LastFile <> '' then
    message := message + '   Последний файл: ' + ExtractFileName(rec.LastFile);
  if FCapture.DeviceName <> '' then
    message := message + '   [' + FCapture.DeviceName + ', ' + FCapture.FormatText + ']';
  FLabelRecStatus.Caption := message;
  { a new file is finished: show it in the list }
  if rec.FilesDone <> FFilesDone then
  begin
    FFilesDone := rec.FilesDone;
    if SameFolder(ExtractFileDir(rec.LastFile), FFolder) then
      ButtonRefreshClick(nil);
  end;
  if (rec.State = rsDone) or FCapture.Finished then
    StopRecording('Запись остановлена после 1 с тишины.');
end;

procedure TMainWindow.WindowClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  FTimer.Enabled := False;
  StopRecording('');
  FreeAndNil(FPlayer);
  CloseAction := caFree;
end;

end.
