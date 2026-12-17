{ player - WalkerRec (11.12.2026): playing of an audio file (audiocodecs) through waveOut.

  A thread decodes the file into 6 buffers of 50 ms of 16-bit stereo (or mono) and gives them to
  waveOut (winmm, any Windows); waveOut signals an event when a buffer is played. The window sends
  commands (Open, Play, Pause, Stop, SeekTo) and reads the state with Snapshot. The position is
  the frame of the last seek plus the samples waveOut has played (waveOutGetPosition). }
unit player;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, SyncObjs, audiotools, audiocodecs;

type
  TPlayerState = (psEmpty, psStopped, psPlaying, psPaused, psFinished);

  TPlayerStatus = record
    State: TPlayerState;
    FileName: string;
    FormatText: string;
    Rate: Integer;
    Position: Int64;  { frames }
    Total: Int64;     { -1: not known }
    Error: string;
    Serial: Integer;  { grows with every opened file }
  end;

  TCommandKind = (ckNone, ckOpen, ckPlay, ckPause, ckStop, ckSeek, ckSeekEnd, ckClose);

  TAudioPlayer = class(TThread)
  private
    FLock: TCriticalSection;
    { 17.12.2026: a Win32 event, not TEvent. In FPC 3.2.2 TEvent.Handle is a pointer to the RTL record of the
      event, not the Windows handle: WaitForMultipleObjects with it failed at once (WAIT_FAILED) and the
      thread spun - 25% of a 4-core CPU with the window just open }
    FWakeEvent: THandle;  { commands }
    FDeviceEvent: THandle; { waveOut: a buffer played }
    FCommands: array of record
      Kind: TCommandKind;
      Text: string;
      Value: Int64;
      Flag: Boolean;
    end;
    FVolume: Single;
    FStatus: TPlayerStatus;
    { the thread's own }
    FDecoder: TAudioDecoder;
    FDevice: THandle;
    FDeviceRate, FDeviceChannels: Integer;
    FHeaders: array of record
      Header: record
        lpData: PAnsiChar;
        dwBufferLength: DWORD;
        dwBytesRecorded: DWORD;
        dwUser: PtrUInt;
        dwFlags: DWORD;
        dwLoops: DWORD;
        lpNext: Pointer;
        reserved: PtrUInt;
      end;
      Data: TSmallIntArray;
    end;
    FBaseFrame: Int64;
    FEndOfFile: Boolean;
    FDecoded, FMixed: TSingleArray;
    procedure Post(kind: TCommandKind; const text: string; value: Int64; flag: Boolean);
    procedure SetState(state: TPlayerState);
    procedure SetError(const text: string);
    procedure DoOpen(const fileName: string; autoPlay: Boolean);
    procedure DoPlay;
    procedure DoPause;
    procedure DoStop;
    procedure DoSeek(frame: Int64);
    procedure CloseDevice;
    function OpenDevice: Boolean;
    procedure ResetDevice;
    procedure FillBuffers;
    function Queued: Integer;
    function DevicePosition: Int64;
  protected
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Open(const fileName: string; autoPlay: Boolean);
    procedure Play;
    procedure Pause;
    procedure Stop;
    procedure SeekTo(frame: Int64);
    procedure SeekEnd;
    procedure CloseFile;
    procedure SetVolume(volume: Single);
    function Snapshot: TPlayerStatus;
  end;

implementation

uses
  ccrt;

const
  BUFFER_COUNT = 6;
  BUFFER_MS = 50;
  WAVE_MAPPER = UINT(-1);
  CALLBACK_EVENT = $00050000;
  WHDR_DONE = 1;
  WHDR_PREPARED = 2;
  WHDR_INQUEUE = $10;
  TIME_SAMPLES = 2;
  MMSYSERR_NOERROR = 0;

type
  TWaveOutFormat = packed record
    wFormatTag: Word;
    nChannels: Word;
    nSamplesPerSec: DWORD;
    nAvgBytesPerSec: DWORD;
    nBlockAlign: Word;
    wBitsPerSample: Word;
    cbSize: Word;
  end;

  TMMTimeRec = packed record
    wType: UINT;
    value: DWORD;
    padding: DWORD;
  end;

function waveOutOpen(out device: THandle; deviceId: UINT; const format: TWaveOutFormat;
  callback, instance: PtrUInt; flags: DWORD): UINT; stdcall; external 'winmm.dll';
function waveOutClose(device: THandle): UINT; stdcall; external 'winmm.dll';
function waveOutPrepareHeader(device: THandle; header: Pointer; size: UINT): UINT; stdcall; external 'winmm.dll';
function waveOutUnprepareHeader(device: THandle; header: Pointer; size: UINT): UINT; stdcall; external 'winmm.dll';
function waveOutWrite(device: THandle; header: Pointer; size: UINT): UINT; stdcall; external 'winmm.dll';
function waveOutPause(device: THandle): UINT; stdcall; external 'winmm.dll';
function waveOutRestart(device: THandle): UINT; stdcall; external 'winmm.dll';
function waveOutReset(device: THandle): UINT; stdcall; external 'winmm.dll';
function waveOutGetPosition(device: THandle; var time: TMMTimeRec; size: UINT): UINT; stdcall; external 'winmm.dll';

{ TAudioPlayer }

constructor TAudioPlayer.Create;
begin
  FLock := TCriticalSection.Create;
  FWakeEvent := CreateEvent(nil, False, False, nil);
  FDeviceEvent := CreateEvent(nil, False, False, nil);
  FVolume := 1;
  FStatus.State := psEmpty;
  FStatus.Total := -1;
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TAudioPlayer.Destroy;
begin
  Terminate;
  SetEvent(FWakeEvent);
  inherited Destroy; { waits for Execute }
  CloseHandle(FDeviceEvent);
  CloseHandle(FWakeEvent);
  FLock.Free;
end;

procedure TAudioPlayer.Post(kind: TCommandKind; const text: string; value: Int64; flag: Boolean);
begin
  FLock.Enter;
  try
    SetLength(FCommands, Length(FCommands) + 1);
    FCommands[High(FCommands)].Kind := kind;
    FCommands[High(FCommands)].Text := text;
    FCommands[High(FCommands)].Value := value;
    FCommands[High(FCommands)].Flag := flag;
  finally
    FLock.Leave;
  end;
  SetEvent(FWakeEvent);
end;

procedure TAudioPlayer.Open(const fileName: string; autoPlay: Boolean);
begin
  Post(ckOpen, fileName, 0, autoPlay);
end;

procedure TAudioPlayer.Play;
begin
  Post(ckPlay, '', 0, False);
end;

procedure TAudioPlayer.Pause;
begin
  Post(ckPause, '', 0, False);
end;

procedure TAudioPlayer.Stop;
begin
  Post(ckStop, '', 0, False);
end;

procedure TAudioPlayer.SeekTo(frame: Int64);
begin
  Post(ckSeek, '', frame, False);
end;

procedure TAudioPlayer.SeekEnd;
begin
  Post(ckSeekEnd, '', 0, False);
end;

procedure TAudioPlayer.CloseFile;
begin
  Post(ckClose, '', 0, False);
end;

procedure TAudioPlayer.SetVolume(volume: Single);
begin
  FLock.Enter;
  FVolume := volume;
  FLock.Leave;
end;

function TAudioPlayer.Snapshot: TPlayerStatus;
begin
  FLock.Enter;
  try
    Result := FStatus;
  finally
    FLock.Leave;
  end;
  if (FDevice <> 0) and (Result.State in [psPlaying, psPaused]) then
  begin
    Result.Position := FBaseFrame + DevicePosition;
    if (Result.Total >= 0) and (Result.Position > Result.Total) then
      Result.Position := Result.Total;
  end;
end;

procedure TAudioPlayer.SetState(state: TPlayerState);
begin
  FLock.Enter;
  FStatus.State := state;
  if state in [psStopped, psFinished, psEmpty] then
  begin
    if state = psFinished then
      FStatus.Position := FStatus.Total
    else
      FStatus.Position := FBaseFrame;
  end;
  FLock.Leave;
end;

procedure TAudioPlayer.SetError(const text: string);
begin
  FLock.Enter;
  FStatus.Error := text;
  FLock.Leave;
end;

function TAudioPlayer.DevicePosition: Int64;
var
  time: TMMTimeRec;
begin
  Result := 0;
  if FDevice = 0 then
    Exit;
  FillChar(time, SizeOf(time), 0);
  time.wType := TIME_SAMPLES;
  if (waveOutGetPosition(FDevice, time, SizeOf(time)) = MMSYSERR_NOERROR) and (time.wType = TIME_SAMPLES) then
    Result := time.value;
end;

function TAudioPlayer.OpenDevice: Boolean;
var
  format: TWaveOutFormat;
  index, frames: Integer;
begin
  CloseDevice;
  FDeviceRate := FDecoder.Rate;
  FDeviceChannels := FDecoder.Channels;
  if FDeviceChannels > 2 then
    FDeviceChannels := 2;
  FillChar(format, SizeOf(format), 0);
  format.wFormatTag := 1; { PCM }
  format.nChannels := FDeviceChannels;
  format.nSamplesPerSec := FDeviceRate;
  format.wBitsPerSample := 16;
  format.nBlockAlign := FDeviceChannels * 2;
  format.nAvgBytesPerSec := FDeviceRate * format.nBlockAlign;
  if waveOutOpen(FDevice, WAVE_MAPPER, format, FDeviceEvent, 0, CALLBACK_EVENT) <> MMSYSERR_NOERROR then
  begin
    FDevice := 0;
    SetError(SysUtils.Format('устройство вывода не открылось (%d Гц, %d кан.)', [FDeviceRate, FDeviceChannels]));
    Exit(False);
  end;
  frames := FDeviceRate * BUFFER_MS div 1000;
  SetLength(FHeaders, BUFFER_COUNT);
  for index := 0 to BUFFER_COUNT - 1 do
  begin
    SetLength(FHeaders[index].Data, frames * FDeviceChannels);
    FillChar(FHeaders[index].Header, SizeOf(FHeaders[index].Header), 0);
    FHeaders[index].Header.lpData := PAnsiChar(@FHeaders[index].Data[0]);
    FHeaders[index].Header.dwBufferLength := frames * FDeviceChannels * 2;
    waveOutPrepareHeader(FDevice, @FHeaders[index].Header, SizeOf(FHeaders[index].Header));
    FHeaders[index].Header.dwFlags := FHeaders[index].Header.dwFlags or WHDR_DONE; { free }
  end;
  Result := True;
end;

procedure TAudioPlayer.CloseDevice;
var
  index: Integer;
begin
  if FDevice = 0 then
    Exit;
  waveOutReset(FDevice);
  for index := 0 to High(FHeaders) do
    waveOutUnprepareHeader(FDevice, @FHeaders[index].Header, SizeOf(FHeaders[index].Header));
  waveOutClose(FDevice);
  FDevice := 0;
  FHeaders := nil;
end;

procedure TAudioPlayer.ResetDevice;
begin
  { all queued buffers come back (WHDR_DONE), the position of waveOut goes to 0 }
  if FDevice <> 0 then
    waveOutReset(FDevice);
end;

function TAudioPlayer.Queued: Integer;
var
  index: Integer;
begin
  Result := 0;
  for index := 0 to High(FHeaders) do
    if FHeaders[index].Header.dwFlags and WHDR_DONE = 0 then
      Inc(Result);
end;

procedure TAudioPlayer.FillBuffers;
var
  index, frames, got: Integer;
  volume: Single;
  peak: Single;
  source: PSingle;
begin
  if (FDevice = 0) or (FDecoder = nil) then
    Exit;
  FLock.Enter;
  volume := FVolume;
  FLock.Leave;
  for index := 0 to High(FHeaders) do
  begin
    if FEndOfFile then
      Break;
    if FHeaders[index].Header.dwFlags and WHDR_DONE = 0 then
      Continue; { still playing }
    frames := Length(FHeaders[index].Data) div FDeviceChannels;
    if Length(FDecoded) < frames * FDecoder.Channels then
      SetLength(FDecoded, frames * FDecoder.Channels);
    try
      got := FDecoder.Read(@FDecoded[0], frames);
    except
      got := 0;
    end;
    if got <= 0 then
    begin
      FEndOfFile := True;
      Break;
    end;
    source := @FDecoded[0];
    if FDecoder.Channels <> FDeviceChannels then
    begin
      Downmix(source, got, FDecoder.Channels, FDeviceChannels, FMixed);
      source := @FMixed[0];
    end;
    peak := 0;
    FloatToSmall(source, got * FDeviceChannels, volume, FHeaders[index].Data, peak);
    FHeaders[index].Header.dwBufferLength := got * FDeviceChannels * 2;
    FHeaders[index].Header.dwFlags := FHeaders[index].Header.dwFlags and not WHDR_DONE;
    if waveOutWrite(FDevice, @FHeaders[index].Header, SizeOf(FHeaders[index].Header)) <> MMSYSERR_NOERROR then
    begin
      FHeaders[index].Header.dwFlags := FHeaders[index].Header.dwFlags or WHDR_DONE;
      SetError('ошибка вывода звука (waveOutWrite)');
      FEndOfFile := True;
      Break;
    end;
  end;
end;

procedure TAudioPlayer.DoOpen(const fileName: string; autoPlay: Boolean);
begin
  CloseDevice;
  FreeAndNil(FDecoder);
  FBaseFrame := 0;
  FEndOfFile := False;
  FLock.Enter;
  FStatus.FileName := fileName;
  FStatus.Error := '';
  FStatus.FormatText := '';
  FStatus.Total := -1;
  FStatus.Rate := 0;
  FStatus.Position := 0;
  Inc(FStatus.Serial);
  FLock.Leave;
  try
    FDecoder := TAudioDecoder.Create(fileName);
  except
    on error: Exception do
    begin
      FDecoder := nil;
      SetError(ExtractFileName(fileName) + ': ' + error.Message);
      SetState(psEmpty);
      Exit;
    end;
  end;
  FLock.Enter;
  FStatus.Total := FDecoder.Frames;
  FStatus.Rate := FDecoder.Rate;
  FStatus.FormatText := SysUtils.Format('%s, %d Гц, %d кан.', [FDecoder.FormatName, FDecoder.Rate, FDecoder.Channels]);
  FLock.Leave;
  if not OpenDevice then
  begin
    SetState(psStopped);
    Exit;
  end;
  SetState(psStopped);
  if autoPlay then
    DoPlay;
end;

procedure TAudioPlayer.DoPlay;
begin
  if FDecoder = nil then
    Exit;
  if FDevice = 0 then
    if not OpenDevice then
      Exit;
  if FStatus.State = psFinished then
    DoSeek(0);
  waveOutRestart(FDevice);
  SetState(psPlaying);
  FillBuffers;
end;

procedure TAudioPlayer.DoPause;
begin
  if (FDevice = 0) or (FStatus.State <> psPlaying) then
    Exit;
  waveOutPause(FDevice);
  SetState(psPaused);
end;

procedure TAudioPlayer.DoStop;
begin
  if FDecoder = nil then
    Exit;
  ResetDevice;
  FDecoder.Seek(0);
  FBaseFrame := 0;
  FEndOfFile := False;
  SetState(psStopped);
end;

procedure TAudioPlayer.DoSeek(frame: Int64);
var
  wasPlaying: Boolean;
begin
  if FDecoder = nil then
    Exit;
  wasPlaying := FStatus.State = psPlaying;
  if frame < 0 then
    frame := 0;
  if (FDecoder.Frames >= 0) and (frame > FDecoder.Frames) then
    frame := FDecoder.Frames;
  ResetDevice;
  if FStatus.State = psPaused then
    waveOutPause(FDevice); { waveOutReset does not keep the pause in every driver }
  if not FDecoder.Seek(frame) then
    SetError('переход не удался');
  FBaseFrame := frame;
  FEndOfFile := False;
  FLock.Enter;
  FStatus.Position := frame;
  if FStatus.State = psFinished then
    FStatus.State := psStopped;
  FLock.Leave;
  if wasPlaying then
    FillBuffers;
end;

procedure TAudioPlayer.Execute;
var
  commands: array of record
    Kind: TCommandKind;
    Text: string;
    Value: Int64;
    Flag: Boolean;
  end;
  index: Integer;
  handles: array[0..1] of THandle;
begin
  MaskFloatExceptions;
  handles[0] := FWakeEvent;
  handles[1] := FDeviceEvent;
  try
    while not Terminated do
    begin
      FLock.Enter;
      SetLength(commands, Length(FCommands));
      for index := 0 to High(FCommands) do
      begin
        commands[index].Kind := FCommands[index].Kind;
        commands[index].Text := FCommands[index].Text;
        commands[index].Value := FCommands[index].Value;
        commands[index].Flag := FCommands[index].Flag;
      end;
      FCommands := nil;
      FLock.Leave;
      for index := 0 to High(commands) do
        case commands[index].Kind of
          ckOpen: DoOpen(commands[index].Text, commands[index].Flag);
          ckPlay: DoPlay;
          ckPause: DoPause;
          ckStop: DoStop;
          ckSeek: DoSeek(commands[index].Value);
          ckSeekEnd:
            if (FDecoder <> nil) and (FDecoder.Frames >= 0) then
              DoSeek(FDecoder.Frames)
            else
            begin
              ResetDevice;
              FEndOfFile := True;
            end;
          ckClose:
            begin
              CloseDevice;
              FreeAndNil(FDecoder);
              SetState(psEmpty);
            end;
        end;
      if FStatus.State = psPlaying then
      begin
        FillBuffers;
        if FEndOfFile and (Queued = 0) then
        begin
          CloseDevice; { the next file may have another rate }
          SetState(psFinished);
        end;
      end;
      if WaitForMultipleObjects(2, @handles[0], False, 100) = WAIT_FAILED then
        Sleep(100); { never spin: a broken handle must not eat a CPU core }
    end;
  finally
    CloseDevice;
    FreeAndNil(FDecoder);
  end;
end;

end.
