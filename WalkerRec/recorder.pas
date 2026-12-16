{ recorder - WalkerRec (11.12.2026): what the capture gives -> MP3 files.

  Mixing down, change of the rate (when the device rate is not one MP3 has), the level, and the
  start by sound: recording begins when the peak of a 10 ms block reaches the threshold (with
  0.3 s of the sound before it, so that the attack is not cut) and stops 1 s after the last block
  above the threshold. Process is called by the capture thread; the window reads the state through
  Snapshot. Has no Windows code: tests/codectest checks it on Linux. }
unit recorder;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, audiotools, audiocodecs;

const
  PREROLL_SECONDS = 0.3;
  SILENCE_STOP_SECONDS = 1.0;

type
  TRecordState = (rsWaiting, rsRecording, rsDone);

  TRecordSettings = record
    Folder: string;          { where the files go }
    FallbackFolder: string;  { if Folder is not writable (the folder Music) }
    Bitrate: Integer;
    Mono: Boolean;
    StartBySound: Boolean;   { start by sound, stop after 1 s of silence }
    Continuous: Boolean;     { after a stop wait for the next sound (a new file) }
    ThresholdDb: Double;
  end;

  TRecordStatus = record
    State: TRecordState;
    PeakDb: Double;          { the last 0.1 s }
    Clipped: Boolean;        { there was a peak of 0 dB in the current file }
    FileName: string;        { the file being written }
    Seconds: Double;         { of the current file }
    LastFile: string;        { the last finished file }
    FilesDone: Integer;
    Error: string;
    OutRate, OutChannels: Integer;
  end;

  TSoundRecorder = class
  private
    FLock: TCriticalSection;
    FSettings: TRecordSettings;
    FInRate, FInChannels, FRate, FChannels: Integer;
    FResampler: TResampler;
    FMixed, FResampled, FBlock: TSingleArray;
    FBlockCount: Integer;   { frames in FBlock }
    FBlockFrames: Integer;  { 10 ms }
    FPreroll: TSingleArray; { a ring of PREROLL_SECONDS }
    FPrerollFrames, FPrerollHead, FPrerollCount: Integer;
    FPcm: TSmallIntArray;
    FWriter: TMp3Writer;
    FSilentFrames: Int64;
    FMeterPeak: Single;
    FMeterFrames: Integer;
    FStatus: TRecordStatus;
    function ThresholdLinear: Single;
    procedure HandleBlock(block: PSingle; frames: Integer; peak: Single);
    procedure StartFile;
    procedure FinishFile;
    procedure WriteFrames(source: PSingle; frames: Integer);
    procedure SetError(const text: string);
  public
    constructor Create(inRate, inChannels: Integer; const settings: TRecordSettings);
    destructor Destroy; override;
    procedure Process(samples: PSingle; frames: Integer);
    { closes the file being written (the end of the recording) }
    procedure Finish;
    function Snapshot: TRecordStatus;
    { rsDone: stopped by itself (silence) and does not wait for more, or an error }
    function Done: Boolean;
  end;

function UniqueRecordName(const folder: string): string;

implementation

uses
  Math;

function UniqueRecordName(const folder: string): string;
var
  base: string;
  number: Integer;
begin
  base := IncludeTrailingPathDelimiter(folder) + 'walker-rec_' + FormatDateTime('yyyy-mm-dd_hh-nn-ss', Now);
  Result := base + '.mp3';
  number := 2;
  while FileExists(Result) do
  begin
    Result := base + '_' + IntToStr(number) + '.mp3';
    Inc(number);
  end;
end;

