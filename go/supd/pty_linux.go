//go:build linux

package main

// One Linux pty for the browser terminal (#593). `tmux attach` refuses to run
// without a terminal, so a session has to be given one: /dev/ptmx allocates the
// pair, the slave becomes the child's controlling terminal, and the master is
// what the dashboard reads and writes. There is no pty module here for the same
// reason there is no WebSocket module: the daemon is built on the phone, and
// this is four ioctls.

import (
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

// Linux's pty ioctls, as asm-generic defines them; Go's syscall package names
// only TIOCSWINSZ.
const (
	tiocgptn   = 0x80045430 // get the pty number of a /dev/ptmx fd
	tiocsptlck = 0x40045431 // unlock the pty so /dev/pts/N can be opened
)

// winSize is struct winsize, the shape TIOCSWINSZ copies in.
type winSize struct {
	Rows uint16
	Cols uint16
	X    uint16
	Y    uint16
}

// openPTY allocates a pty pair. The caller closes both: the slave once the
// child holds it, the master when the terminal ends.
func openPTY() (*os.File, *os.File, error) {
	master, err := os.OpenFile("/dev/ptmx", os.O_RDWR, 0)
	if err != nil {
		return nil, nil, fmt.Errorf("cannot open /dev/ptmx: %w", err)
	}
	var unlock int32
	if err := ioctl(master.Fd(), tiocsptlck, uintptr(unsafe.Pointer(&unlock))); err != nil {
		master.Close()
		return nil, nil, fmt.Errorf("cannot unlock the pty: %w", err)
	}
	var number uint32
	if err := ioctl(master.Fd(), tiocgptn, uintptr(unsafe.Pointer(&number))); err != nil {
		master.Close()
		return nil, nil, fmt.Errorf("cannot read the pty number: %w", err)
	}
	slave, err := os.OpenFile(fmt.Sprintf("/dev/pts/%d", number), os.O_RDWR, 0)
	if err != nil {
		master.Close()
		return nil, nil, fmt.Errorf("cannot open the pty slave: %w", err)
	}
	return master, slave, nil
}

// resizePTY sets the terminal's size. The kernel holds no resize on its own:
// a pty keeps the size it is told, and a child reading it gets the last one.
func resizePTY(master *os.File, cols, rows int) error {
	if cols <= 0 || rows <= 0 || cols > 0xffff || rows > 0xffff {
		return fmt.Errorf("size out of range: %dx%d", cols, rows)
	}
	size := winSize{Rows: uint16(rows), Cols: uint16(cols)}
	return ioctl(master.Fd(), syscall.TIOCSWINSZ, uintptr(unsafe.Pointer(&size)))
}

func ioctl(fd, request, arg uintptr) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, request, arg)
	if errno != 0 {
		return errno
	}
	return nil
}
