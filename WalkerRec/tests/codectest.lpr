{ codectest - WalkerRec: a command-line check of audiocodecs on Linux (tests/run_tests.sh).

    codectest encode <out.mp3> <rate> <channels> <bitrate> <seconds>   sine 440 Hz (left) and
                                                                        1000 Hz (right), half scale
    codectest decode <file> <out.f32>          all samples, float, interleaved
    codectest seek <file> <frame> <frames> <out.f32>
    codectest vad <folder> <continuous 0|1>     the start by sound (recorder.pas): 96 kHz input,
                                                tones of 1.0 and 0.8 s between silences
  Prints "channels rate frames read format" of the decoded file. }
program codectest;

{$mode objfpc}{$H+}

uses
  Classes, SysUtils, Math, ccrt, audiocodecs, audiotools, recorder;

procedure Encode(const fileName: string; rate, channels, bitrate: Integer; seconds: Double);
var
  writer: TMp3Writer;
  total, done, part, frame, channel: Integer;
  block: array of SmallInt;
  phase: Double;
begin
  writer := TMp3Writer.Create(fileName, rate, channels, bitrate);
  try
    total := Round(seconds * rate);
    done := 0;
    SetLength(block, 1000 * channels);
    while done < total do
    begin
      part := 441 + (done mod 7) * 37; { uneven pieces, as from the capture }
      if part > total - done then
        part := total - done;
      for frame := 0 to part - 1 do
      begin
        phase := (done + frame) / rate;
        for channel := 0 to channels - 1 do
          if channel = 0 then
            block[frame * channels] := Round(16384 * Sin(2 * Pi * 440 * phase))
          else
            block[frame * channels + channel] := Round(16384 * Sin(2 * Pi * 1000 * phase));
      end;
      writer.Write(@block[0], part);
      Inc(done, part);
    end;
    writer.Close;
  finally
    writer.Free;
  end;
end;

procedure Decode(const fileName: string; startFrame, count: Int64; const outName: string);
var
  decoder: TAudioDecoder;
  output: TFileStream;
  buffer: array of Single;
  got: Integer;
  total: Int64;
begin
  decoder := TAudioDecoder.Create(fileName);
  output := TFileStream.Create(outName, fmCreate);
  try
    if startFrame > 0 then
      if not decoder.Seek(startFrame) then
        raise Exception.Create('seek failed');
    SetLength(buffer, 4096 * decoder.Channels);
    total := 0;
    repeat
      got := decoder.Read(@buffer[0], 4096);
      if (count >= 0) and (total + got > count) then
        got := count - total;
      if got > 0 then
        output.WriteBuffer(buffer[0], got * decoder.Channels * SizeOf(Single));
      Inc(total, got);
    until (got <= 0) or ((count >= 0) and (total >= count));
    WriteLn(decoder.Channels, ' ', decoder.Rate, ' ', decoder.Frames, ' ', total, ' ', decoder.FormatName);
  finally
    output.Free;
    decoder.Free;
  end;
end;

{ Feeds the recorder as the capture would (pieces of 10 ms at 96 kHz, 6 channels) and checks the
  files: their count and length (0.3 s before the sound + the sound + 1 s of silence). }
procedure VoiceStart(const folder: string; continuous: Boolean);
const
  RATE = 96000;
  CHANNELS = 6;
  { seconds: silence, tone, silence, tone, silence }
  Parts: array[0..4] of Double = (0.5, 1.0, 2.0, 0.8, 3.0);
var
  settings: TRecordSettings;
  rec: TSoundRecorder;
  piece: array of Single;
  partIndex, frame, channel, total, done, size: Integer;
  status: TRecordStatus;
  search: TSearchRec;
  names: TStringList;
  decoder: TAudioDecoder;
  seconds, expected: Double;
  index: Integer;
begin
  settings := Default(TRecordSettings);
  settings.Folder := folder;
  settings.Bitrate := 192;
  settings.StartBySound := True;
  settings.Continuous := continuous;
  settings.ThresholdDb := -50;
  rec := TSoundRecorder.Create(RATE, CHANNELS, settings);
  SetLength(piece, 960 * CHANNELS);
  done := 0;
  for partIndex := 0 to High(Parts) do
  begin
    total := Round(Parts[partIndex] * RATE);
    while total > 0 do
    begin
      size := Min(960, total);
      for frame := 0 to size - 1 do
        for channel := 0 to CHANNELS - 1 do
          if Odd(partIndex) then
            piece[frame * CHANNELS + channel] := 0.25 * Sin(2 * Pi * 700 * (done + frame) / RATE)
          else
            piece[frame * CHANNELS + channel] := 0.0005 * Sin(2 * Pi * 50 * (done + frame) / RATE); { -66 dB }
      rec.Process(@piece[0], size);
      Inc(done, size);
      Dec(total, size);
    end;
  end;
  status := rec.Snapshot;
  rec.Free;
  if status.Error <> '' then
    raise Exception.Create(status.Error);
  if continuous and (status.State <> rsWaiting) then
    raise Exception.Create('после записи не ждёт следующего звука');
  if not continuous and (status.State <> rsDone) then
    raise Exception.Create('после записи не остановилась');
  names := TStringList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(folder) + '*.mp3', faAnyFile, search) = 0 then
    repeat
      names.Add(IncludeTrailingPathDelimiter(folder) + search.Name);
    until FindNext(search) <> 0;
    FindClose(search);
    names.Sort;
    if continuous and (names.Count <> 2) or not continuous and (names.Count <> 1) then
      raise Exception.CreateFmt('файлов %d', [names.Count]);
    for index := 0 to names.Count - 1 do
    begin
      decoder := TAudioDecoder.Create(names[index]);
      try
        seconds := decoder.Frames / decoder.Rate;
        expected := PREROLL_SECONDS + Parts[1 + 2 * index] + SILENCE_STOP_SECONDS;
        WriteLn(ExtractFileName(names[index]), ': ', decoder.Rate, ' Гц, ', decoder.Channels,
          ' кан., ', FormatFloat('0.000', seconds), ' с (ожидалось ', FormatFloat('0.00', expected), ')');
        if (decoder.Rate <> 48000) or (decoder.Channels <> 2) or (Abs(seconds - expected) > 0.02) then
          raise Exception.Create('длина или формат не те');
      finally
        decoder.Free;
      end;
    end;
  finally
    names.Free;
  end;
end;

begin
  MaskFloatExceptions;
  try
    if ParamStr(1) = 'encode' then
      Encode(ParamStr(2), StrToInt(ParamStr(3)), StrToInt(ParamStr(4)), StrToInt(ParamStr(5)),
        StrToFloat(ParamStr(6)))
    else if ParamStr(1) = 'decode' then
      Decode(ParamStr(2), 0, -1, ParamStr(3))
    else if ParamStr(1) = 'vad' then
      VoiceStart(ParamStr(2), ParamStr(3) = '1')
    else if ParamStr(1) = 'seek' then
      Decode(ParamStr(2), StrToInt64(ParamStr(3)), StrToInt64(ParamStr(4)), ParamStr(5))
    else
    begin
      WriteLn('codectest encode|decode|seek ...');
      Halt(2);
    end;
  except
    on error: Exception do
    begin
      WriteLn('error: ', error.Message);
      Halt(1);
    end;
  end;
end.
