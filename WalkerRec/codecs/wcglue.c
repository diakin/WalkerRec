/* wcglue.c - WalkerRec (11.12.2026): the decoders and the MP3 encoder behind one small API for Free Pascal.
 *
 * Decoding: WAV (dr_wav), FLAC (dr_flac), MP3 (dr_mp3), Ogg Vorbis (stb_vorbis) - single-file
 * libraries in the public domain (or MIT No Attribution). Encoding: shine (LGPL 2).
 * The file is read through callbacks of the program (wc_read_fn, wc_seek_fn), so that the C code
 * needs no stdio: these objects are linked by Free Pascal with a few C functions written in
 * Pascal (ccrt.pas). Samples come out as interleaved float, -1..1. */

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#define DR_WAV_IMPLEMENTATION
#define DR_WAV_NO_STDIO
#define DR_WAV_NO_WCHAR
#include "dr_wav.h"

#define DR_FLAC_IMPLEMENTATION
#define DR_FLAC_NO_STDIO
#define DR_FLAC_NO_WCHAR
#include "dr_flac.h"

#define DR_MP3_IMPLEMENTATION
#define DR_MP3_NO_STDIO
#include "dr_mp3.h"

#define STB_VORBIS_NO_STDIO
#define STB_VORBIS_NO_PUSHDATA_API
#include "stb_vorbis.c"

#include "shine/shine.h"

typedef size_t (*wc_read_fn)(void *user, void *buffer, size_t bytes);
typedef int (*wc_seek_fn)(void *user, int64_t position); /* from the start; 1 - done */

enum { WC_WAV = 1, WC_FLAC = 2, WC_MP3 = 3, WC_VORBIS = 4 };

typedef struct {
  int format;
  int channels;
  int rate;
  int64_t frames; /* -1: unknown */
} wc_info;

typedef struct {
  int format;
  int channels;
  wc_read_fn read;
  wc_seek_fn seek;
  void *user;
  int64_t position;
  int64_t size;
  drwav wav;
  int wav_open;
  drflac *flac;
  drmp3 *mp3;
  drmp3_seek_point *seek_points;
  stb_vorbis *vorbis;
  unsigned char *memory;
} wc_decoder;

/* the reading of the dr_ libraries: their seek is relative, the program's is absolute */
static size_t source_read(void *user, void *buffer, size_t bytes) {
  wc_decoder *dec = (wc_decoder *)user;
  size_t got = dec->read(dec->user, buffer, bytes);
  dec->position += (int64_t)got;
  return got;
}

static int source_seek(wc_decoder *dec, int64_t offset, int origin) {
  int64_t target = offset;
  if (origin == 1)
    target = dec->position + offset;
  else if (origin == 2)
    target = dec->size + offset;
  if (target < 0 || target > dec->size)
    return 0;
  if (!dec->seek(dec->user, target))
    return 0;
  dec->position = target;
  return 1;
}

/* the origins of the three libraries are numbered alike: SET 0, CUR 1, END 2 */
static drwav_bool32 wav_seek(void *user, int offset, drwav_seek_origin origin) {
  return source_seek((wc_decoder *)user, offset, (int)origin);
}
static drflac_bool32 flac_seek(void *user, int offset, drflac_seek_origin origin) {
  return source_seek((wc_decoder *)user, offset, (int)origin);
}
static drmp3_bool32 mp3_seek(void *user, int offset, drmp3_seek_origin origin) {
  return source_seek((wc_decoder *)user, offset, (int)origin);
}
static drwav_bool32 wav_tell(void *user, drwav_int64 *cursor) {
  *cursor = ((wc_decoder *)user)->position;
  return 1;
}
static drflac_bool32 flac_tell(void *user, drflac_int64 *cursor) {
  *cursor = ((wc_decoder *)user)->position;
  return 1;
}
static drmp3_bool32 mp3_tell(void *user, drmp3_int64 *cursor) {
  *cursor = ((wc_decoder *)user)->position;
  return 1;
}

