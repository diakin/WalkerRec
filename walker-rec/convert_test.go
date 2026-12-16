package main

import (
	"bytes"
	"encoding/binary"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// sine - стерео float32: левый канал freqLeft, правый freqRight, амплитуда 0.5.
func sine(rate, frames int, freqLeft, freqRight float64) []float32 {
	samples := make([]float32, frames*2)
	for frame := 0; frame < frames; frame++ {
		phase := float64(frame) / float64(rate)
		samples[frame*2] = float32(0.5 * math.Sin(2*math.Pi*freqLeft*phase))
		samples[frame*2+1] = float32(0.5 * math.Sin(2*math.Pi*freqRight*phase))
	}
	return samples
}

// encode пропускает звук через тот же путь, что и запись, кусками неровной длины.
func encode(t *testing.T, input []float32, inRate, inChannels, outChannels, bitrate int) ([]byte, int) {
	t.Helper()
	rate := targetRate(inRate)
	var output bytes.Buffer
	writer, err := newMP3Writer(&output, rate, outChannels, bitrate)
	if err != nil {
		t.Fatal(err)
	}
	var sampler *resampler
	if rate != inRate {
		sampler = newResampler(inRate, rate, outChannels)
	}
	peak := make([]float64, outChannels)
	chunk := 441 * inChannels // как пакеты WASAPI по 10 мс
	for start := 0; start < len(input); start += chunk {
		end := start + chunk
		if end > len(input) {
			end = len(input)
		}
		samples := downmix(input[start:end], inChannels, outChannels)
		if sampler != nil {
			samples = sampler.process(samples)
		}
		if err := writer.write(toInt16(samples, outChannels, peak)); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.finish(); err != nil {
		t.Fatal(err)
	}
	return output.Bytes(), rate
}

// mp3Frames считает кадры по заголовкам, проходя файл от кадра к кадру.
func mp3Frames(t *testing.T, data []byte) int {
	t.Helper()
	bitrates := map[int][]int{
		1: {0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320},
		2: {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160},
	}
	rates := map[int][]int{3: {44100, 48000, 32000}, 2: {22050, 24000, 16000}, 0: {11025, 12000, 8000}}
	frames, offset := 0, 0
	for offset+4 <= len(data) {
		header := binary.BigEndian.Uint32(data[offset:])
		if header>>21 != 0x7FF {
			t.Fatalf("нет заголовка кадра на смещении %d (кадр %d)", offset, frames)
		}
		version := int(header>>19) & 3
		table := 1
		perFrame := 144
		if version != 3 {
			table, perFrame = 2, 72
		}
		bitrate := bitrates[table][int(header>>12)&15] * 1000
		rate := rates[version][int(header>>10)&3]
		padding := int(header>>9) & 1
		offset += perFrame*bitrate/rate + padding
		frames++
	}
	if offset != len(data) {
		t.Fatalf("последний кадр обрезан: %d из %d байт", offset, len(data))
	}
	return frames
}

func TestEncodeFrames(t *testing.T) {
	for _, rate := range []int{48000, 44100, 22050} {
		input := sine(rate, rate, 440, 1000)
		data, _ := encode(t, input, rate, 2, 2, 128)
		perChannel := 1152
		if rate < 32000 {
			perChannel = 576
		}
		want := (rate + perChannel - 1) / perChannel
		if got := mp3Frames(t, data); got != want {
			t.Errorf("%d Гц: кадров %d, ожидалось %d", rate, got, want)
		}
	}
}

func TestDownmixSurround(t *testing.T) {
	// 5.1: сигнал только в центре - одинаков в обоих каналах
	surround := []float32{0, 0, 1, 0.9, 0, 0}
	result := downmix(surround, 6, 2)
	if result[0] != result[1] || result[0] < 0.7 {
		t.Errorf("центр 5.1 сведён неверно: %v", result)
	}
	mono := downmix([]float32{0.2, 0.6}, 2, 1)
	if math.Abs(float64(mono[0])-0.4) > 1e-6 {
		t.Errorf("моно: %v", mono)
	}
}

func TestResampleLength(t *testing.T) {
	sampler := newResampler(96000, 48000, 2)
	total := 0
	for part := 0; part < 100; part++ {
		total += len(sampler.process(make([]float32, 960*2))) / 2
	}
	if total < 47990 || total > 48000 {
		t.Errorf("96000 -> 48000: %d кадров из 96000", total)
	}
	if targetRate(96000) != 48000 || targetRate(88200) != 44100 || targetRate(44100) != 44100 {
		t.Error("targetRate")
	}
}

// TestDecodeFFmpeg - если есть ffmpeg: файл читается, длина и тон совпадают.
func TestDecodeFFmpeg(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("нет ffmpeg")
	}
	const rate = 48000
	input := sine(96000, 96000*2, 440, 440) // 2 с, 96 кГц - через смену частоты
	data, outRate := encode(t, input, 96000, 2, 2, 192)
	if outRate != rate {
		t.Fatalf("частота %d", outRate)
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "test.mp3")
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	raw, err := exec.Command(ffmpeg, "-v", "error", "-i", path, "-f", "s16le", "-ac", "1", "-").Output()
	if err != nil {
		t.Fatalf("ffmpeg: %v", err)
	}
	decoded := make([]int16, len(raw)/2)
	binary.Read(bytes.NewReader(raw), binary.LittleEndian, decoded)
	seconds := float64(len(decoded)) / rate
	if seconds < 1.95 || seconds > 2.1 {
		t.Errorf("длительность %.3f с", seconds)
	}
	// частота по переходам через ноль на средней секунде
	crossings := 0
	for index := rate/2 + 1; index < rate*3/2; index++ {
		if (decoded[index-1] < 0) != (decoded[index] < 0) {
			crossings++
		}
	}
	if crossings < 870 || crossings > 890 {
		t.Errorf("переходов через ноль за секунду %d, у 440 Гц - 880", crossings)
	}
	var peak int16
	for _, value := range decoded[rate/2 : rate*3/2] {
		if value > peak {
			peak = value
		}
	}
	if peak < 14000 || peak > 19000 {
		t.Errorf("пик %d, ожидалось около 16384", peak)
	}
}
