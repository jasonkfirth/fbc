# Project: FreeBASIC compiler bootstrap
# File: bootstrap-emit.mk
# Purpose: Emit C or assembly sources that seed a native compiler build.
# Responsibilities: Select the stage-zero compiler, target and architecture;
# emit the compiler sources; and collect the generated bootstrap files.
# This file intentionally does not build or install the native compiler.
##############################################################################

.PHONY: bootstrap-emit bootstrap-emit-source-response

##############################################################################
# Bootstrap directory identity
##############################################################################

BOOTSTRAP_DIR := $(if $(strip $(FBTARGET_DIR_OVERRIDE)),$(FBTARGET_DIR_OVERRIDE),$(FBTARGET))

BOOTSTRAP_OUT := $(BUILD_OUTPUT_PREFIX)bootstrap/$(BOOTSTRAP_DIR)
BOOTSTRAP_SRC_RSP := $(BOOTSTRAP_OUT)/.compiler-sources.rsp
BOOTSTRAP_INPUT_RSP := $(BOOTSTRAP_OUT)/.compiler-inputs.rsp
BOOTSTRAP_EMIT_WORK := $(BOOTSTRAP_OUT)/.emit-work
bootstrap_emit_source = $(BOOTSTRAP_EMIT_WORK)/$(patsubst $(srcdir)/compiler/%,%,$(1))
BOOTFBCGEN ?= gcc

##############################################################################
# Stage0 compiler selection
##############################################################################

BOOT_FBC := $(AVAILABLE_FBC)

# Ensure bootstrap emission uses this tree's local bin/lib layout.
BOOTSTRAP_HOST_IS_MSYS :=
ifneq ($(filter MSYS% MINGW%,$(shell uname -s 2>/dev/null)),)
BOOTSTRAP_HOST_IS_MSYS := yes
endif

BOOT_FBC_BUILD_ROOT := $(rootdir)
ifeq ($(BOOTSTRAP_HOST_IS_MSYS),yes)
BOOT_FBC_BUILD_ROOT := $(shell cygpath -m "$(rootdir)")
endif
BOOT_FBC_PREFIX_OPT := -prefix $(BOOT_FBC_BUILD_ROOT)
BOOT_TOOLCHAIN_BINDIR := $(call tool_bindir,$(CC))
BOOT_FBC_TOOL_ENV := env \
	$(TOOLCHAIN_FBC_ENV) \
	PATH='$(if $(strip $(BOOT_TOOLCHAIN_BINDIR)),$(BOOT_TOOLCHAIN_BINDIR):)'"$$PATH" \
	AS='$(AS)' \
	AR='$(AR)' \
	LD='$(LD)' \
	GCC='$(CC)' \
	CLANG='$(CLANG)' \
	LLC='$(LLC)' \
	DLLTOOL='$(DLLTOOL)' \
	WINDRES='$(WINDRES)' \
	GORC='$(GORC)' \
	EMAS='$(EMAS)' \
	EMAR='$(EMAR)' \
	EMLD='$(EMLD)' \
	EMCC='$(EMCC)' \
	CXBE='$(CXBE)' \
	DXEGEN='$(DXEGEN)'

BOOTSTRAP_OS  := $(word 1,$(subst -, ,$(BOOTSTRAP_DIR)))

ifeq ($(BOOTSTRAP_OS),mingw)
BOOTSTRAP_OS := win32
endif

##############################################################################
# Canonical arch
##############################################################################

BOOTSTRAP_ARCH := $(TARGET_ARCH)

#
# Matrix entries may provide FBC_TARGET directly. In that case derive the
# bootstrap CPU family from the explicit compiler target instead of inheriting
# the host architecture.
#
ifneq ($(filter command% environment%,$(origin FBC_TARGET)),)
BOOTSTRAP_TARGET_ARCH := $(word 2,$(subst -, ,$(FBC_TARGET)))
ifeq ($(FBC_TARGET),win64)
BOOTSTRAP_TARGET_ARCH := x86_64
else ifneq ($(filter win32 dos xbox,$(FBC_TARGET)),)
BOOTSTRAP_TARGET_ARCH := x86
endif
ifneq ($(strip $(BOOTSTRAP_TARGET_ARCH)),)
BOOTSTRAP_ARCH := $(BOOTSTRAP_TARGET_ARCH)
endif
endif

#
# The bootstrap emitter forwards this value directly to `fbc -arch`.
# The normalized build identity uses `x86`, but the compiler expects a
# concrete 32-bit sub-architecture such as 386/486/586/686 here.
# Use 686 as the stable default for generic 32-bit x86 bootstrap emission.
#
ifeq ($(BOOTSTRAP_ARCH),x86)
BOOTSTRAP_ARCH := 686
endif

