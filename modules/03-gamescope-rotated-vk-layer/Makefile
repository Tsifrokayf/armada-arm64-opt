# Prefer explicit CC override; otherwise auto-detect gcc / clang / cc
ifeq ($(origin CC),default)
CC := $(shell command -v gcc || command -v clang || command -v clang-16 || echo cc)
endif

CFLAGS  ?= -O2 -Wall -Wextra -fPIC -fvisibility=hidden
LDFLAGS ?= -shared -lpthread
LIBDIR  ?= /usr/lib64
TARGET   = libVkLayer_armada_gs_opt.so

.PHONY: all install clean

all: $(TARGET)

$(TARGET): src/vk_layer_armada_gs_opt.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

install: $(TARGET)
	mkdir -p $(DESTDIR)$(LIBDIR) $(DESTDIR)/usr/share/vulkan/implicit_layer.d \
	         $(DESTDIR)/usr/libexec/armada-opt $(DESTDIR)/etc/gamescope-session-plus/sessions.d \
	         $(DESTDIR)/etc/gamescope/scripts
	install -m 755 $(TARGET) $(DESTDIR)$(LIBDIR)/$(TARGET)
	install -m 644 VkLayer_armada_gs_opt.json $(DESTDIR)/usr/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json
	install -m 755 gamescope-opt-wrapper $(DESTDIR)/usr/libexec/armada-opt/gamescope-opt-wrapper
	install -m 644 gamescope-session-dropin $(DESTDIR)/etc/gamescope-session-plus/sessions.d/steam
	install -m 644 90-armada-gs-lcd.lua $(DESTDIR)/etc/gamescope/scripts/90-armada-gs-lcd.lua

clean:
	rm -f $(TARGET)
