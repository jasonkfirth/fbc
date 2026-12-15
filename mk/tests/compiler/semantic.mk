##############################################################################
# Project: FreeBASIC compiler tests
# File: tests/compiler/semantic.mk
# Purpose: Run the semantic sidecar contract and compiler regression suite.
# Responsibilities: Build the compiler and invoke tests with private artifacts.
# This file intentionally does NOT contain: fixtures or sidecar parsing.
##############################################################################

PYTHON ?= python3
COMPILER_SEMANTIC_SELF_FLAGS ?=
COMPILER_SEMANTIC_MODEL_FLAGS ?=
OMA_SEMANTIC_RUNNER := $(rootdir)/local_build_scripts/test-compiler-semantic-corpus.py

# The unit list can exceed the Windows command length limit. Expand these
# recipes inside Make and keep shell quoting out of the captured settings.
.PHONY: compiler-lint-configuration
compiler-lint-configuration:
	$(info LINT_TARGET=$(FBTARGET))
	$(info LINT_HOST=$(TARGET_OS))
	$(info LINT_UNITS=$(patsubst $(srcdir)/compiler/%,%,$(FBC_SRC)))
	$(info LINT_FLAGS=$(ALLFBCFLAGS))
	$(info LINT_INCLUDES=$(FBC_INCLUDE_FLAGS))

.PHONY: compiler-semantic-model-test compiler-semantic-corpus-test compiler-semantic-self-test
compiler-semantic-model-test: compiler | maybe-build-fbc $(RTL_LIBS)
	$(if $(CAN_RUN),,$(call _mt_echo,Skipping semantic sidecar execution for a cross build))
ifneq ($(CAN_RUN),)
	$(FBC_TOOL_ENV) $(PYTHON) "$(rootdir)/build_scripts/test-compiler-semantic-model.py" --root "$(rootdir)" --fbc "$(abspath $(FBC_EXE))" $(COMPILER_SEMANTIC_MODEL_FLAGS)
endif

ifneq ($(wildcard $(OMA_SEMANTIC_RUNNER)),)
compiler-semantic-corpus-test: compiler | maybe-build-fbc $(RTL_LIBS)
	$(if $(CAN_RUN),,$(call _mt_echo,Skipping semantic corpus execution for a cross build))
ifneq ($(CAN_RUN),)
	$(FBC_TOOL_ENV) $(PYTHON) "$(OMA_SEMANTIC_RUNNER)" --root "$(rootdir)" --fbc "$(abspath $(FBC_EXE))"
endif
else
compiler-semantic-corpus-test:
	@echo "Skipping the OMA semantic audit. The local runner is missing."
endif

compiler-semantic-self-test: compiler | maybe-build-fbc $(RTL_LIBS)
	$(if $(CAN_RUN),,$(call _mt_echo,Skipping compiler semantic audit execution for a cross build))
ifneq ($(CAN_RUN),)
	$(FBC_TOOL_ENV) $(PYTHON) "$(rootdir)/build_scripts/test-compiler-semantic-self.py" --root "$(rootdir)" --fbc "$(abspath $(FBC_EXE))" $(COMPILER_SEMANTIC_SELF_FLAGS)
endif

##############################################################################
# end of tests/compiler/semantic.mk
##############################################################################