#
# ARM targets also need a concrete CPU subtype for `fbc -arch`.
# Reuse the build's selected DEFAULT_CPUTYPE_ARM policy so emitted
# bootstrap sources match the current target configuration.
#
ifeq ($(BOOTSTRAP_ARCH),arm)
  ifeq ($(DEFAULT_CPUTYPE_ARM),FB_CPUTYPE_ARMV6)
    BOOTSTRAP_ARCH := armv6
  else ifeq ($(DEFAULT_CPUTYPE_ARM),FB_CPUTYPE_ARMV6_FP)
    BOOTSTRAP_ARCH := armv6+fp
  else ifeq ($(DEFAULT_CPUTYPE_ARM),FB_CPUTYPE_ARMV7A)
    BOOTSTRAP_ARCH := armv7-a
  else ifeq ($(DEFAULT_CPUTYPE_ARM),FB_CPUTYPE_ARMV7A_FP)
    BOOTSTRAP_ARCH := armv7-a+fp
  else ifeq ($(ARM_FLOAT_ABI),hf)
    BOOTSTRAP_ARCH := armv7-a+fp
  else
    BOOTSTRAP_ARCH := armv7-a
  endif
endif

#
# Older stage0 compilers may accept newer -arch values but fail to expose the
# corresponding __FB_* CPU family define while preprocessing compiler sources.
# Seed those defines here so bootstrap emission remains compatible.
#
BOOTSTRAP_COMPAT_DEFINES :=
ifeq ($(BOOTSTRAP_ARCH),aarch64)
BOOTSTRAP_COMPAT_DEFINES += -d __FB_AARCH64__
endif

##############################################################################
# Determine emission target
##############################################################################

BOOT_EMIT_TARGET := $(BOOTSTRAP_OS)

#
# Only an explicit FBC_TARGET should override the directory-derived OS.
# The platform layer also computes FBC_TARGET for the host, and treating that
# computed value as explicit would break legacy BOOTSTRAP_MATRIX overrides that
# contain just a bootstrap directory name.
#
ifneq ($(filter command% environment%,$(origin FBC_TARGET)),)
BOOT_EMIT_TARGET := $(strip $(firstword $(subst -, ,$(FBC_TARGET))))
endif

ifeq ($(BOOT_EMIT_TARGET),mingw)
BOOT_EMIT_TARGET := win32
endif

#
# Older peer bootstrap compilers predate the illumos target name, but their
# Solaris backend emits the same ABI.  Use that accepted target spelling while
# defining the newer host identity explicitly.  The emitted current compiler
# will then contain native illumos target support.
#
BOOT_FBC_TARGET := $(BOOT_EMIT_TARGET)
ifeq ($(BOOT_EMIT_TARGET),illumos)
BOOT_FBC_TARGET := solaris
BOOTSTRAP_COMPAT_DEFINES += -d __FB_ILLUMOS__
endif

##############################################################################
# Compiler sources
##############################################################################

BOOTSTRAP_COMPILER_SRC := $(FBC_SRC)
BOOTSTRAP_COMPILER_SRC_DIRS := $(sort $(dir $(BOOTSTRAP_COMPILER_SRC)))
BOOTSTRAP_COMPILER_INC_DIR := $(srcdir)/compiler
BOOTSTRAP_INC_DIR := $(rootdir)/inc

# MSYS make uses POSIX paths, but the selected host compiler is a native
# Windows executable.  Keep shell-facing paths unchanged and translate only
# the source and include arguments that fbc itself opens.
ifeq ($(BOOTSTRAP_HOST_IS_MSYS),yes)
BOOTSTRAP_COMPILER_INC_DIR := $(shell cygpath -m "$(BOOTSTRAP_COMPILER_INC_DIR)")
bootstrap_response_source = $(patsubst $(rootdir)/%,$(BOOT_FBC_BUILD_ROOT)/%,$(1))
else
bootstrap_response_source = $(1)
endif

##############################################################################
# Bootstrap emission
##############################################################################

# Write each response entry through GNU make.  Expanding the complete source
# list into a shell loop exceeds the Windows command-line limit before MSYS2
# can execute it, leaving Bash with a truncated and invalid loop.
# File functions also run during recipe expansion under -n; leave existing
# response files untouched when Make is only displaying its commands.
bootstrap-emit-source-response: | $(BOOTSTRAP_OUT)
	$(if $(findstring n,$(filter-out --%,$(firstword $(MAKEFLAGS)))),,$(file >$(BOOTSTRAP_SRC_RSP)))
	$(if $(findstring n,$(filter-out --%,$(firstword $(MAKEFLAGS)))),,$(file >$(BOOTSTRAP_INPUT_RSP)))
	$(if $(findstring n,$(filter-out --%,$(firstword $(MAKEFLAGS)))),,$(foreach f,$(BOOTSTRAP_COMPILER_SRC),$(file >>$(BOOTSTRAP_SRC_RSP),-b $(call bootstrap_response_source,$(abspath $(call bootstrap_emit_source,$(f)))))))
	$(if $(findstring n,$(filter-out --%,$(firstword $(MAKEFLAGS)))),,$(foreach f,$(BOOTSTRAP_COMPILER_SRC) $(filter $(srcdir)/compiler/%,$(FBC_BI)),$(file >>$(BOOTSTRAP_INPUT_RSP),-b $(f))))
	@test -s "$(BOOTSTRAP_SRC_RSP)" || { \
		echo "ERROR: no compiler sources found for bootstrap emission"; \
		exit 1; \
	}

