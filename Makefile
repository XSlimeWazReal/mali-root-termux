# mali-root-termux — single-file static ARMv7 loader for pure Termux (no adb shell).
# Embeds an ionx-core daemon (default socket /data/local/tmp/.ionxsock) and the
# page-table child logic inside one executable.

PROJECT_ROOT := $(CURDIR)
BUILD := $(PROJECT_ROOT)/build
IONX_CORE_DIR ?= vendor/ionx-core
IONX_CORE_SRC := $(IONX_CORE_DIR)/src/ionx_core.c

NDK_HOST_TAG ?= linux-x86_64
NDK_ROOT ?= $(if $(ANDROID_NDK_HOME),$(ANDROID_NDK_HOME),/opt/android-ndk)
NDK_BIN := $(NDK_ROOT)/toolchains/llvm/prebuilt/$(NDK_HOST_TAG)/bin

CC64 ?= $(NDK_BIN)/aarch64-linux-android29-clang
CC32 ?= $(NDK_BIN)/armv7a-linux-androideabi29-clang

# Must match the proven exploit build flags (64-bit off_t is essential on 32-bit).
CFLAGS32 := -O2 -static -D_FILE_OFFSET_BITS=64 -Wall -Wno-unused-variable -Wno-unused-but-set-variable -Wno-format -Wno-unused-function
DAEMON_SOCK := /data/local/tmp/.ionxsock

IONX_DAEMON := $(BUILD)/ionx_core_daemon
CHILD_OBJ := $(BUILD)/pte_child.o
MAIN_OBJ := $(BUILD)/main.o
EMBED_OBJ := $(BUILD)/embedded_ionx.o
TARGET_BIN := $(BUILD)/mali-root-termux

.PHONY: all clean info

all: $(TARGET_BIN)

$(BUILD):
	mkdir -p $@

$(IONX_CORE_SRC):
	git submodule update --init $(IONX_CORE_DIR)

$(IONX_DAEMON): $(IONX_CORE_SRC) | $(BUILD)
	$(CC64) -O2 -fPIE -pie -DIONX_DEFAULT_SOCK='"$(DAEMON_SOCK)"' $< -o $@

$(CHILD_OBJ): src/pte_child.c | $(BUILD)
	$(CC32) $(CFLAGS32) -Dmain=pte_child_main -c $< -o $@

$(MAIN_OBJ): src/main.c | $(BUILD)
	$(CC32) $(CFLAGS32) -c $< -o $@

$(EMBED_OBJ): src/embedded_ionx.S $(IONX_DAEMON) | $(BUILD)
	$(CC32) -c src/embedded_ionx.S -o $@

$(TARGET_BIN): $(MAIN_OBJ) $(CHILD_OBJ) $(EMBED_OBJ)
	$(CC32) -static -o $@ $(MAIN_OBJ) $(CHILD_OBJ) $(EMBED_OBJ) -pthread
	@echo "Built single-file binary: $@"
	@ls -l $@

clean:
	rm -rf $(BUILD)

info:
	@echo CC32=$(CC32)
	@echo CC64=$(CC64)
	@echo IONX_CORE_SRC=$(IONX_CORE_SRC)
