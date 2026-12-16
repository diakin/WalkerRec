{ ccrt - the functions of the C library that the codecs (codecs/*.o, C) call, written in Pascal.

  WalkerRec (11.12.2026). The objects of the decoders and of the MP3 encoder are linked into the
  program by Free Pascal, without the C library and libgcc: memory goes through the memory manager
  of Free Pascal (thread-safe), the mathematics through the units System and Math. The list is what
  `nm -u codecs/<target>/*.o` shows (codecs/build_codecs.sh). }
unit ccrt;

{$mode objfpc}{$H+}
{$asmmode intel}

interface

{ The C code expects floating-point exceptions masked (inf and NaN instead of an exception):
  call in every thread that runs it, before the first call. }
procedure MaskFloatExceptions;

implementation

uses
  Math;

type
  TCompareFunc = function(first, second: Pointer): LongInt; cdecl;

procedure MaskFloatExceptions;
begin
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
end;

function c_malloc(size: PtrUInt): Pointer; cdecl; public name 'malloc';
begin
  if size = 0 then
    size := 1;
  Result := GetMem(size);
end;

function c_calloc(count, size: PtrUInt): Pointer; cdecl; public name 'calloc';
var
  total: PtrUInt;
begin
  total := count * size;
  if total = 0 then
    total := 1;
  Result := AllocMem(total);
end;

function c_realloc(block: Pointer; size: PtrUInt): Pointer; cdecl; public name 'realloc';
begin
  Result := block;
  ReAllocMem(Result, size);
end;

procedure c_free(block: Pointer); cdecl; public name 'free';
begin
  FreeMem(block);
end;

function c_memcpy(target, source: Pointer; count: PtrUInt): Pointer; cdecl; public name 'memcpy';
begin
  Move(source^, target^, count);
  Result := target;
end;

function c_memmove(target, source: Pointer; count: PtrUInt): Pointer; cdecl; public name 'memmove';
begin
  Move(source^, target^, count);
  Result := target;
end;

function c_memset(target: Pointer; value: LongInt; count: PtrUInt): Pointer; cdecl; public name 'memset';
begin
  FillChar(target^, count, Byte(value));
  Result := target;
end;

function c_memcmp(first, second: Pointer; count: PtrUInt): LongInt; cdecl; public name 'memcmp';
var
  index: PtrUInt;
begin
  for index := 0 to PtrInt(count) - 1 do
    if PByte(first)[index] <> PByte(second)[index] then
      Exit(LongInt(PByte(first)[index]) - LongInt(PByte(second)[index]));
  Result := 0;
end;

function c_strlen(text: PAnsiChar): PtrUInt; cdecl; public name 'strlen';
begin
  Result := 0;
  while text[Result] <> #0 do
    Inc(Result);
end;

function c_strcmp(first, second: PAnsiChar): LongInt; cdecl; public name 'strcmp';
begin
  while (first^ <> #0) and (first^ = second^) do
  begin
    Inc(first);
    Inc(second);
  end;
  Result := LongInt(Byte(first^)) - LongInt(Byte(second^));
end;

{ qsort: heap sort, in place, O(n log n) }
procedure SwapItems(first, second: PByte; size: PtrUInt);
var
  index: PtrUInt;
  temp: Byte;
begin
  for index := 0 to size - 1 do
  begin
    temp := first[index];
    first[index] := second[index];
    second[index] := temp;
  end;
end;

procedure c_qsort(base: Pointer; count, size: PtrUInt; compare: TCompareFunc); cdecl; public name 'qsort';
var
  items: PByte;
  heapEnd, root, child, start: PtrInt;

  procedure SiftDown(first, last: PtrInt);
  begin
    root := first;
    while root * 2 + 1 <= last do
    begin
      child := root * 2 + 1;
      if (child < last) and (compare(items + child * size, items + (child + 1) * size) < 0) then
        Inc(child);
      if compare(items + root * size, items + child * size) < 0 then
      begin
        SwapItems(items + root * size, items + child * size, size);
        root := child;
      end
      else
        Exit;
    end;
  end;

begin
  if (count < 2) or (size = 0) then
    Exit;
  items := base;
  for start := (PtrInt(count) - 2) div 2 downto 0 do
    SiftDown(start, count - 1);
  heapEnd := count - 1;
  while heapEnd > 0 do
  begin
    SwapItems(items, items + heapEnd * size, size);
    Dec(heapEnd);
    SiftDown(0, heapEnd);
  end;
end;

function c_floor(value: Double): Double; cdecl; public name 'floor';
begin
  Result := Int(value);
  if (value < 0) and (Result <> value) then
    Result := Result - 1;
end;

function c_trunc(value: Double): Double; cdecl; public name 'trunc';
begin
  Result := Int(value);
end;

function c_exp(value: Double): Double; cdecl; public name 'exp';
begin
  Result := System.Exp(value);
end;

function c_log(value: Double): Double; cdecl; public name 'log';
begin
  if value > 0 then
    Result := System.Ln(value)
  else if value = 0 then
    Result := NegInfinity
  else
    Result := NaN;
end;

function c_pow(base, exponent: Double): Double; cdecl; public name 'pow';
begin
  if exponent = 0 then
    Result := 1
  else if base > 0 then
    Result := System.Exp(exponent * System.Ln(base))
  else if base = 0 then
  begin
    if exponent > 0 then
      Result := 0
    else
      Result := Infinity;
  end
  else if Frac(exponent) = 0 then
  begin
    Result := System.Exp(exponent * System.Ln(-base));
    if Odd(Trunc(exponent)) then
      Result := -Result;
  end
  else
    Result := NaN;
end;

function c_ldexp(value: Double; exponent: LongInt): Double; cdecl; public name 'ldexp';
begin
  Result := Math.LdExp(value, exponent);
end;

function c_sin(value: Double): Double; cdecl; public name 'sin';
begin
  Result := System.Sin(value);
end;

procedure c_sincos(value: Double; sinus, cosinus: PDouble); cdecl; public name 'sincos';
begin
  sinus^ := System.Sin(value);
  cosinus^ := System.Cos(value);
end;

{$ifdef WINDOWS}
{ The stack probe that gcc calls for a frame larger than a page (the code of libgcc): Windows
  grows the stack page by page through the guard page. In: rax - the size of the frame. }
procedure chkstk_ms; assembler; nostackframe; public name '___chkstk_ms';
asm
  push rcx
  push rax
  cmp rax, $1000
  lea rcx, [rsp + 24]
  jb @last
@next:
  sub rcx, $1000
  or qword ptr [rcx], 0
  sub rax, $1000
  cmp rax, $1000
  ja @next
@last:
  sub rcx, rax
  or qword ptr [rcx], 0
  pop rax
  pop rcx
end;
{$endif}

end.