static int detect(const unsigned char *head, size_t got) {
  if (got >= 12 && (!memcmp(head, "RIFF", 4) || !memcmp(head, "RF64", 4) || !memcmp(head, "riff", 4)) )
    return WC_WAV;
  if (got >= 4 && !memcmp(head, "fLaC", 4))
    return WC_FLAC;
  if (got >= 36 && !memcmp(head, "OggS", 4)) {
    if (!memcmp(head + 28, "\x01vorbis", 7))
      return WC_VORBIS;
    if (!memcmp(head + 28, "\x7f" "FLAC", 5))
      return WC_FLAC;
    return 0;
  }
  return WC_MP3; /* ID3 or a frame: dr_mp3 finds the first frame itself */
}

void wc_close(void *handle);

/* Opens a file of `size` bytes; NULL if the format is not known or the data is broken. */
void *wc_open(wc_read_fn read, wc_seek_fn seek, void *user, int64_t size, wc_info *info) {
  unsigned char head[64];
  size_t got;
  wc_decoder *dec = (wc_decoder *)calloc(1, sizeof(wc_decoder));
  if (!dec)
    return NULL;
  dec->read = read;
  dec->seek = seek;
  dec->user = user;
  dec->size = size;
  got = source_read(dec, head, sizeof(head));
  dec->format = detect(head, got);
  if (!dec->format || !source_seek(dec, 0, 0)) {
    free(dec);
    return NULL;
  }
  info->format = dec->format;
  info->frames = -1;
  switch (dec->format) {
  case WC_WAV:
    if (!drwav_init(&dec->wav, source_read, wav_seek, wav_tell, dec, NULL))
      goto failed;
    dec->wav_open = 1;
    info->channels = dec->wav.channels;
    info->rate = (int)dec->wav.sampleRate;
    info->frames = (int64_t)dec->wav.totalPCMFrameCount;
    break;
  case WC_FLAC:
    dec->flac = drflac_open(source_read, flac_seek, flac_tell, dec, NULL);
    if (!dec->flac)
      goto failed;
    info->channels = dec->flac->channels;
    info->rate = (int)dec->flac->sampleRate;
    info->frames = dec->flac->totalPCMFrameCount ? (int64_t)dec->flac->totalPCMFrameCount : -1;
    break;
  case WC_MP3: {
    drmp3_uint32 points = 1000;
    drmp3_uint64 frames;
    dec->mp3 = (drmp3 *)calloc(1, sizeof(drmp3));
    if (!dec->mp3 || !drmp3_init(dec->mp3, source_read, mp3_seek, mp3_tell, NULL, dec, NULL)) {
      free(dec->mp3);
      dec->mp3 = NULL;
      goto failed;
    }
    info->channels = (int)dec->mp3->channels;
    info->rate = (int)dec->mp3->sampleRate;
    /* the length and a table for quick seeking: one pass over the frame headers */
    dec->seek_points = (drmp3_seek_point *)malloc(points * sizeof(drmp3_seek_point));
    if (dec->seek_points && drmp3_calculate_seek_points(dec->mp3, &points, dec->seek_points) && points > 0)
      drmp3_bind_seek_table(dec->mp3, points, dec->seek_points);
    frames = drmp3_get_pcm_frame_count(dec->mp3);
    info->frames = frames ? (int64_t)frames : -1;
    drmp3_seek_to_pcm_frame(dec->mp3, 0);
    break;
  }
  case WC_VORBIS: {
    /* stb_vorbis reads from memory: the whole file (Ogg files are seldom large) */
    int error = 0;
    stb_vorbis_info vinfo;
    int64_t length;
    if (size <= 0 || size > 1024LL * 1024 * 1024)
      goto failed;
    dec->memory = (unsigned char *)malloc((size_t)size);
    if (!dec->memory || source_read(dec, dec->memory, (size_t)size) != (size_t)size)
      goto failed;
    dec->vorbis = stb_vorbis_open_memory(dec->memory, (int)size, &error, NULL);
    if (!dec->vorbis)
      goto failed;
    vinfo = stb_vorbis_get_info(dec->vorbis);
    info->channels = vinfo.channels;
    info->rate = (int)vinfo.sample_rate;
    length = stb_vorbis_stream_length_in_samples64(dec->vorbis);
    info->frames = length > 0 ? length : -1;
    break;
  }
  }
  if (info->channels < 1 || info->rate < 1000) {
    wc_close(dec);
    return NULL;
  }
  dec->channels = info->channels;
  return dec;
failed:
  wc_close(dec);
  return NULL;
}