constructor TSoundRecorder.Create(inRate, inChannels: Integer; const settings: TRecordSettings);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FSettings := settings;
  FInRate := inRate;
  FInChannels := inChannels;
  FRate := Mp3RateFor(inRate);
  if settings.Mono then
    FChannels := 1
  else
    FChannels := 2;
  if FRate <> inRate then
    FResampler := TResampler.Create(inRate, FRate, FChannels);
  FBlockFrames := FRate div 100;
  SetLength(FBlock, FBlockFrames * FChannels);
  FPrerollFrames := Round(PREROLL_SECONDS * FRate);
  SetLength(FPreroll, FPrerollFrames * FChannels);
  FStatus.PeakDb := -100;
  FStatus.OutRate := FRate;
  FStatus.OutChannels := FChannels;
  if settings.StartBySound then
    FStatus.State := rsWaiting
  else
    FStatus.State := rsRecording; { the file opens with the first block }
end;

destructor TSoundRecorder.Destroy;
begin
  Finish;
  FResampler.Free;
  FLock.Free;
  inherited Destroy;
end;

function TSoundRecorder.ThresholdLinear: Single;
begin
  Result := Power(10, FSettings.ThresholdDb / 20);
end;

procedure TSoundRecorder.SetError(const text: string);
begin
  FLock.Enter;
  try
    FStatus.Error := text;
    FStatus.State := rsDone;
  finally
    FLock.Leave;
  end;
end;

procedure TSoundRecorder.Process(samples: PSingle; frames: Integer);
var
  source: PSingle;
  count, take, frame: Integer;
  peak, value: Single;
begin
  if (FStatus.State = rsDone) or (frames <= 0) then
    Exit;
  Downmix(samples, frames, FInChannels, FChannels, FMixed);
  source := @FMixed[0];
  count := frames;
  if FResampler <> nil then
  begin
    count := FResampler.Process(source, frames, FResampled);
    if count = 0 then
      Exit;
    source := @FResampled[0];
  end;
  { into blocks of 10 ms }
  while count > 0 do
  begin
    take := FBlockFrames - FBlockCount;
    if take > count then
      take := count;
    Move(source^, FBlock[FBlockCount * FChannels], take * FChannels * SizeOf(Single));
    Inc(FBlockCount, take);
    Inc(source, take * FChannels);
    Dec(count, take);
    if FBlockCount = FBlockFrames then
    begin
      peak := 0;
      for frame := 0 to FBlockFrames * FChannels - 1 do
      begin
        value := Abs(FBlock[frame]);
        if value > peak then
          peak := value;
      end;
      HandleBlock(@FBlock[0], FBlockFrames, peak);
      FBlockCount := 0;
      if FStatus.State = rsDone then
        Exit;
    end;
  end;
end;

procedure TSoundRecorder.HandleBlock(block: PSingle; frames: Integer; peak: Single);
var
  loud: Boolean;
  slot, first, part: Integer;
begin
  { the meter: the peak of the last 0.1 s }
  if peak > FMeterPeak then
    FMeterPeak := peak;
  Inc(FMeterFrames, frames);
  if FMeterFrames >= FRate div 10 then
  begin
    FLock.Enter;
    FStatus.PeakDb := PeakToDb(FMeterPeak);
    FLock.Leave;
    FMeterPeak := 0;
    FMeterFrames := 0;
  end;

  loud := peak >= ThresholdLinear;
  case FStatus.State of
    rsWaiting:
      if loud then
      begin
        StartFile;
        if FWriter = nil then
          Exit;
        { the sound before the threshold: the ring from the oldest frame }
        if FPrerollCount > 0 then
        begin
          first := (FPrerollHead - FPrerollCount + FPrerollFrames) mod FPrerollFrames;
          part := Min(FPrerollCount, FPrerollFrames - first);
          WriteFrames(@FPreroll[first * FChannels], part);
          if part < FPrerollCount then
            WriteFrames(@FPreroll[0], FPrerollCount - part);
          FPrerollCount := 0;
        end;
        WriteFrames(block, frames);
        FSilentFrames := 0;
      end
      else
      begin
        { keep the last PREROLL_SECONDS }
        for slot := 0 to frames - 1 do
        begin
          Move(block[slot * FChannels], FPreroll[FPrerollHead * FChannels], FChannels * SizeOf(Single));
          FPrerollHead := (FPrerollHead + 1) mod FPrerollFrames;
          if FPrerollCount < FPrerollFrames then
            Inc(FPrerollCount);
        end;
      end;
    rsRecording:
      begin
        if FWriter = nil then
        begin
          StartFile; { recording without the start by sound }
          if FWriter = nil then
            Exit;
        end;
        WriteFrames(block, frames);
        if FSettings.StartBySound then
        begin
          if loud then
            FSilentFrames := 0
          else
            Inc(FSilentFrames, frames);
          if FSilentFrames >= Round(SILENCE_STOP_SECONDS * FRate) then
          begin
            FinishFile;
            FLock.Enter;
            if FSettings.Continuous then
              FStatus.State := rsWaiting
            else
              FStatus.State := rsDone;
            FLock.Leave;
          end;
        end;
      end;
  end;
