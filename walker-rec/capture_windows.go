//go:build windows

package main

// Захват того, что играет устройство вывода: WASAPI в режиме loopback (Windows Vista и новее,
// https://learn.microsoft.com/windows/win32/coreaudio/loopback-recording). Опрос по таймеру, а не по
// событию: в Windows 7 событие для loopback не приходит. Интерфейсы COM - github.com/moutend/go-wca
// (MIT).

import (
	"fmt"
	"runtime"
	"strings"
	"time"
	"unsafe"

	"github.com/go-ole/go-ole"
	"github.com/moutend/go-wca/pkg/wca"
)

const (
	waveFormatPCM        = 1
	waveFormatFloat      = 3
	waveFormatExtensible = 0xFFFE
	bufferDuration       = 2 * 10000000 // 2 с в единицах по 100 нс
	pollInterval         = 10 * time.Millisecond
	silenceLag           = 0.1 // с: если данных нет дольше, пропуск заполняется тишиной
)

type renderDevice struct {
	name   string
	device *wca.IMMDevice
}

func deviceName(device *wca.IMMDevice) string {
	var store *wca.IPropertyStore
	if err := device.OpenPropertyStore(wca.STGM_READ, &store); err != nil {
		return "?"
	}
	defer store.Release()
	var value wca.PROPVARIANT
	if err := store.GetValue(&wca.PKEY_Device_FriendlyName, &value); err != nil {
		return "?"
	}
	return value.String()
}

// renderDevices - активные устройства вывода; первое - устройство по умолчанию.
func renderDevices(enumerator *wca.IMMDeviceEnumerator) ([]renderDevice, error) {
	var devices []renderDevice
	var defaultDevice *wca.IMMDevice
	if err := enumerator.GetDefaultAudioEndpoint(wca.ERender, wca.EConsole, &defaultDevice); err != nil {
		return nil, fmt.Errorf("нет устройства вывода звука по умолчанию: %v", err)
	}
	devices = append(devices, renderDevice{deviceName(defaultDevice), defaultDevice})
	var collection *wca.IMMDeviceCollection
	if err := enumerator.EnumAudioEndpoints(wca.ERender, wca.DEVICE_STATE_ACTIVE, &collection); err == nil {
		defer collection.Release()
		var count uint32
		collection.GetCount(&count)
		for index := uint32(0); index < count; index++ {
			var device *wca.IMMDevice
			if collection.Item(index, &device) == nil {
				devices = append(devices, renderDevice{deviceName(device), device})
			}
		}
	}
	return devices, nil
}

func withEnumerator(work func(*wca.IMMDeviceEnumerator) error) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := ole.CoInitializeEx(0, ole.COINIT_APARTMENTTHREADED); err != nil {
		return fmt.Errorf("COM: %v", err)
	}
	defer ole.CoUninitialize()
	var enumerator *wca.IMMDeviceEnumerator
	if err := wca.CoCreateInstance(wca.CLSID_MMDeviceEnumerator, 0, wca.CLSCTX_ALL, wca.IID_IMMDeviceEnumerator, &enumerator); err != nil {
		return fmt.Errorf("MMDeviceEnumerator: %v", err)
	}
	defer enumerator.Release()
	return work(enumerator)
}

func listDevices() error {
	return withEnumerator(func(enumerator *wca.IMMDeviceEnumerator) error {
		devices, err := renderDevices(enumerator)
		if err != nil {
			return err
		}
		fmt.Printf("по умолчанию: %s\n", devices[0].name)
		for _, device := range devices[1:] {
			fmt.Printf("  %s\n", device.name)
		}
		return nil
	})
}

// sampleReader переводит буфер WASAPI в float32 по формату устройства.
func sampleReader(format *wca.WAVEFORMATEX) (func(data unsafe.Pointer, samples int) []float32, error) {
	tag := int(format.WFormatTag)
	if tag == waveFormatExtensible && format.CbSize >= 22 {
		raw := (*[40]byte)(unsafe.Pointer(format))
		tag = int(raw[24]) | int(raw[25])<<8 // SubFormat.Data1: 1 - PCM, 3 - float
	}
	bits := int(format.WBitsPerSample)
	switch {
	case tag == waveFormatFloat && bits == 32:
		return func(data unsafe.Pointer, samples int) []float32 {
			result := make([]float32, samples)
			copy(result, unsafe.Slice((*float32)(data), samples))
			return result
		}, nil
	case tag == waveFormatPCM && bits == 16:
		return func(data unsafe.Pointer, samples int) []float32 {
			source := unsafe.Slice((*int16)(data), samples)
			result := make([]float32, samples)
			for index, value := range source {
				result[index] = float32(value) / 32768
			}
			return result
		}, nil
	case tag == waveFormatPCM && bits == 24:
		return func(data unsafe.Pointer, samples int) []float32 {
			source := unsafe.Slice((*byte)(data), samples*3)
			result := make([]float32, samples)
			for index := range result {
				value := int32(source[index*3]) | int32(source[index*3+1])<<8 | int32(int8(source[index*3+2]))<<16
				result[index] = float32(value) / 8388608
			}
			return result
		}, nil
	case tag == waveFormatPCM && bits == 32:
		return func(data unsafe.Pointer, samples int) []float32 {
			source := unsafe.Slice((*int32)(data), samples)
			result := make([]float32, samples)
			for index, value := range source {
				result[index] = float32(value) / 2147483648
			}
			return result
		}, nil
	}
	return nil, fmt.Errorf("формат устройства не поддержан: тег %d, %d бит", tag, bits)
}

