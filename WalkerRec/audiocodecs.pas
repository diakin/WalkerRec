{ audiocodecs - reading of WAV, FLAC, MP3, Ogg Vorbis and writing of MP3 for WalkerRec.

  WalkerRec (11.12.2026). The codecs are C libraries compiled into objects (codecs/wcglue.c,
  codecs/build_codecs.sh) and linked into the program: dr_wav, dr_flac, dr_mp3, stb_vorbis (public
  domain) and the MP3 encoder shine (LGPL 2). Here - their bindings and two classes:
  TAudioDecoder (a file -> float samples) and TMp3Writer (16-bit samples -> an MP3 file). }
unit audiocodecs;

{$mode objfpc}{$H+}
{$packrecords c}

interface

uses
  Classes, SysUtils, ctypes, ccrt;

{$L wcglue.o}
{$L shine_bitstream.o}
{$L shine_huffman.o}
{$L shine_info.o}
{$L shine_kernels.o}
{$L shine_kernels_arm.o}
{$L shine_kernels_x86.o}
{$L shine_l3bitstream.o}
{$L shine_l3loop.o}
{$L shine_l3mdct.o}
{$L shine_l3subband.o}
{$L shine_layer3.o}
{$L shine_precomputed_tables.o}
{$L shine_psy.o}
{$L shine_resample.o}
{$L shine_reservoir.o}
{$L shine_tables.o}

const
  FORMAT_WAV = 1;
  FORMAT_FLAC = 2;
  FORMAT_MP3 = 3;
  FORMAT_VORBIS = 4;
  FormatNames: array[0..4] of string = ('?', 'WAV', 'FLAC', 'MP3', 'Ogg Vorbis');

  { the rates shine encodes (MPEG 1, 2, 2.5) }
  Mp3Rates: array[0..8] of LongInt = (48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000);

  { extensions of the files the player opens }
  AudioExtensions: array[0..5] of string = ('.mp3', '.wav', '.ogg', '.oga', '.flac', '.fla');

type
  TWcReadFn = function(user: Pointer; buffer: Pointer; bytes: PtrUInt): PtrUInt; cdecl;
  TWcSeekFn = function(user: Pointer; position: Int64): LongInt; cdecl;

  TWcInfo = record
    format: LongInt;
    channels: LongInt;
    rate: LongInt;
    frames: Int64;
  end;

function wc_open(read: TWcReadFn; seek: TWcSeekFn; user: Pointer; size: Int64; out info: TWcInfo): Pointer; cdecl; external;
function wc_read(handle: Pointer; output: PSingle; frames: Int64): Int64; cdecl; external;
function wc_seek(handle: Pointer; frame: Int64): LongInt; cdecl; external;
procedure wc_close(handle: Pointer); cdecl; external;
function wc_mp3_open(rate, channels, bitrate: LongInt; out samplesPerPass: LongInt): Pointer; cdecl; external;
function wc_mp3_encode(encoder: Pointer; samples: PSmallInt; out written: LongInt): PByte; cdecl; external;
function wc_mp3_flush(encoder: Pointer; out written: LongInt): PByte; cdecl; external;
function wc_mp3_info(encoder: Pointer; samples: clong; out written: LongInt): PByte; cdecl; external;
procedure wc_mp3_close(encoder: Pointer); cdecl; external;

type
  { An audio file for playing: float samples, channels interleaved. }
  TAudioDecoder = class
  private
    FStream: TFileStream;
    FHandle: Pointer;
    FInfo: TWcInfo;
    FFileName: string;
    function GetFormatName: string;
  public
    { raises an exception if the file does not open or the format is not known }
    constructor Create(const fileName: string);
    destructor Destroy; override;
    { up to `frames` frames into `buffer` (frames * Channels values); 0 at the end }
    function Read(buffer: PSingle; frames: Integer): Integer;
    function Seek(frame: Int64): Boolean;
    property Channels: LongInt read FInfo.channels;
    property Rate: LongInt read FInfo.rate;
    { -1: not known }
    property Frames: Int64 read FInfo.frames;
    property FormatName: string read GetFormatName;
    property FileName: string read FFileName;
  end;

  { An MP3 file: Write takes any number of 16-bit frames, Close finishes the file (the last frames,
    the Info frame with the length at the start). }
  TMp3Writer = class
  private
    FStream: TFileStream;
    FEncoder: Pointer;
    FChannels: Integer;
    FPerPass: Integer;
    FPending: array of SmallInt;
    FPendingCount: Integer; { values }
    FFramesIn: Int64;
    FInfoSize: Integer;
    FFileName: string;
    procedure Put(data: PByte; size: LongInt);
  public
    constructor Create(const fileName: string; rate, channels, bitrate: Integer);
    destructor Destroy; override;
    procedure Write(samples: PSmallInt; frames: Integer);
    procedure Close;
    property FramesWritten: Int64 read FFramesIn;
    property FileName: string read FFileName;
  end;

function IsMp3Rate(rate: Integer): Boolean;
{ the rate of the MP3 file for input of `rate` Hz: the same if shine takes it, else 48000 or 44100 }
function Mp3RateFor(rate: Integer): Integer;
function IsAudioFile(const fileName: string): Boolean;

