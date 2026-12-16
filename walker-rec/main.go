// walker-rec - запись звука, который играет компьютер (то, что идёт на колонки), в MP3.
//
// Пользователь (11.12.2026): «Напиши утилиту для записи звука в аудио тракте в mp3 файл».
// Захват - WASAPI loopback (Windows Vista и новее, с Windows 7), кодирование - shine (каталог mp3,
// LGPL 2). Описание - README.md рядом и HISTORY.md.
//
//	walker-rec                      запись до Enter или Ctrl+C в папку «Музыка» пользователя,
//	                                файл walker-rec_<дата>_<время>.mp3
//	walker-rec -t 30 -o battle.mp3  30 секунд в battle.mp3
//	walker-rec -wav                 ещё и WAV 16 бит рядом (для замеров)
//	walker-rec -list                устройства вывода
package main

import (
	"bufio"
	"flag"
	"fmt"
	"math"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"time"
)

type captureFormat struct {
	rate        int
	channels    int
	device      string
	description string
}

func decibels(peak float64) string {
	if peak < 1e-5 {
		return "  -inf"
	}
	return fmt.Sprintf("%6.1f", 20*math.Log10(peak))
}

func main() {
	output := flag.String("o", "", "файл MP3 (по умолчанию walker-rec_<дата>_<время>.mp3 в папке «Музыка»)")
	seconds := flag.Float64("t", 0, "длительность записи в секундах (0 - до Enter или Ctrl+C)")
	bitrate := flag.Int("b", 192, "скорость MP3, кбит/с (для 44,1 и 48 кГц: 32-320)")
	mono := flag.Bool("mono", false, "один канал")
	device := flag.String("device", "", "часть названия устройства вывода (по умолчанию - устройство Windows по умолчанию)")
	saveWAV := flag.Bool("wav", false, "ещё и WAV 16 бит с тем же именем")
	list := flag.Bool("list", false, "показать устройства вывода и выйти")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "walker-rec - запись звука, который играет компьютер, в MP3 (Windows 7 и новее).")
		fmt.Fprintln(os.Stderr, "Остановка: Enter или Ctrl+C, или -t.")
		flag.PrintDefaults()
	}
	flag.Parse()
	if *list {
		if err := listDevices(); err != nil {
			fmt.Fprintln(os.Stderr, "ошибка:", err)
			os.Exit(1)
		}
		return
	}
	// запуск двойным щелчком (без параметров): окно не закрывается сразу, видно, куда записано
	launchedBare := len(os.Args) == 1
	err := record(*output, *seconds, *bitrate, *mono, *device, *saveWAV)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ошибка:", err)
	}
	if launchedBare {
		fmt.Println("Enter - закрыть окно")
		bufio.NewReader(os.Stdin).ReadString('\n')
	}
	if err != nil {
		os.Exit(1)
	}
}

// defaultOutput - папка «Музыка» пользователя (если её нет - текущая) и имя по дате и времени.
func defaultOutput() string {
	name := time.Now().Format("walker-rec_2006-01-02_15-04-05") + ".mp3"
	if home, err := os.UserHomeDir(); err == nil {
		music := filepath.Join(home, "Music")
		if info, err := os.Stat(music); err == nil && info.IsDir() {
			return filepath.Join(music, name)
		}
	}
	return name
}

func record(output string, seconds float64, bitrate int, mono bool, device string, saveWAV bool) error {
	if output == "" {
		output = defaultOutput()
	}

	stop := make(chan struct{})
	ready := make(chan captureFormat, 1)
	chunks := make(chan []float32, 256)
	captureDone := make(chan error, 1)
	go func() {
		captureDone <- capture(device, stop, ready, chunks)
		close(chunks)
	}()

	var format captureFormat
	select {
	case format = <-ready:
	case err := <-captureDone:
		return err
	}

	outChannels := 2
	if mono {
		outChannels = 1
	}
	rate := targetRate(format.rate)
	file, err := os.Create(output)
	if err != nil {
		close(stop)
		return err
	}
	encoder, err := newMP3Writer(file, rate, outChannels, bitrate)
	if err != nil {
		close(stop)
		file.Close()
		os.Remove(output)
		return err
	}
	var wav *wavWriter
	if saveWAV {
		wavPath := strings.TrimSuffix(output, ".mp3") + ".wav"
		if wav, err = newWAVWriter(wavPath, rate, outChannels); err != nil {
			close(stop)
			file.Close()
			return err
		}
	}
	var sampler *resampler
	if rate != format.rate {
		sampler = newResampler(format.rate, rate, outChannels)
	}

	fmt.Printf("устройство: %s (%s)\n", format.device, format.description)
	fmt.Printf("файл: %s - %d Гц, %d кан., %d кбит/с\n", output, rate, outChannels, bitrate)
	if seconds > 0 {
		fmt.Printf("запись %.0f с (Enter или Ctrl+C - раньше)\n", seconds)
	} else {
		fmt.Println("запись; Enter или Ctrl+C - остановить")
	}

	// остановка: Enter, Ctrl+C, время
	stopRequest := make(chan struct{}, 3)
	go func() {
		bufio.NewReader(os.Stdin).ReadString('\n')
		stopRequest <- struct{}{}
	}()
	interrupt := make(chan os.Signal, 1)
	signal.Notify(interrupt, os.Interrupt)
	go func() {
		<-interrupt
		stopRequest <- struct{}{}
	}()
	if seconds > 0 {
		go func() {
			time.Sleep(time.Duration(seconds * float64(time.Second)))
			stopRequest <- struct{}{}
		}()
	}
	go func() {
		<-stopRequest
		close(stop)
	}()

	var written int64 // кадров в файле
	peak := make([]float64, outChannels)
	totalPeak := make([]float64, outChannels)
	nextReport := time.Now().Add(time.Second)
	for chunk := range chunks {
		samples := downmix(chunk, format.channels, outChannels)
		if sampler != nil {
			samples = sampler.process(samples)
		}
		pcm := toInt16(samples, outChannels, peak)
		if err := encoder.write(pcm); err != nil {
			return err
		}
		if wav != nil {
			if err := wav.write(pcm); err != nil {
				return err
			}
		}
		written += int64(len(pcm) / outChannels)
		if time.Now().After(nextReport) {
			line := fmt.Sprintf("\r%6.1f с  пик, дБ:", float64(written)/float64(rate))
			for channel := range peak {
				line += " " + decibels(peak[channel])
				if peak[channel] > totalPeak[channel] {
					totalPeak[channel] = peak[channel]
				}
				peak[channel] = 0
			}
			fmt.Print(line + "   ")
			nextReport = nextReport.Add(time.Second)
		}
	}
	captureErr := <-captureDone
	if err := encoder.finish(); err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	if wav != nil {
		if err := wav.close(); err != nil {
			return err
		}
	}
	for channel := range peak {
		if peak[channel] > totalPeak[channel] {
			totalPeak[channel] = peak[channel]
		}
	}
	summary := fmt.Sprintf("\nзаписано %.1f с в %s; наибольший пик, дБ:", float64(written)/float64(rate), output)
	for _, value := range totalPeak {
		summary += " " + strings.TrimSpace(decibels(value))
	}
	fmt.Println(summary)
	if totalPeak[0] >= 0.999 {
		fmt.Println("внимание: были перегрузки (пик 0 дБ) - звук обрезан")
	}
	return captureErr
}
