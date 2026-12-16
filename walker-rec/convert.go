package main

// Звук от захвата к файлу: сведение каналов, смена частоты, 16 бит, кодирование MP3 кадрами и WAV.

import (
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"os"

	"github.com/diakin/WalkerRec/walker-rec/mp3"
)

// mp3Rates - частоты, которые принимает кодировщик shine (MPEG-1, 2, 2.5).
var mp3Rates = []int{48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000}

func mp3RateSupported(rate int) bool {
	for _, supported := range mp3Rates {
		if supported == rate {
			return true
		}
	}
	return false
}

// targetRate - частота файла: своя, если кодировщик её знает, иначе 48000 или 44100 (кратная).
func targetRate(rate int) int {
	if mp3RateSupported(rate) {
		return rate
	}
	if rate%44100 == 0 {
		return 44100
	}
	return 48000
}

// downmix сводит кадры из channels каналов в outChannels (1 или 2). Для 5.1 и 7.1 (порядок
// Windows: FL FR FC LFE BL BR SL SR) центр и тылы подмешиваются с 0.707, сабвуфер не берётся;
// громкие места ограничит toInt16.
func downmix(samples []float32, channels, outChannels int) []float32 {
	frames := len(samples) / channels
	result := make([]float32, frames*outChannels)
	for frame := 0; frame < frames; frame++ {
		in := samples[frame*channels : frame*channels+channels]
		var left, right float32
		switch {
		case channels == 1:
			left, right = in[0], in[0]
		case channels >= 6:
			const side = 0.7071
			left = in[0] + side*in[2] + side*in[4]
			right = in[1] + side*in[2] + side*in[5]
			if channels >= 8 {
				left += side * in[6]
				right += side * in[7]
			}
		default:
			for index := 0; index < channels; index++ {
				if index%2 == 0 {
					left += in[index]
				} else {
					right += in[index]
				}
			}
			left /= float32((channels + 1) / 2)
			right /= float32(channels / 2)
		}
		if outChannels == 1 {
			result[frame] = (left + right) * 0.5
		} else {
			result[frame*2] = left
			result[frame*2+1] = right
		}
	}
	return result
}

// resampler меняет частоту потоком: перед прореживанием - скользящее среднее по окну отношения
// частот (грубый фильтр от наложения), затем линейная интерполяция. Для записи пробы звука игры
// этого хватает; при частоте, которую знает кодировщик, не используется.
type resampler struct {
	channels int
	step     float64   // входных кадров на выходной
	position float64   // позиция следующего выходного кадра от начала history
	history  []float32 // необработанный хвост (кадры), уже сглаженный
	window   int
	averages []float64 // суммы окна по каналам
	recent   []float32 // последние window входных кадров
}

func newResampler(inRate, outRate, channels int) *resampler {
	step := float64(inRate) / float64(outRate)
	window := int(math.Ceil(step))
	if window < 1 {
		window = 1
	}
	return &resampler{channels: channels, step: step, window: window,
		averages: make([]float64, channels), recent: make([]float32, 0, window*channels)}
}

func (sampler *resampler) process(samples []float32) []float32 {
	channels := sampler.channels
	// сглаживание
	for frame := 0; frame+channels <= len(samples); frame += channels {
		sampler.recent = append(sampler.recent, samples[frame:frame+channels]...)
		for channel := 0; channel < channels; channel++ {
			sampler.averages[channel] += float64(samples[frame+channel])
		}
		if len(sampler.recent) > sampler.window*channels {
			for channel := 0; channel < channels; channel++ {
				sampler.averages[channel] -= float64(sampler.recent[channel])
			}
			sampler.recent = sampler.recent[channels:]
		}
		count := float64(len(sampler.recent) / channels)
		for channel := 0; channel < channels; channel++ {
			sampler.history = append(sampler.history, float32(sampler.averages[channel]/count))
		}
	}
	// интерполяция
	var result []float32
	historyFrames := len(sampler.history) / channels
	for sampler.position+1 < float64(historyFrames) {
		base := int(sampler.position)
		fraction := float32(sampler.position - float64(base))
		for channel := 0; channel < channels; channel++ {
			first := sampler.history[base*channels+channel]
			second := sampler.history[(base+1)*channels+channel]
			result = append(result, first+(second-first)*fraction)
		}
		sampler.position += sampler.step
	}
	used := int(sampler.position)
	if used > 0 {
		sampler.history = append(sampler.history[:0], sampler.history[used*channels:]...)
		sampler.position -= float64(used)
	}
	return result
}

