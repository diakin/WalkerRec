{ audiotools - WalkerRec (11.12.2026): the conversions of samples shared by recording and playing:
  mixing down to stereo or mono, change of the rate, float -> 16 bit, the level in dB. }
unit audiotools;

{$mode objfpc}{$H+}

interface

type
  TSingleArray = array of Single;
  TSmallIntArray = array of SmallInt;

{ `frames` frames of `channels` channels -> `outChannels` (1 or 2). 5.1 and 7.1 (the order of
  Windows: FL FR FC LFE BL BR SL SR): the centre and the rear at 0.707, without the LFE. }
procedure Downmix(source: PSingle; frames, channels, outChannels: Integer; var target: TSingleArray);

{ float -> 16 bit with clipping; peak - the largest absolute value seen (not reset here) }
procedure FloatToSmall(source: PSingle; count: Integer; gain: Single; var target: TSmallIntArray;
  var peak: Single);

function PeakToDb(peak: Single): Double;
function FormatDb(peak: Single): string;
function FormatTime(seconds: Double): string;

type
  { A change of the rate by a stream: before thinning a moving average over the window of the
    ratio (a rough filter against aliasing), then linear interpolation. Enough for the sound of
    the computer when its rate is not one MP3 has (88.2, 96, 192 kHz). }
  TResampler = class
  private
    FChannels: Integer;
    FStep: Double;
    FPosition: Double;
    FHistory: TSingleArray;
    FHistoryCount: Integer; { values }
    FWindow: Integer;
    FSums: array of Double;
    FRecent: TSingleArray;  { the last FWindow frames, a ring }
    FRecentCount, FRecentHead: Integer;
  public
    constructor Create(inRate, outRate, channels: Integer);
    { appends the output to `target` (from target[0]); returns the frames written }
    function Process(source: PSingle; frames: Integer; var target: TSingleArray): Integer;
  end;

implementation

uses
  SysUtils, Math;

procedure Downmix(source: PSingle; frames, channels, outChannels: Integer; var target: TSingleArray);
const
  SIDE = 0.7071;
var
  frame, index: Integer;
  input: PSingle;
  left, right: Single;
begin
  if Length(target) < frames * outChannels then
    SetLength(target, frames * outChannels);
  for frame := 0 to frames - 1 do
  begin
    input := source + frame * channels;
    if channels = 1 then
    begin
      left := input[0];
      right := input[0];
    end
    else if channels >= 6 then
    begin
      left := input[0] + SIDE * input[2] + SIDE * input[4];
      right := input[1] + SIDE * input[2] + SIDE * input[5];
      if channels >= 8 then
      begin
        left := left + SIDE * input[6];
        right := right + SIDE * input[7];
      end;
    end
    else
    begin
      left := 0;
      right := 0;
      for index := 0 to channels - 1 do
        if index mod 2 = 0 then
          left := left + input[index]
        else
          right := right + input[index];
      left := left / ((channels + 1) div 2);
      right := right / (channels div 2);
    end;
    if outChannels = 1 then
      target[frame] := (left + right) * 0.5
    else
    begin
      target[frame * 2] := left;
      target[frame * 2 + 1] := right;
    end;
  end;
end;

procedure FloatToSmall(source: PSingle; count: Integer; gain: Single; var target: TSmallIntArray;
  var peak: Single);
var
  index: Integer;
  value, amplitude: Single;
begin
  if Length(target) < count then
    SetLength(target, count);
  for index := 0 to count - 1 do
  begin
    value := source[index] * gain;
    amplitude := Abs(value);
    if amplitude > peak then
      peak := amplitude;
    if value > 1 then
      value := 1
    else if value < -1 then
      value := -1;
    target[index] := Round(value * 32767);
  end;
end;

function PeakToDb(peak: Single): Double;
begin
  if peak < 1e-5 then
    Result := -100
  else
    Result := 20 * Log10(peak);
end;

function FormatDb(peak: Single): string;
begin
  if peak < 1e-5 then
    Result := '-∞ дБ'
  else
    Result := FormatFloat('0.0', PeakToDb(peak)) + ' дБ';
end;

function FormatTime(seconds: Double): string;
var
  total: Int64;
begin
  if seconds < 0 then
    seconds := 0;
  total := Trunc(seconds);
  if total >= 3600 then
    Result := Format('%d:%.2d:%.2d', [total div 3600, (total div 60) mod 60, total mod 60])
  else
    Result := Format('%.2d:%.2d', [total div 60, total mod 60]);
end;

{ TResampler }

constructor TResampler.Create(inRate, outRate, channels: Integer);
begin
  inherited Create;
  FChannels := channels;
  FStep := inRate / outRate;
  FWindow := Ceil(FStep);
  if FWindow < 1 then
    FWindow := 1;
  SetLength(FSums, channels);
  SetLength(FRecent, FWindow * channels);
end;

function TResampler.Process(source: PSingle; frames: Integer; var target: TSingleArray): Integer;
var
  frame, channel, base, historyFrames, used, slot: Integer;
  fraction, first, second: Single;
begin
  { smoothing: the average of the last FWindow input frames goes to the history }
  if Length(FHistory) < FHistoryCount + frames * FChannels then
    SetLength(FHistory, FHistoryCount + frames * FChannels + 1024);
  for frame := 0 to frames - 1 do
  begin
    if FRecentCount = FWindow then
    begin
      slot := FRecentHead * FChannels;
      for channel := 0 to FChannels - 1 do
        FSums[channel] := FSums[channel] - FRecent[slot + channel];
      FRecentHead := (FRecentHead + 1) mod FWindow;
    end
    else
      Inc(FRecentCount);
    slot := ((FRecentHead + FRecentCount - 1) mod FWindow) * FChannels;
    for channel := 0 to FChannels - 1 do
    begin
      FRecent[slot + channel] := source[frame * FChannels + channel];
      FSums[channel] := FSums[channel] + source[frame * FChannels + channel];
      FHistory[FHistoryCount] := FSums[channel] / FRecentCount;
      Inc(FHistoryCount);
    end;
  end;
  { interpolation }
  Result := 0;
  historyFrames := FHistoryCount div FChannels;
  while FPosition + 1 < historyFrames do
  begin
    base := Trunc(FPosition);
    fraction := FPosition - base;
    if Length(target) < (Result + 1) * FChannels then
      SetLength(target, (Result + 1) * FChannels * 2);
    for channel := 0 to FChannels - 1 do
    begin
      first := FHistory[base * FChannels + channel];
      second := FHistory[(base + 1) * FChannels + channel];
      target[Result * FChannels + channel] := first + (second - first) * fraction;
    end;
    Inc(Result);
    FPosition := FPosition + FStep;
  end;
  used := Trunc(FPosition);
  if used > historyFrames then
    used := historyFrames;
  if used > 0 then
  begin
    Move(FHistory[used * FChannels], FHistory[0], (FHistoryCount - used * FChannels) * SizeOf(Single));
    Dec(FHistoryCount, used * FChannels);
    FPosition := FPosition - used;
  end;
end;

end.
