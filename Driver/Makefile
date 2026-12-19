RGBASM ?= rgbasm
RGBLINK ?= rgblink
RGBFIX ?= rgbfix

BUILD := build
DRIVER_SOURCES := src/driver.asm src/driver.inc src/periods.inc

.PHONY: all smoke test-rom dsp compiler-template clean
all: $(BUILD)/gbdriver.gb
dsp: $(BUILD)/dsp-demo.gb
smoke: $(BUILD)/smoke.gb
test-rom: $(BUILD)/test.gb
compiler-template: $(BUILD)/compiler-player.gb $(BUILD)/compiler-player.sym $(BUILD)/gbs-player.gb $(BUILD)/gbs-player.sym

$(BUILD):
	mkdir -p "$@"

$(BUILD)/driver.o: $(DRIVER_SOURCES) | $(BUILD)
	$(RGBASM) -Wall -Wextra -I src/ -o "$@" src/driver.asm

$(BUILD)/player.o: src/player.asm src/demo.asm src/driver.inc | $(BUILD)
	$(RGBASM) -Wall -Wextra -I src/ -o "$@" src/player.asm

$(BUILD)/test-player.o: src/player.asm tests/fixtures.asm src/driver.inc | $(BUILD)
	$(RGBASM) -Wall -Wextra -D TEST_ROM=1 -I src/ -I tests/ -o "$@" src/player.asm

$(BUILD)/gbdriver.gb: $(BUILD)/player.o $(BUILD)/driver.o
	$(RGBLINK) -p 0xFF -m $(BUILD)/gbdriver.map -n $(BUILD)/gbdriver.sym -o "$@" $^
	$(RGBFIX) -v -p 0xFF -t "GBDRIVER DEMO" -m 0x00 -r 0x00 "$@"

$(BUILD)/test.gb: $(BUILD)/test-player.o $(BUILD)/driver.o
	$(RGBLINK) -p 0xFF -m $(BUILD)/test.map -n $(BUILD)/test.sym -o "$@" $^
	$(RGBFIX) -v -p 0xFF -t "GBDRIVER TEST" -m 0x00 -r 0x00 "$@"

DSP_SOURCES := src/dsp_player.asm src/dsp_assets.inc src/driver.inc

$(BUILD)/dsp-demo.o: $(DSP_SOURCES) src/demo.asm | $(BUILD)
	$(RGBASM) -Wall -Wextra -I src/ -o "$@" src/dsp_player.asm

$(BUILD)/dsp-demo.gb: $(BUILD)/dsp-demo.o $(BUILD)/driver.o
	$(RGBLINK) -p 0xFF -m $(BUILD)/dsp-demo.map -n $(BUILD)/dsp-demo.sym -o "$@" $^
	$(RGBFIX) -v -p 0xFF -c -t "GBDRIVER DSP" -m 0x00 -r 0x00 "$@"

# The compiler's ROM template is the DSP player; the compiler writes the music
# from bank 1 on and the wave graphs into the ROM0 space after the player.
$(BUILD)/compiler-player.o: $(DSP_SOURCES) | $(BUILD)
	$(RGBASM) -Wall -Wextra -D COMPILED_MUSIC=1 -I src/ -o "$@" src/dsp_player.asm

$(BUILD)/compiler-player.gb $(BUILD)/compiler-player.sym &: $(BUILD)/compiler-player.o $(BUILD)/driver.o src/compiler_player.link Makefile build.ps1
	$(RGBLINK) -p 0xFF -l src/compiler_player.link -m $(BUILD)/compiler-player.map -n $(BUILD)/compiler-player.sym -o "$(BUILD)/compiler-player.gb" $(BUILD)/compiler-player.o $(BUILD)/driver.o
	$(RGBFIX) -v -p 0xFF -c -t "GBDRIVER PLAYER" -m 0x00 -r 0x00 "$(BUILD)/compiler-player.gb"

$(BUILD)/gbs-player.o: src/gbs_player.asm src/driver.inc | $(BUILD)
	$(RGBASM) -Wall -Wextra -I src/ -o "$@" src/gbs_player.asm

$(BUILD)/gbs-player.gb $(BUILD)/gbs-player.sym &: $(BUILD)/gbs-player.o $(BUILD)/driver.o Makefile build.ps1
	$(RGBLINK) -p 0xFF -m $(BUILD)/gbs-player.map -n $(BUILD)/gbs-player.sym -o "$(BUILD)/gbs-player.gb" $(BUILD)/gbs-player.o $(BUILD)/driver.o

$(BUILD)/smoke.o: src/smoke.asm | $(BUILD)
	$(RGBASM) -Wall -Wextra -o "$@" "$<"

$(BUILD)/smoke.gb: $(BUILD)/smoke.o
	$(RGBLINK) -p 0xFF -m $(BUILD)/smoke.map -n $(BUILD)/smoke.sym -o "$@" "$<"
	$(RGBFIX) -v -p 0xFF -t "GBDRIVER TEST" -m 0x00 -r 0x00 "$@"

clean:
	rm -f $(BUILD)/*.o $(BUILD)/*.gb $(BUILD)/*.map $(BUILD)/*.sym