/* Up to `frames` frames into `out` (frames * channels floats); 0 at the end. */
int64_t wc_read(void *handle, float *out, int64_t frames) {
  wc_decoder *dec = (wc_decoder *)handle;
  switch (dec->format) {
  case WC_WAV:
    return (int64_t)drwav_read_pcm_frames_f32(&dec->wav, (drwav_uint64)frames, out);
  case WC_FLAC:
    return (int64_t)drflac_read_pcm_frames_f32(dec->flac, (drflac_uint64)frames, out);
  case WC_MP3:
    return (int64_t)drmp3_read_pcm_frames_f32(dec->mp3, (drmp3_uint64)frames, out);
  case WC_VORBIS: {
    int64_t done = 0;
    while (done < frames) {
      int part = frames - done > 65536 ? 65536 : (int)(frames - done);
      int got = stb_vorbis_get_samples_float_interleaved(dec->vorbis, dec->channels,
                                                         out + done * dec->channels,
                                                         part * dec->channels);
      if (got <= 0)
        break;
      done += got;
    }
    return done;
  }
  }
  return 0;
}

/* To the frame `frame` from the start; 1 - done. */
int wc_seek(void *handle, int64_t frame) {
  wc_decoder *dec = (wc_decoder *)handle;
  if (frame < 0)
    frame = 0;
  switch (dec->format) {
  case WC_WAV:
    return drwav_seek_to_pcm_frame(&dec->wav, (drwav_uint64)frame) ? 1 : 0;
  case WC_FLAC:
    return drflac_seek_to_pcm_frame(dec->flac, (drflac_uint64)frame) ? 1 : 0;
  case WC_MP3:
    return drmp3_seek_to_pcm_frame(dec->mp3, (drmp3_uint64)frame) ? 1 : 0;
  case WC_VORBIS:
    return stb_vorbis_seek(dec->vorbis, (unsigned int)frame) ? 1 : 0;
  }
  return 0;
}

void wc_close(void *handle) {
  wc_decoder *dec = (wc_decoder *)handle;
  if (!dec)
    return;
  if (dec->wav_open)
    drwav_uninit(&dec->wav);
  if (dec->flac)
    drflac_close(dec->flac);
  if (dec->mp3) {
    drmp3_uninit(dec->mp3);
    free(dec->mp3);
  }
  free(dec->seek_points);
  if (dec->vorbis)
    stb_vorbis_close(dec->vorbis);
  free(dec->memory);
  free(dec);
}

/* ---- MP3 encoding (shine) ---- */

/* An encoder for 16-bit interleaved input of `rate` Hz (a rate of MPEG audio: 8000..48000) and
 * 1 or 2 channels at `bitrate` kbit/s; NULL if the pair is not valid. *samples_per_pass - the
 * frames of one call of wc_mp3_encode. */
void *wc_mp3_open(int rate, int channels, int bitrate, int *samples_per_pass) {
  shine_config_t config;
  shine_t enc;
  if (shine_check_config(rate, bitrate) < 0 || channels < 1 || channels > 2)
    return NULL;
  shine_set_config_mpeg_defaults(&config.mpeg);
  config.wave.channels = channels;
  config.wave.samplerate = rate;
  config.mpeg.mode = channels == 2 ? SHINE_JOINT_STEREO : SHINE_MONO;
  config.mpeg.bitrate = bitrate;
  enc = shine_initialise(&config);
  if (enc)
    *samples_per_pass = shine_samples_per_pass(enc);
  return enc;
}

/* One pass (samples_per_pass frames); returns the bytes ready (none, one or more frames). */
const unsigned char *wc_mp3_encode(void *enc, const int16_t *samples, int *written) {
  return shine_encode_buffer_interleaved((shine_t)enc, samples, written);
}

const unsigned char *wc_mp3_flush(void *enc, int *written) {
  return shine_flush((shine_t)enc, written);
}

/* The Info frame (the length for players): before the first frame and again over it after
 * wc_mp3_flush; `samples` - the input frames, 0 - all passed. */
const unsigned char *wc_mp3_info(void *enc, long samples, int *written) {
  return shine_info_frame((shine_t)enc, NULL, samples, written);
}

void wc_mp3_close(void *enc) {
  shine_close((shine_t)enc);
}