end;

procedure TSoundRecorder.StartFile;
var
  fileName: string;
begin
  fileName := UniqueRecordName(FSettings.Folder);
  try
    FWriter := TMp3Writer.Create(fileName, FRate, FChannels, FSettings.Bitrate);
  except
    on firstError: Exception do
    begin
      FWriter := nil;
      { the folder is not writable (Program Files, a CD): the folder Music }
      if (FSettings.FallbackFolder <> '') and (FSettings.FallbackFolder <> FSettings.Folder) then
      begin
        fileName := UniqueRecordName(FSettings.FallbackFolder);
        try
          FWriter := TMp3Writer.Create(fileName, FRate, FChannels, FSettings.Bitrate);
        except
          on secondError: Exception do
          begin
            FWriter := nil;
            SetError('не удалось создать файл: ' + secondError.Message);
            Exit;
          end;
        end;
      end
      else
      begin
        SetError('не удалось создать файл: ' + firstError.Message);
        Exit;
      end;
    end;
  end;
  FLock.Enter;
  FStatus.State := rsRecording;
  FStatus.FileName := fileName;
  FStatus.Seconds := 0;
  FStatus.Clipped := False;
  FLock.Leave;
end;

procedure TSoundRecorder.WriteFrames(source: PSingle; frames: Integer);
var
  peak: Single;
begin
  if (FWriter = nil) or (frames <= 0) then
    Exit;
  peak := 0;
  FloatToSmall(source, frames * FChannels, 1, FPcm, peak);
  try
    FWriter.Write(@FPcm[0], frames);
  except
    on error: Exception do
    begin
      FreeAndNil(FWriter);
      SetError('ошибка записи файла: ' + error.Message);
      Exit;
    end;
  end;
  FLock.Enter;
  FStatus.Seconds := FWriter.FramesWritten / FRate;
  if peak >= 1 then
    FStatus.Clipped := True;
  FLock.Leave;
end;

procedure TSoundRecorder.FinishFile;
var
  fileName: string;
begin
  if FWriter = nil then
    Exit;
  fileName := FWriter.FileName;
  try
    FWriter.Close;
  except
    on error: Exception do
      SetError('ошибка записи файла: ' + error.Message);
  end;
  FreeAndNil(FWriter);
  FLock.Enter;
  FStatus.LastFile := fileName;
  FStatus.FileName := '';
  Inc(FStatus.FilesDone);
  FLock.Leave;
end;

procedure TSoundRecorder.Finish;
begin
  { the rest of a block: to the file }
  if (FWriter <> nil) and (FBlockCount > 0) then
    WriteFrames(@FBlock[0], FBlockCount);
  FBlockCount := 0;
  FinishFile;
end;

function TSoundRecorder.Snapshot: TRecordStatus;
begin
  FLock.Enter;
  try
    Result := FStatus;
  finally
    FLock.Leave;
  end;
end;

function TSoundRecorder.Done: Boolean;
begin
  FLock.Enter;
  Result := FStatus.State = rsDone;
  FLock.Leave;
end;

end.