// capture пишет куски отсчётов (float32, чередование каналов) в out до закрытия stop. Формат -
// в ready перед первым куском. Пока ничего не играет, Windows данных не даёт: пропуск
// заполняется тишиной по часам, чтобы запись шла в реальном времени.
func capture(nameFilter string, stop <-chan struct{}, ready chan<- captureFormat, out chan<- []float32) error {
	return withEnumerator(func(enumerator *wca.IMMDeviceEnumerator) error {
		devices, err := renderDevices(enumerator)
		if err != nil {
			return err
		}
		chosen := devices[0]
		if nameFilter != "" {
			found := false
			for _, device := range devices[1:] {
				if strings.Contains(strings.ToLower(device.name), strings.ToLower(nameFilter)) {
					chosen, found = device, true
					break
				}
			}
			if !found {
				return fmt.Errorf("нет устройства вывода с «%s» в названии (список: -list)", nameFilter)
			}
		}

		var client *wca.IAudioClient
		if err := chosen.device.Activate(wca.IID_IAudioClient, wca.CLSCTX_ALL, nil, &client); err != nil {
			return fmt.Errorf("IAudioClient: %v", err)
		}
		defer client.Release()
		var format *wca.WAVEFORMATEX
		if err := client.GetMixFormat(&format); err != nil {
			return fmt.Errorf("GetMixFormat: %v", err)
		}
		defer ole.CoTaskMemFree(uintptr(unsafe.Pointer(format)))
		read, err := sampleReader(format)
		if err != nil {
			return err
		}
		if err := client.Initialize(wca.AUDCLNT_SHAREMODE_SHARED, wca.AUDCLNT_STREAMFLAGS_LOOPBACK,
			wca.REFERENCE_TIME(bufferDuration), 0, format, nil); err != nil {
			return fmt.Errorf("IAudioClient.Initialize (loopback): %v", err)
		}
		var captureClient *wca.IAudioCaptureClient
		if err := client.GetService(wca.IID_IAudioCaptureClient, &captureClient); err != nil {
			return fmt.Errorf("IAudioCaptureClient: %v", err)
		}
		defer captureClient.Release()

		channels := int(format.NChannels)
		rate := int(format.NSamplesPerSec)
		ready <- captureFormat{rate: rate, channels: channels, device: chosen.name,
			description: fmt.Sprintf("%d Гц, %d кан., %d бит", rate, channels, format.WBitsPerSample)}
		if err := client.Start(); err != nil {
			return fmt.Errorf("IAudioClient.Start: %v", err)
		}
		defer client.Stop()

		start := time.Now()
		var delivered int64 // кадров отдано
		for {
			select {
			case <-stop:
				return nil
			case <-time.After(pollInterval):
			}
			got := false
			for {
				var packet uint32
				if err := captureClient.GetNextPacketSize(&packet); err != nil {
					return fmt.Errorf("GetNextPacketSize: %v", err)
				}
				if packet == 0 {
					break
				}
				var data *byte
				var frames, flags uint32
				var devicePosition, qpcPosition uint64
				if err := captureClient.GetBuffer(&data, &frames, &flags, &devicePosition, &qpcPosition); err != nil {
					return fmt.Errorf("GetBuffer: %v", err)
				}
				var samples []float32
				if flags&wca.AUDCLNT_BUFFERFLAGS_SILENT != 0 || data == nil {
					samples = make([]float32, int(frames)*channels)
				} else {
					samples = read(unsafe.Pointer(data), int(frames)*channels)
				}
				captureClient.ReleaseBuffer(frames)
				out <- samples
				delivered += int64(frames)
				got = true
			}
			if !got {
				expected := int64(time.Since(start).Seconds() * float64(rate))
				if lag := expected - delivered; lag > int64(silenceLag*float64(rate)) {
					fill := lag - int64(silenceLag*float64(rate)/2)
					out <- make([]float32, int(fill)*channels)
					delivered += fill
				}
			}
		}
	})
}
