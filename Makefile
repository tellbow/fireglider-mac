# Command-line tool for Linux (also builds on macOS). The Mac app is built by mac/build.sh.
#   make                needs libusb-1.0 dev files and pkg-config (Debian/Ubuntu: libusb-1.0-0-dev pkg-config)
#   make test           flash encoder self-check, no mouse needed
#   sudo make install   binary to $(PREFIX)/bin, udev rule so no root is needed to talk to the mouse
CFLAGS ?= -O2 -Wall -Wextra
PREFIX ?= /usr/local
USB_CFLAGS := $(shell pkg-config --cflags libusb-1.0)
USB_LIBS := $(shell pkg-config --libs libusb-1.0)
SRC := mac/fg.c mac/flash.c mac/fireglider.c

fireglider: $(SRC) mac/fg.h mac/flash.h
	$(CC) $(CFLAGS) $(USB_CFLAGS) $(SRC) $(USB_LIBS) -o $@

test: mac/flash.c mac/flash_test.c mac/flash.h
	$(CC) $(CFLAGS) mac/flash.c mac/flash_test.c -o flash_test
	./flash_test mac/backup/script-1d00-original.bin

install: fireglider
	install -Dm755 fireglider $(DESTDIR)$(PREFIX)/bin/fireglider
	install -Dm644 linux/70-fireglider.rules $(DESTDIR)/etc/udev/rules.d/70-fireglider.rules
	@echo "Now run: sudo udevadm control --reload && sudo udevadm trigger, then replug the mouse."

clean:
	rm -f fireglider flash_test

.PHONY: test install clean