// toInt16 - в 16 бит с ограничением; peak - наибольшая амплитуда по каналам (0..1).
func toInt16(samples []float32, channels int, peak []float64) []int16 {
	result := make([]int16, len(samples))
	for index, value := range samples {
		amplitude := math.Abs(float64(value))
		if amplitude > peak[index%channels] {
			peak[index%channels] = amplitude
		}
		if value > 1 {
			value = 1
		} else if value < -1 {
			value = -1
		}
		result[index] = int16(math.Round(float64(value) * 32767))
	}
	return result
}

// mp3Writer кодирует ровно по кадру (1152 или 576 отсчётов на канал); остаток ждёт следующей
// порции, в конце дополняется тишиной.
type mp3Writer struct {
	encoder  *mp3.Encoder
	out      io.Writer
	channels int
	frame    int // отсчётов на кадр всех каналов
	pending  []int16
}

func newMP3Writer(out io.Writer, rate, channels, bitrate int) (*mp3Writer, error) {
	if _, err := mp3.CheckConfig(rate, bitrate); err != nil {
		return nil, fmt.Errorf("MP3 %d Гц, %d кбит/с: %v", rate, bitrate, err)
	}
	encoder := mp3.NewEncoderBitrate(rate, channels, bitrate)
	perChannel := 1152
	if rate < 32000 {
		perChannel = 576 // MPEG-2 и 2.5: одна гранула в кадре
	}
	return &mp3Writer{encoder: encoder, out: out, channels: channels, frame: perChannel * channels}, nil
}

func (writer *mp3Writer) write(samples []int16) error {
	writer.pending = append(writer.pending, samples...)
	for len(writer.pending) >= writer.frame {
		data, written := writer.encoder.EncodeBufferInterleaved(writer.pending[:writer.frame])
		if _, err := writer.out.Write(data[:written]); err != nil {
			return err
		}
		writer.pending = writer.pending[writer.frame:]
	}
	return nil
}

func (writer *mp3Writer) finish() error {
	if len(writer.pending) > 0 {
		padding := make([]int16, writer.frame-len(writer.pending))
		if err := writer.write(padding); err != nil {
			return err
		}
	}
	data, written := writer.encoder.Flush()
	_, err := writer.out.Write(data[:written])
	return err
}

// wavWriter - 16 бит PCM; размеры в заголовке дописываются в close.
type wavWriter struct {
	file     *os.File
	channels int
	rate     int
	bytes    uint32
}

func newWAVWriter(path string, rate, channels int) (*wavWriter, error) {
	file, err := os.Create(path)
	if err != nil {
		return nil, err
	}
	writer := &wavWriter{file: file, channels: channels, rate: rate}
	return writer, writer.header()
}

func (writer *wavWriter) header() error {
	if _, err := writer.file.Seek(0, io.SeekStart); err != nil {
		return err
	}
	header := make([]byte, 44)
	copy(header[0:], "RIFF")
	binary.LittleEndian.PutUint32(header[4:], 36+writer.bytes)
	copy(header[8:], "WAVEfmt ")
	binary.LittleEndian.PutUint32(header[16:], 16)
	binary.LittleEndian.PutUint16(header[20:], 1)
	binary.LittleEndian.PutUint16(header[22:], uint16(writer.channels))
	binary.LittleEndian.PutUint32(header[24:], uint32(writer.rate))
	binary.LittleEndian.PutUint32(header[28:], uint32(writer.rate*writer.channels*2))
	binary.LittleEndian.PutUint16(header[32:], uint16(writer.channels*2))
	binary.LittleEndian.PutUint16(header[34:], 16)
	copy(header[36:], "data")
	binary.LittleEndian.PutUint32(header[40:], writer.bytes)
	_, err := writer.file.Write(header)
	return err
}

func (writer *wavWriter) write(samples []int16) error {
	if err := binary.Write(writer.file, binary.LittleEndian, samples); err != nil {
		return err
	}
	writer.bytes += uint32(len(samples) * 2)
	return nil
}

func (writer *wavWriter) close() error {
	if err := writer.header(); err != nil {
		writer.file.Close()
		return err
	}
	return writer.file.Close()
}
