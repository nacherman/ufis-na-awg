CC ?= gcc
CFLAGS ?= -O2 -Wall -Wextra
LDFLAGS ?=
TARGET = awg-amp-daemon

$(TARGET): awg_amp_daemon.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f $(TARGET)
