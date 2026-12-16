ifeq ($(origin CC),default)
CC := aarch64-linux-gnu-gcc
endif
CFLAGS ?= -O2 -Wall -Wextra -Werror
LDFLAGS ?= -static

OUT_DIR ?= out
TARGET := $(OUT_DIR)/scrcpy_h264_bridge

all: $(TARGET)

$(TARGET): src/scrcpy_h264_bridge.c
	@mkdir -p $(OUT_DIR)
	$(CC) $(CFLAGS) $< -o $@ $(LDFLAGS)
	aarch64-linux-gnu-strip $@ || true
	sha256sum $@ > $@.sha256

clean:
	rm -rf $(OUT_DIR)

.PHONY: all clean
