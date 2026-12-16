{ loopback - WalkerRec (11.12.2026): capture of what an output device plays (WASAPI loopback,
  Windows Vista and newer).

  Shared mode with AUDCLNT_STREAMFLAGS_LOOPBACK on a render device
  (https://learn.microsoft.com/windows/win32/coreaudio/loopback-recording); the buffer is polled
  every 10 ms (in Windows 7 the event of a loopback stream does not come). While nothing plays,
  Windows gives no data: the gap is filled with silence by the clock, so that a recording runs in
  real time. The interfaces of COM are declared here (the method order of mmdeviceapi.h and
  audioclient.h). The same as walker-rec/capture_windows.go (Go). }
unit loopback;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, SyncObjs, recorder;

type
  { A render device: Id - for opening, '' - the default device. }
  TRenderDevice = record
    Name: string;
    Id: UnicodeString;
  end;
  TRenderDevices = array of TRenderDevice;

  TLoopbackCapture = class(TThread)
  private
    FDeviceId: UnicodeString;
    FSettings: TRecordSettings;
    FLock: TCriticalSection;
    FRecorder: TSoundRecorder;
    FDeviceName, FFormatText, FError: string;
    FReady: Boolean;
    procedure Fail(const text: string);
  protected
    procedure Execute; override;
  public
    constructor Create(const deviceId: UnicodeString; const settings: TRecordSettings);
    destructor Destroy; override;
    { the state of the recording; False until the device opens }
    function Status(out recordStatus: TRecordStatus): Boolean;
    property DeviceName: string read FDeviceName;
    property FormatText: string read FFormatText;
    property Error: string read FError;
  end;

{ The active render devices, the default one first (Id = ''). }
function ListRenderDevices(out devices: TRenderDevices; out error: string): Boolean;

implementation

uses
  ccrt;

const
  CLSCTX_ALL = 23;
  COINIT_MULTITHREADED = 0;
  eRender = 0;
  eCapture = 1;
  eConsole = 0;
  DEVICE_STATE_ACTIVE = 1;
  STGM_READ = 0;
  AUDCLNT_SHAREMODE_SHARED = 0;
  AUDCLNT_STREAMFLAGS_LOOPBACK = $00020000;
  AUDCLNT_BUFFERFLAGS_SILENT = 2;
  VT_LPWSTR = 31;
  WAVE_FORMAT_PCM = 1;
  WAVE_FORMAT_IEEE_FLOAT = 3;
  WAVE_FORMAT_EXTENSIBLE = $FFFE;
  BUFFER_DURATION = 2 * 10000000; { 2 s in units of 100 ns }
  POLL_MS = 10;
  SILENCE_LAG = 0.1; { s: a longer gap without data is filled with silence }

  CLSID_MMDeviceEnumerator: TGUID = '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  IID_IMMDeviceEnumerator: TGUID = '{A95664D2-9614-4F35-A746-DE8DB63617E6}';
  IID_IAudioClient: TGUID = '{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}';
  IID_IAudioCaptureClient: TGUID = '{C8ADBD64-E71E-48A0-A4DE-185C395CD317}';

type
  TPropertyKey = record
    fmtid: TGUID;
    pid: DWORD;
  end;

  { PROPVARIANT: 24 bytes on 64 bits; only the string (VT_LPWSTR) is read }
  TPropVariantRaw = record
    vt: Word;
    reserved1, reserved2, reserved3: Word;
    case Integer of
      0: (pwszVal: PWideChar);
      1: (padding: array[0..1] of Int64);
  end;

  PWaveFormatEx = ^TWaveFormatEx;
  TWaveFormatEx = packed record
    wFormatTag: Word;
    nChannels: Word;
    nSamplesPerSec: DWORD;
    nAvgBytesPerSec: DWORD;
    nBlockAlign: Word;
    wBitsPerSample: Word;
    cbSize: Word;
  end;

  { WAVEFORMATEXTENSIBLE: SubFormat.D1 - 1 PCM, 3 float }
  PWaveFormatExtensible = ^TWaveFormatExtensible;
  TWaveFormatExtensible = packed record
    Format: TWaveFormatEx;
    wValidBitsPerSample: Word;
    dwChannelMask: DWORD;
    SubFormat: TGUID;
  end;

  IPropertyStore = interface(IUnknown)
    ['{886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99}']
    function GetCount(out count: DWORD): HRESULT; stdcall;
    function GetAt(index: DWORD; out key: TPropertyKey): HRESULT; stdcall;
    function GetValue(const key: TPropertyKey; out value: TPropVariantRaw): HRESULT; stdcall;
    function SetValue(const key: TPropertyKey; const value: TPropVariantRaw): HRESULT; stdcall;
    function Commit: HRESULT; stdcall;
  end;

  IMMDevice = interface(IUnknown)
    ['{D666063F-1587-4E43-81F1-B948E807363F}']
    function Activate(const iid: TGUID; clsCtx: DWORD; activationParams: Pointer; out ppv): HRESULT; stdcall;
    function OpenPropertyStore(access: DWORD; out store: IPropertyStore): HRESULT; stdcall;
    function GetId(out id: PWideChar): HRESULT; stdcall;
    function GetState(out state: DWORD): HRESULT; stdcall;
  end;

  IMMDeviceCollection = interface(IUnknown)
    ['{0BD7A1BE-7A1A-44DB-8397-CC5392387B5E}']
    function GetCount(out count: UINT): HRESULT; stdcall;
    function Item(index: UINT; out device: IMMDevice): HRESULT; stdcall;
  end;

  IMMDeviceEnumerator = interface(IUnknown)
    ['{A95664D2-9614-4F35-A746-DE8DB63617E6}']
    function EnumAudioEndpoints(dataFlow: DWORD; stateMask: DWORD; out devices: IMMDeviceCollection): HRESULT; stdcall;
    function GetDefaultAudioEndpoint(dataFlow: DWORD; role: DWORD; out device: IMMDevice): HRESULT; stdcall;
    function GetDevice(id: PWideChar; out device: IMMDevice): HRESULT; stdcall;
    function RegisterEndpointNotificationCallback(client: Pointer): HRESULT; stdcall;
    function UnregisterEndpointNotificationCallback(client: Pointer): HRESULT; stdcall;
  end;

  IAudioClient = interface(IUnknown)
    ['{1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}']
    function Initialize(shareMode: DWORD; streamFlags: DWORD; bufferDuration: Int64;
      periodicity: Int64; format: PWaveFormatEx; sessionGuid: PGUID): HRESULT; stdcall;
    function GetBufferSize(out frames: UINT32): HRESULT; stdcall;
    function GetStreamLatency(out latency: Int64): HRESULT; stdcall;
    function GetCurrentPadding(out frames: UINT32): HRESULT; stdcall;
    function IsFormatSupported(shareMode: DWORD; format: PWaveFormatEx; closest: Pointer): HRESULT; stdcall;
    function GetMixFormat(out format: PWaveFormatEx): HRESULT; stdcall;
    function GetDevicePeriod(defaultPeriod, minimumPeriod: PInt64): HRESULT; stdcall;
    function Start: HRESULT; stdcall;
    function Stop: HRESULT; stdcall;
    function Reset: HRESULT; stdcall;
    function SetEventHandle(eventHandle: THandle): HRESULT; stdcall;
    function GetService(const iid: TGUID; out ppv): HRESULT; stdcall;
  end;

  IAudioCaptureClient = interface(IUnknown)
    ['{C8ADBD64-E71E-48A0-A4DE-185C395CD317}']
    function GetBuffer(out data: PByte; out frames: UINT32; out flags: DWORD;
      devicePosition: PUInt64; qpcPosition: PUInt64): HRESULT; stdcall;
    function ReleaseBuffer(frames: UINT32): HRESULT; stdcall;
    function GetNextPacketSize(out frames: UINT32): HRESULT; stdcall;
  end;

const
  PKEY_Device_FriendlyName: TPropertyKey = (
    fmtid: '{A45C254E-DF1C-4EFD-8020-67D146A850E0}'; pid: 14);

function CoInitializeEx(reserved: Pointer; coInit: DWORD): HRESULT; stdcall; external 'ole32.dll';
procedure CoUninitialize; stdcall; external 'ole32.dll';
function CoCreateInstance(const clsid: TGUID; outer: Pointer; clsCtx: DWORD; const iid: TGUID;
  out ppv): HRESULT; stdcall; external 'ole32.dll';
procedure CoTaskMemFree(block: Pointer); stdcall; external 'ole32.dll';
function PropVariantClear(var value: TPropVariantRaw): HRESULT; stdcall; external 'ole32.dll';

function HResultText(code: HRESULT): string;
begin
  Result := Format('0x%.8x', [DWORD(code)]);
  case DWORD(code) of
    $88890003: Result := Result + ' (устройство не даёт записывать свой выход)';
    $88890004: Result := Result + ' (устройство отключено)';
    $88890008: Result := Result + ' (формат не поддерживается)';
    $8889000A: Result := Result + ' (устройство занято)';
    $80070490: Result := Result + ' (нет устройства)';
  end;
end;

function DeviceFriendlyName(const device: IMMDevice): string;
var
  store: IPropertyStore;
  value: TPropVariantRaw;
begin
  Result := '?';
  if Failed(device.OpenPropertyStore(STGM_READ, store)) then
    Exit;
  FillChar(value, SizeOf(value), 0);
  if Succeeded(store.GetValue(PKEY_Device_FriendlyName, value)) then
  begin
    if (value.vt = VT_LPWSTR) and (value.pwszVal <> nil) then
      Result := UTF8Encode(UnicodeString(value.pwszVal));
    PropVariantClear(value);
  end;
end;

function CreateEnumerator(out enumerator: IMMDeviceEnumerator; out error: string): Boolean;
var
  code: HRESULT;
begin
  code := CoCreateInstance(CLSID_MMDeviceEnumerator, nil, CLSCTX_ALL, IID_IMMDeviceEnumerator, enumerator);
  Result := Succeeded(code);
  if not Result then
    error := 'нет службы звука Windows (MMDeviceEnumerator ' + HResultText(code) + ')';
end;

function ListRenderDevices(out devices: TRenderDevices; out error: string): Boolean;
var
  enumerator: IMMDeviceEnumerator;
  collection: IMMDeviceCollection;
  device: IMMDevice;
  count: UINT;
  index: Integer;
  id: PWideChar;
  initialized: Boolean;
begin
  devices := nil;
  error := '';
  initialized := Succeeded(CoInitializeEx(nil, COINIT_MULTITHREADED));
  try
    Result := CreateEnumerator(enumerator, error);
    if not Result then
      Exit;
    SetLength(devices, 1);
    devices[0].Id := '';
    if Succeeded(enumerator.GetDefaultAudioEndpoint(eRender, eConsole, device)) then
      devices[0].Name := 'По умолчанию: ' + DeviceFriendlyName(device)
    else
      devices[0].Name := 'По умолчанию (нет устройства)';
    device := nil;
    if Succeeded(enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, collection)) and
       Succeeded(collection.GetCount(count)) then
      for index := 0 to Integer(count) - 1 do
        if Succeeded(collection.Item(UINT(index), device)) then
        begin
          SetLength(devices, Length(devices) + 1);
          devices[High(devices)].Name := DeviceFriendlyName(device);
          if Succeeded(device.GetId(id)) then
          begin
            devices[High(devices)].Id := UnicodeString(id);
            CoTaskMemFree(id);
          end;
          device := nil;
        end;
    collection := nil;
    enumerator := nil;
  finally
    if initialized then
      CoUninitialize;
  end;
