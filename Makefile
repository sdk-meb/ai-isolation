# Build the seccomp exec supervisor and the microphone / speaker guard.
# aisup needs the headers:  sudo apt install libseccomp-dev
CC     ?= cc
CFLAGS ?= -O2 -Wall -Wextra

all: aisup aiaudio

aisup: aisup.c
	$(CC) $(CFLAGS) -o $@ $< -lseccomp

aiaudio: aiaudio.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f aisup aiaudio

.PHONY: all clean
