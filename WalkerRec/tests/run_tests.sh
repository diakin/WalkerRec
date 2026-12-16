#!/bin/sh
# WalkerRec: checks of the codecs on Linux (the same C code as in the Windows program, linked by
# Free Pascal the same way). Needs: fpc 3.2, gcc, ffmpeg (with libvorbis), python3 with numpy.
#
#   WalkerRec/tests/run_tests.sh
#
# 1. MP3 from the encoder: ffmpeg reads it; the length, the tones (440 and 1000 Hz) and the level.
# 2. Files made by ffmpeg (WAV 16 and 24 bit, FLAC, Ogg Vorbis, MP3 by LAME, mono and 5.1): the
#    decoder gives the same samples as ffmpeg; seeking to 1 s gives the samples from 1 s.
# 3. The start by sound and the stop after 1 s of silence (recorder.pas).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
WORK=${WORK:-/tmp/walkerrec_tests}
rm -rf "$WORK"
mkdir -p "$WORK/units"
"$ROOT/codecs/build_codecs.sh" linux64 > /dev/null
fpc -MObjFPC -Scghi -O2 -vew -Fu"$ROOT" -Fo"$ROOT/codecs/linux64" -FU"$WORK/units" \
  -o"$WORK/codectest" "$HERE/codectest.lpr" > "$WORK/fpc.log" || { cat "$WORK/fpc.log"; exit 1; }
cd "$WORK"
TEST=./codectest

for setup in "48000 2 192" "44100 2 128" "22050 1 64"; do
  set -- $setup
  $TEST encode enc_$1.mp3 $1 $2 $3 2.0 > /dev/null
  ffmpeg -v error -i enc_$1.mp3 -f f32le -acodec pcm_f32le ref_enc_$1.f32
  $TEST decode enc_$1.mp3 our_enc_$1.f32 > info_enc_$1.txt
  python3 "$HERE/check.py" encoded enc_$1 $1 $2
done

ffmpeg -v error -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=3" \
  -f lavfi -i "sine=frequency=660:sample_rate=44100:duration=3" -filter_complex amerge=inputs=2 src.wav
ffmpeg -v error -i src.wav -c:a pcm_s16le f_s16.wav
ffmpeg -v error -i src.wav -c:a pcm_s24le f_s24.wav
ffmpeg -v error -i src.wav -c:a flac f_flac.flac
ffmpeg -v error -i src.wav -c:a libvorbis -q:a 5 f_ogg.ogg
ffmpeg -v error -i src.wav -c:a libmp3lame -b:a 192k f_lame.mp3
ffmpeg -v error -i src.wav -ac 1 -c:a libvorbis f_mono.ogg
ffmpeg -v error -f lavfi -i "sine=frequency=500:sample_rate=48000:duration=2" -af "pan=5.1|c0=c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0" -c:a flac f_51.flac
for file in f_s16.wav f_s24.wav f_flac.flac f_ogg.ogg f_lame.mp3 f_mono.ogg f_51.flac; do
  name=${file%.*}
  ffmpeg -v error -i $file -f f32le -acodec pcm_f32le ref_$name.f32
  $TEST decode $file our_$name.f32 > info_$name.txt
  read channels rate frames total format < info_$name.txt
  start=$rate
  $TEST seek $file $start 4096 seek_$name.f32 > /dev/null
  python3 "$HERE/check.py" decoded $name $channels $rate $format
done
# The start by sound: two pieces of sound -> two files (or one, without waiting for more).
mkdir -p vad1 vad0
$TEST vad vad1 1
$TEST vad vad0 0
echo "все проверки пройдены"
