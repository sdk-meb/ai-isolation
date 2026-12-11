# Stage build/ (the flat layout, see stage.sh), then compile the two helpers into it.
# aisup needs the seccomp headers:  sudo apt install libseccomp-dev
CC     ?= cc
CFLAGS ?= -O2 -Wall -Wextra

all:
	bash stage.sh
	$(CC) $(CFLAGS) -o build/aisup src/aisup.c -lseccomp
	$(CC) $(CFLAGS) -o build/aiaudio src/aiaudio.c

clean:
	rm -rf build

test:
	bash tests/conf-merge.sh

.PHONY: all clean test
