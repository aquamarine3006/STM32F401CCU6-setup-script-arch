TARGET    = main
CC        = arm-none-eabi-gcc
OBJCOPY   = arm-none-eabi-objcopy
SIZE      = arm-none-eabi-size

PROJ_DIR  := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
BUILD_DIR := $(PROJ_DIR)build

SRCS_C    := $(wildcard $(PROJ_DIR)SOURCE/*.c)
SRCS_S    := $(wildcard $(PROJ_DIR)SOURCE/*.s)
STARTUP_S := $(PROJ_DIR)startup_stm32f401xc.s

OBJS_C    := $(patsubst $(PROJ_DIR)%.c, $(BUILD_DIR)/%.o, $(SRCS_C))
OBJS_S    := $(patsubst $(PROJ_DIR)%.s, $(BUILD_DIR)/%.o, $(SRCS_S))
OBJS_ST   := $(BUILD_DIR)/startup_stm32f401xc.o
OBJS      := $(OBJS_C) $(OBJS_S) $(OBJS_ST)

LDSCRIPT  := $(PROJ_DIR)STM32F401CCU6.ld

# All three flags must be identical everywhere (compile / assemble / link)
CPU_FLAGS := -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard

CFLAGS  := $(CPU_FLAGS) \
           -Og -g3 \
           -Wall -Wextra \
           -ffunction-sections -fdata-sections \
           -MMD -MP \
           -I$(PROJ_DIR)INCLUDE

# Plain .s files: assembled with same CPU flags, no C preprocessor
ASFLAGS := $(CPU_FLAGS) -g3

LDFLAGS := -T$(LDSCRIPT) \
           $(CPU_FLAGS) \
           --specs=nano.specs \
           --specs=nosys.specs \
           -Wl,--gc-sections \
           -Wl,-Map=$(BUILD_DIR)/$(TARGET).map

all: $(BUILD_DIR)/$(TARGET).elf $(BUILD_DIR)/$(TARGET).bin
	@$(SIZE) $<

$(BUILD_DIR)/$(TARGET).elf: $(OBJS)
	$(CC) $(LDFLAGS) -o $@ $^

$(BUILD_DIR)/$(TARGET).bin: $(BUILD_DIR)/$(TARGET).elf
	$(OBJCOPY) -O binary $< $@

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.c | $(BUILD_DIR)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.s | $(BUILD_DIR)
	@mkdir -p $(dir $@)
	$(CC) $(ASFLAGS) -c -o $@ $<

$(OBJS_ST): $(STARTUP_S) | $(BUILD_DIR)
	$(CC) $(ASFLAGS) -c -o $@ $<

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

-include $(OBJS_C:.o=.d)

flash: $(BUILD_DIR)/$(TARGET).bin
	openocd -f "$(PROJ_DIR)openocd.cfg" \
	        -c "init" \
	        -c "reset halt" \
	        -c "program \"$<\" 0x08000000 verify" \
	        -c "reset run" \
	        -c "exit"

debug: $(BUILD_DIR)/$(TARGET).elf
	bash "$(PROJ_DIR)debug.sh"

size: $(BUILD_DIR)/$(TARGET).elf
	$(SIZE) $<

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all flash debug size clean
