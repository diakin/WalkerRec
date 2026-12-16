//go:build !windows

package main

import "errors"

// Захват звука есть только в Windows (WASAPI loopback); здесь собираются проверки кодирования.

func listDevices() error {
	return errors.New("запись звука работает только в Windows")
}

func capture(nameFilter string, stop <-chan struct{}, ready chan<- captureFormat, out chan<- []float32) error {
	return errors.New("запись звука работает только в Windows")
}