implementation

function StreamRead(user: Pointer; buffer: Pointer; bytes: PtrUInt): PtrUInt; cdecl;
begin
  try
    Result := TStream(user).Read(buffer^, bytes);
  except
    Result := 0;
  end;
end;

function StreamSeek(user: Pointer; position: Int64): LongInt; cdecl;
begin
  try
    if TStream(user).Seek(position, soBeginning) = position then
      Result := 1
    else
      Result := 0;
  except
    Result := 0;
  end;
end;

function IsMp3Rate(rate: Integer): Boolean;
var
  index: Integer;
begin
  for index := Low(Mp3Rates) to High(Mp3Rates) do
    if Mp3Rates[index] = rate then
      Exit(True);
  Result := False;
end;

function Mp3RateFor(rate: Integer): Integer;
begin
  if IsMp3Rate(rate) then
    Result := rate
  else if rate mod 44100 = 0 then
    Result := 44100
  else
    Result := 48000;
end;

function IsAudioFile(const fileName: string): Boolean;
var
  extension: string;
  index: Integer;
begin
  extension := LowerCase(ExtractFileExt(fileName));
  for index := Low(AudioExtensions) to High(AudioExtensions) do
    if AudioExtensions[index] = extension then
      Exit(True);
  Result := False;
end;

{ TAudioDecoder }

constructor TAudioDecoder.Create(const fileName: string);
begin
  inherited Create;
  FFileName := fileName;
  FStream := TFileStream.Create(fileName, fmOpenRead or fmShareDenyWrite);
  FHandle := wc_open(@StreamRead, @StreamSeek, FStream, FStream.Size, FInfo);
  if FHandle = nil then
    raise Exception.Create('формат не распознан или файл повреждён');
end;

destructor TAudioDecoder.Destroy;
begin
  if FHandle <> nil then
    wc_close(FHandle);
  FStream.Free;
  inherited Destroy;
end;

function TAudioDecoder.Read(buffer: PSingle; frames: Integer): Integer;
begin
  Result := wc_read(FHandle, buffer, frames);
end;

function TAudioDecoder.Seek(frame: Int64): Boolean;
begin
  Result := wc_seek(FHandle, frame) <> 0;
end;

function TAudioDecoder.GetFormatName: string;
begin
  if (FInfo.format >= Low(FormatNames)) and (FInfo.format <= High(FormatNames)) then
    Result := FormatNames[FInfo.format]
  else
    Result := '?';
end;

{ TMp3Writer }

constructor TMp3Writer.Create(const fileName: string; rate, channels, bitrate: Integer);
var
  written: LongInt;
  info: PByte;
begin
  inherited Create;
  FFileName := fileName;
  FChannels := channels;
  FEncoder := wc_mp3_open(rate, channels, bitrate, FPerPass);
  if FEncoder = nil then
    raise Exception.CreateFmt('MP3 %d Гц, %d кбит/с не поддерживается', [rate, bitrate]);
  SetLength(FPending, FPerPass * channels);
  FStream := TFileStream.Create(fileName, fmCreate);
  { a place for the Info frame: written again in Close, with the length }
  info := wc_mp3_info(FEncoder, 0, written);
  FInfoSize := written;
  Put(info, written);
end;

destructor TMp3Writer.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TMp3Writer.Put(data: PByte; size: LongInt);
begin
  if size > 0 then
    FStream.WriteBuffer(data^, size)
  else if size < 0 then
    raise Exception.Create('ошибка кодировщика MP3');
end;

procedure TMp3Writer.Write(samples: PSmallInt; frames: Integer);
var
  values, take, written: LongInt;
  data: PByte;
begin
  if FEncoder = nil then
    Exit;
  Inc(FFramesIn, frames);
  values := frames * FChannels;
  while values > 0 do
  begin
    take := Length(FPending) - FPendingCount;
    if take > values then
      take := values;
    Move(samples^, FPending[FPendingCount], take * SizeOf(SmallInt));
    Inc(FPendingCount, take);
    Inc(samples, take);
    Dec(values, take);
    if FPendingCount = Length(FPending) then
    begin
      data := wc_mp3_encode(FEncoder, @FPending[0], written);
      Put(data, written);
      FPendingCount := 0;
    end;
  end;
end;

procedure TMp3Writer.Close;
var
  written: LongInt;
  data: PByte;
begin
  if FEncoder = nil then
    Exit;
  try
    if FPendingCount > 0 then
    begin
      FillChar(FPending[FPendingCount], (Length(FPending) - FPendingCount) * SizeOf(SmallInt), 0);
      data := wc_mp3_encode(FEncoder, @FPending[0], written);
      Put(data, written);
      FPendingCount := 0;
    end;
    data := wc_mp3_flush(FEncoder, written);
    Put(data, written);
    { the Info frame again: now with the frame count and the length }
    data := wc_mp3_info(FEncoder, FFramesIn, written);
    if written = FInfoSize then
    begin
      FStream.Position := 0;
      Put(data, written);
    end;
  finally
    wc_mp3_close(FEncoder);
    FEncoder := nil;
    FreeAndNil(FStream);
  end;
end;

end.