end;

{ TLoopbackCapture }

constructor TLoopbackCapture.Create(const deviceId: UnicodeString; const settings: TRecordSettings);
begin
  FDeviceId := deviceId;
  FSettings := settings;
  FLock := TCriticalSection.Create;
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TLoopbackCapture.Destroy;
begin
  inherited Destroy; { waits for Execute }
  FRecorder.Free;
  FLock.Free;
end;

procedure TLoopbackCapture.Fail(const text: string);
begin
  FLock.Enter;
  FError := text;
  FLock.Leave;
end;

function TLoopbackCapture.Status(out recordStatus: TRecordStatus): Boolean;
begin
  FLock.Enter;
  try
    Result := FReady and (FRecorder <> nil);
    if Result then
      recordStatus := FRecorder.Snapshot;
  finally
    FLock.Leave;
  end;
end;

procedure TLoopbackCapture.Execute;
var
  enumerator: IMMDeviceEnumerator;
  device: IMMDevice;
  client: IAudioClient;
  capture: IAudioCaptureClient;
  format: PWaveFormatEx;
  openError: string;
  code: HRESULT;
  tag, bits, channels, rate, frame, count: Integer;
  packet, frames: UINT32;
  flags: DWORD;
  data: PByte;
  samples: array of Single;
  startTick, nowTick, frequency: Int64;
  delivered, expected, lag, fill: Int64;
  got, inputTest: Boolean;
  streamFlags: DWORD;