bootstrap-emit: bootstrap-check
	@echo "==> Emitting bootstrap sources"
	@echo "==> compiler : $(BOOT_FBC)"
	@echo "==> target   : $(BOOT_EMIT_TARGET)"
	@echo "==> arch     : $(if $(BOOTSTRAP_ARCH),$(BOOTSTRAP_ARCH),default)"
	@echo "==> output   : $(BOOTSTRAP_OUT)"

	@test -n "$(BOOT_FBC)" || { \
		echo "ERROR: no usable fbc found (system or built compiler)"; \
		exit 1; \
	}

	mkdir -p "$(BOOTSTRAP_OUT)"

	@echo "==> Cleaning previous bootstrap output"
	@touch "$(BOOTSTRAP_OUT)/.emit-config.pending"
	rm -f "$(BOOTSTRAP_OUT)"/*.c "$(BOOTSTRAP_OUT)"/*.asm "$(BOOTSTRAP_OUT)"/*.ll "$(BOOTSTRAP_SRC_RSP)"
	rm -rf "$(BOOTSTRAP_EMIT_WORK)"

	@echo "==> Writing bootstrap source response file"
	@$(MAKE) bootstrap-emit-source-response

	@echo "==> Preparing isolated compiler emission"
	@set -e; while IFS=' ' read -r flag source; do \
		[ "$$flag" = "-b" ] || { echo "ERROR: invalid bootstrap source response entry"; exit 1; }; \
		source=$${source%$$'\r'}; \
		relative=$${source#$(srcdir)/compiler/}; \
		destination="$(BOOTSTRAP_EMIT_WORK)/$$relative"; \
		mkdir -p "$$(dirname "$$destination")"; \
		cp "$$source" "$$destination"; \
	done < "$(BOOTSTRAP_INPUT_RSP)"

	@bootstrap_inc="$(BOOTSTRAP_INC_DIR)"; \
	if [ "$(BOOTSTRAP_HOST_IS_MSYS)" = yes ]; then \
		bootstrap_inc="$$(cygpath -m "$$bootstrap_inc")"; \
	fi; \
	$(BOOT_FBC_TOOL_ENV) $(BOOT_FBC) $(BOOT_FBC_PREFIX_OPT) @"$(BOOTSTRAP_SRC_RSP)" \
		-m fbc \
		-gen $(BOOTFBCGEN) \
		-target $(BOOT_FBC_TARGET) \
		$(if $(BOOTSTRAP_ARCH),-arch $(BOOTSTRAP_ARCH)) \
		$(BOOTSTRAP_COMPAT_DEFINES) \
		-i "$(BOOTSTRAP_COMPILER_INC_DIR)" \
		-i "$$bootstrap_inc" \
		-e -r -v \
		$(VERSION_FBCFLAGS) \
		$(BOOTFBCFLAGS)

	@echo "==> Collecting emitted sources"

	@set -e; while IFS=' ' read -r flag source; do \
		[ "$$flag" = "-b" ] || { echo "ERROR: invalid bootstrap source response entry"; exit 1; }; \
		source=$${source%$$'\r'}; \
		emitted=$${source%.bas}; \
		for extension in c asm ll; do \
			if [ -f "$$emitted.$$extension" ]; then mv "$$emitted.$$extension" "$(BOOTSTRAP_OUT)/"; fi; \
		done; \
	done < "$(BOOTSTRAP_SRC_RSP)"

	@if ! find "$(BOOTSTRAP_OUT)" -maxdepth 1 -type f \( -name '*.c' -o -name '*.asm' -o -name '*.ll' \) -print | grep -q .; then \
		echo "ERROR: bootstrap emission produced no sources"; \
		exit 1; \
	fi

	@printf '%s\n' '$(BUILD_CONFIG_EMIT)' >"$(BOOTSTRAP_OUT)/.emit-config.tmp"
	@mv -f "$(BOOTSTRAP_OUT)/.emit-config.tmp" "$(BOOTSTRAP_OUT)/.emit-config"
	rm -f "$(BOOTSTRAP_SRC_RSP)" "$(BOOTSTRAP_INPUT_RSP)" "$(BOOTSTRAP_OUT)/.emit-config.pending"
	rm -rf "$(BOOTSTRAP_EMIT_WORK)"

	@dos2unix "$(BOOTSTRAP_OUT)"/* >/dev/null 2>&1 || true

##############################################################################
# End bootstrap-emit.mk
##############################################################################

# end of bootstrap-emit.mk
