/*
	Project: FreeBASIC JavaScript toolchain
	----------------------------------------

	File: msys2-emscripten-launcher.c

	Purpose:

		Launch a bundled Emscripten Python entry point from native Windows
		process APIs that cannot execute batch files directly.

	Responsibilities:

		* choose the Python script from this executable's file name
		* pass the package's Python runtime and the original arguments
		* add the relocatable CMake toolchain path for emcmake

	This file intentionally does NOT contain:

		* Emscripten compiler logic
		* package installation or environment setup
*/

#include <process.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv)
{
	const char *python_path = getenv("FBC_JS_EMSCRIPTEN_PYTHON");
	const char *emscripten_root = getenv("FBC_JS_EMSCRIPTEN_ROOT");
	const char *toolchain_path = getenv("FBC_JS_EMSCRIPTEN_TOOLCHAIN_FILE");
	const char *tool_name;
	const char *directory_start;
	const char *separator;
	const char *extension;
	char tool[64];
	char script[32768];
	char toolchain_argument[32768];
	char **arguments;
	size_t tool_length;
	size_t argument_count;
	int append_toolchain;
	int tool_is_in_tools_directory;
	int index;
	intptr_t status;

	if (argc < 1 || argv == NULL || argv[0] == NULL) {
		fprintf(stderr, "Emscripten launcher received an invalid argument list\n");
		return 1;
	}

	if (python_path == NULL || python_path[0] == '\0' ||
		emscripten_root == NULL || emscripten_root[0] == '\0') {
		fprintf(stderr, "Emscripten launcher environment is incomplete\n");
		return 1;
	}

	tool_name = argv[0];
	separator = strrchr(tool_name, '\\');
	if (separator == NULL)
		separator = strrchr(tool_name, '/');
	tool_is_in_tools_directory = 0;
	if (separator != NULL) {
		directory_start = separator;
		while (directory_start > tool_name &&
			directory_start[-1] != '\\' && directory_start[-1] != '/')
			directory_start--;
		if ((size_t)(separator - directory_start) == 5u &&
			strncmp(directory_start, "tools", 5u) == 0)
			tool_is_in_tools_directory = 1;
		tool_name = separator + 1;
	}
	extension = strrchr(tool_name, '.');
	tool_length = extension == NULL ? strlen(tool_name) : (size_t)(extension - tool_name);
	if (tool_length == 0 || tool_length >= sizeof(tool)) {
		fprintf(stderr, "Emscripten launcher received an invalid tool name\n");
		return 1;
	}
	memcpy(tool, tool_name, tool_length);
	tool[tool_length] = '\0';

	if (tool_is_in_tools_directory || strcmp(tool, "emnm") == 0) {
		if (snprintf(script, sizeof(script), "%s/tools/%s.py", emscripten_root, tool) >= (int)sizeof(script))
			return 1;
	} else if (snprintf(script, sizeof(script), "%s/%s.py", emscripten_root, tool) >= (int)sizeof(script)) {
		return 1;
	}

	append_toolchain = strcmp(tool, "emcmake") == 0 &&
		toolchain_path != NULL && toolchain_path[0] != '\0';
	if (append_toolchain &&
		snprintf(toolchain_argument, sizeof(toolchain_argument),
			"-DCMAKE_TOOLCHAIN_FILE=%s", toolchain_path) >= (int)sizeof(toolchain_argument))
		return 1;

	argument_count = (size_t)argc + (size_t)append_toolchain + 3u;
	if (argument_count > ((size_t)-1) / sizeof(char *)) {
		fprintf(stderr, "Emscripten launcher argument list is too large\n");
		return 1;
	}
	arguments = (char **)calloc(argument_count, sizeof(char *));
	if (arguments == NULL) {
		fprintf(stderr, "Emscripten launcher could not allocate its argument list\n");
		return 1;
	}
	arguments[0] = (char *)python_path;
	arguments[1] = (char *)"-E";
	arguments[2] = script;
	for (index = 1; index < argc; index++)
		arguments[index + 2] = argv[index];
	if (append_toolchain)
		arguments[argc + 2] = toolchain_argument;

	status = _spawnv(_P_WAIT, python_path, (const char * const *)arguments);
	if (status == -1) {
		perror("Emscripten launcher");
		free(arguments);
		return 127;
	}

	free(arguments);
	return (int)status;
}

/* end of msys2-emscripten-launcher.c */