begin
  { the test switch WALKERREC_CAPTURE_INPUT=1: the default input device instead of the loopback
    of the output (Wine has no loopback; the rest of the path is the same) }
  inputTest := GetEnvironmentVariable('WALKERREC_CAPTURE_INPUT') = '1';
  streamFlags := AUDCLNT_STREAMFLAGS_LOOPBACK;
  if inputTest then
    streamFlags := 0;
  MaskFloatExceptions;
  CoInitializeEx(nil, COINIT_MULTITHREADED);
  format := nil;
  try
    if not CreateEnumerator(enumerator, openError) then
    begin
      Fail(openError);
      Exit;
    end;
    if inputTest then
      code := enumerator.GetDefaultAudioEndpoint(eCapture, eConsole, device)
    else if FDeviceId = '' then
      code := enumerator.GetDefaultAudioEndpoint(eRender, eConsole, device)
    else
      code := enumerator.GetDevice(PWideChar(FDeviceId), device);
    if Failed(code) then
    begin
      Fail('нет устройства вывода звука ' + HResultText(code));
      Exit;
    end;
    FDeviceName := DeviceFriendlyName(device);
    code := device.Activate(IID_IAudioClient, CLSCTX_ALL, nil, client);
    if Failed(code) then
    begin
      Fail('IAudioClient: ' + HResultText(code));
      Exit;
    end;
    code := client.GetMixFormat(format);
    if Failed(code) or (format = nil) then
    begin
      Fail('GetMixFormat: ' + HResultText(code));
      Exit;
    end;
    tag := format^.wFormatTag;
    if (tag = WAVE_FORMAT_EXTENSIBLE) and (format^.cbSize >= 22) then
      tag := PWaveFormatExtensible(format)^.SubFormat.D1;
    bits := format^.wBitsPerSample;
    channels := format^.nChannels;
    rate := format^.nSamplesPerSec;
    if not (((tag = WAVE_FORMAT_IEEE_FLOAT) and (bits = 32)) or
            ((tag = WAVE_FORMAT_PCM) and ((bits = 16) or (bits = 24) or (bits = 32)))) or
       (channels < 1) then
    begin
      Fail(SysUtils.Format('формат устройства не поддержан: тег %d, %d бит', [tag, bits]));
      Exit;
    end;
    code := client.Initialize(AUDCLNT_SHAREMODE_SHARED, streamFlags, BUFFER_DURATION, 0, format, nil);
    if Failed(code) then
    begin
      Fail('запись выхода (loopback) не открылась: ' + HResultText(code));
      Exit;
    end;
    code := client.GetService(IID_IAudioCaptureClient, capture);
    if Failed(code) then
    begin
      Fail('IAudioCaptureClient: ' + HResultText(code));
      Exit;
    end;
    FFormatText := SysUtils.Format('%d Гц, %d кан., %d бит', [rate, channels, bits]);
    FLock.Enter;
    try
      FRecorder := TSoundRecorder.Create(rate, channels, FSettings);
      FReady := True;
    finally
      FLock.Leave;
    end;
    code := client.Start;
    if Failed(code) then
    begin
      Fail('IAudioClient.Start: ' + HResultText(code));
      Exit;
    end;

    QueryPerformanceFrequency(frequency);
    QueryPerformanceCounter(startTick);
    delivered := 0;
    while not Terminated and not FRecorder.Done do
    begin
      Sleep(POLL_MS);
      got := False;
      repeat
        if Failed(capture.GetNextPacketSize(packet)) then
        begin
          Fail('устройство вывода пропало (GetNextPacketSize)');
          Break;
        end;
        if packet = 0 then
          Break;
        code := capture.GetBuffer(data, frames, flags, nil, nil);
        if Failed(code) then
        begin
          Fail('GetBuffer: ' + HResultText(code));
          Break;
        end;
        count := Integer(frames) * channels;
        if Length(samples) < count then
          SetLength(samples, count);
        if (flags and AUDCLNT_BUFFERFLAGS_SILENT <> 0) or (data = nil) then
          FillChar(samples[0], count * SizeOf(Single), 0)
        else if tag = WAVE_FORMAT_IEEE_FLOAT then
          Move(data^, samples[0], count * SizeOf(Single))
        else if bits = 16 then
          for frame := 0 to count - 1 do
            samples[frame] := PSmallInt(data)[frame] / 32768
        else if bits = 24 then
          for frame := 0 to count - 1 do
            samples[frame] := (LongInt(data[frame * 3]) or (LongInt(data[frame * 3 + 1]) shl 8) or
              (LongInt(ShortInt(data[frame * 3 + 2])) shl 16)) / 8388608
        else
          for frame := 0 to count - 1 do
            samples[frame] := PLongInt(data)[frame] / 2147483648.0;
        capture.ReleaseBuffer(frames);
        if frames > 0 then
          FRecorder.Process(@samples[0], frames);
        Inc(delivered, frames);
        got := True;
      until Terminated;
      if FError <> '' then
        Break;
      if not got then
      begin
        { nothing plays: silence by the clock }
        QueryPerformanceCounter(nowTick);
        expected := Round((nowTick - startTick) / frequency * rate);
        lag := expected - delivered;
        if lag > Round(SILENCE_LAG * rate) then
        begin
          fill := lag - Round(SILENCE_LAG * rate / 2);
          count := fill * channels;
          if Length(samples) < count then
            SetLength(samples, count);
          FillChar(samples[0], count * SizeOf(Single), 0);
          FRecorder.Process(@samples[0], fill);
          Inc(delivered, fill);
        end;
      end;
    end;
    client.Stop;
  finally
    if FRecorder <> nil then
      FRecorder.Finish;
    capture := nil;
    client := nil;
    device := nil;
    enumerator := nil;
    if format <> nil then
      CoTaskMemFree(format);
    CoUninitialize;
  end;
end;

end.
