# Thin wrapper around build.sh so `make` / `make kernel` etc. work too.
STAGES := fetch kernel rootfs initramfs uniloader images clean distclean

.PHONY: all $(STAGES)

all:
	./build.sh all

$(STAGES):
	./build.sh $@
