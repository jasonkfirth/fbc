/*
    Project: Tiko Windows CE host build bridge
    -------------------------------------------

    File: tiko-fbc-bridge.c

    Purpose:

        Bridge a Tiko FreeBASIC invocation from Windows CE to the host-side
        ARM cross compiler through the shared Storage Card.

    Responsibilities:

        - record the compiler command on the package's shared folder
        - wait for the host compiler result
        - return that result to Tiko as the compiler process exit code

    This file intentionally does NOT contain:

        - FreeBASIC compilation or linker logic
        - host-side compiler execution or emulator startup
        - Windows CE console support
*/

#ifndef UNICODE
#define UNICODE
#endif
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <tlhelp32.h>
#include <wchar.h>

#define TIKO_BRIDGE_COMMAND_BYTES 32768

static WCHAR request_path[MAX_PATH];
static WCHAR response_path[MAX_PATH];
static WCHAR result_path[MAX_PATH];

static int append_path(WCHAR *destination, const WCHAR *root,
                       const WCHAR *leaf)
{
    size_t root_length = wcslen(root);
    size_t leaf_length = wcslen(leaf);

    if (root_length + leaf_length + 2 > MAX_PATH) return 0;
    memcpy(destination, root, root_length * sizeof(WCHAR));
    destination[root_length] = L'\\';
    memcpy(destination + root_length + 1, leaf,
           (leaf_length + 1) * sizeof(WCHAR));
    return 1;
}

static WCHAR *last_path_separator(WCHAR *path)
{
    WCHAR *backslash = wcsrchr(path, L'\\');
    WCHAR *forward_slash = wcsrchr(path, L'/');

    if (backslash == NULL) return forward_slash;
    if (forward_slash == NULL) return backslash;
    return (backslash > forward_slash) ? backslash : forward_slash;
}

typedef HANDLE (WINAPI *CREATE_TOOLHELP_SNAPSHOT)(DWORD, DWORD);
typedef BOOL (WINAPI *MODULE32_FIRST)(HANDLE, LPMODULEENTRY32);
typedef BOOL (WINAPI *MODULE32_NEXT)(HANDLE, LPMODULEENTRY32);
typedef BOOL (WINAPI *CLOSE_TOOLHELP_SNAPSHOT)(HANDLE);

static int get_toolhelp_module_path(HINSTANCE module_instance,
                                   WCHAR *destination, size_t capacity)
{
    HMODULE toolhelp;
    FARPROC procedure;
    CREATE_TOOLHELP_SNAPSHOT create_snapshot = NULL;
    MODULE32_FIRST module_first = NULL;
    MODULE32_NEXT module_next = NULL;
    CLOSE_TOOLHELP_SNAPSHOT close_snapshot = NULL;
    MODULEENTRY32 module_entry;
    HANDLE snapshot;
    int found = 0;

    toolhelp = LoadLibraryW(L"toolhelp.dll");
    if (toolhelp == NULL) return 0;

    procedure = GetProcAddressW(toolhelp, L"CreateToolhelp32Snapshot");
    if (procedure != NULL)
        memcpy(&create_snapshot, &procedure, sizeof(create_snapshot));
    procedure = GetProcAddressW(toolhelp, L"Module32First");
    if (procedure != NULL)
        memcpy(&module_first, &procedure, sizeof(module_first));
    procedure = GetProcAddressW(toolhelp, L"Module32Next");
    if (procedure != NULL)
        memcpy(&module_next, &procedure, sizeof(module_next));
    procedure = GetProcAddressW(toolhelp, L"CloseToolhelp32Snapshot");
    if (procedure != NULL)
        memcpy(&close_snapshot, &procedure, sizeof(close_snapshot));

    if (create_snapshot == NULL || module_first == NULL ||
        module_next == NULL || close_snapshot == NULL) {
        FreeLibrary(toolhelp);
        return 0;
    }

    snapshot = create_snapshot(TH32CS_SNAPMODULE, GetCurrentProcessId());
    if (snapshot != INVALID_HANDLE_VALUE) {
        ZeroMemory(&module_entry, sizeof(module_entry));
        module_entry.dwSize = sizeof(module_entry);
        if (module_first(snapshot, &module_entry)) {
            do {
                if (module_entry.hModule == module_instance) {
                    size_t path_length = wcslen(module_entry.szExePath);
                    if (path_length > 0 && path_length < capacity) {
                        memcpy(destination, module_entry.szExePath,
                               (path_length + 1) * sizeof(WCHAR));
                        found = 1;
                    }
                    break;
                }
            } while (module_next(snapshot, &module_entry));
        }
        close_snapshot(snapshot);
    }

    FreeLibrary(toolhelp);
    return found;
}

static int get_current_module_path(HINSTANCE module_instance,
                                   WCHAR *destination, size_t capacity)
{
    DWORD path_length;

    if (capacity == 0 || capacity > 0xffffffffU) return 0;
    path_length = GetModuleFileNameW(module_instance, destination,
                                     (DWORD)capacity);
    if (path_length > 0 && path_length < capacity &&
        last_path_separator(destination) != NULL)
        return 1;

    destination[0] = L'\0';
    return get_toolhelp_module_path(module_instance, destination, capacity);
}

static int initialize_bridge_paths_from_root(const WCHAR *package_root)
{
    return package_root != NULL && package_root[0] != L'\0' &&
           append_path(request_path, package_root, L"fbc-bridge.request") &&
           append_path(response_path, package_root, L"fbc-bridge.response") &&
           append_path(result_path, package_root, L"fbc-bridge-result.txt");
}

static int initialize_bridge_paths_from_module(HINSTANCE module_instance)
{
    WCHAR executable_path[MAX_PATH];
    WCHAR *separator;

    if (!get_current_module_path(module_instance, executable_path,
                                 sizeof(executable_path) / sizeof(executable_path[0])))
        return 0;

    /* The bridge executable lives in Tiko/tools, so its parent is the package root. */
    separator = last_path_separator(executable_path);
    if (separator == NULL) return 0;
    *separator = L'\0';
    separator = last_path_separator(executable_path);
    if (separator == NULL) return 0;
    *separator = L'\0';

    return append_path(request_path, executable_path, L"fbc-bridge.request") &&
           append_path(response_path, executable_path, L"fbc-bridge.response") &&
           append_path(result_path, executable_path, L"fbc-bridge-result.txt");
}

static int parse_bridge_root(const WCHAR *command_line,
                             WCHAR *package_root,
                             size_t package_root_capacity,
                             const WCHAR **compiler_arguments)
{
    static const WCHAR root_option[] = L"--tiko-root";
    const WCHAR *option_position = command_line;
    const WCHAR *cursor;
    const WCHAR *root_start;
    size_t option_length = sizeof(root_option) / sizeof(root_option[0]) - 1;
    size_t root_length;

    while (option_position != NULL) {
        option_position = wcsstr(option_position, root_option);
        if (option_position == NULL) return 0;
        if (option_position == command_line ||
            option_position[-1] == L' ' || option_position[-1] == L'\t')
            break;
        option_position += option_length;
    }

    cursor = option_position + option_length;
    if (*cursor != L' ' && *cursor != L'\t') return -1;
    while (*cursor == L' ' || *cursor == L'\t') ++cursor;

    if (*cursor == L'"') {
        root_start = ++cursor;
        while (*cursor != L'\0' && *cursor != L'"') ++cursor;
        if (*cursor != L'"') return -1;
        root_length = (size_t)(cursor - root_start);
        ++cursor;
    } else {
        root_start = cursor;
        while (*cursor != L'\0' && *cursor != L' ' && *cursor != L'\t')
            ++cursor;
        root_length = (size_t)(cursor - root_start);
    }

    if (root_length == 0 || root_length >= package_root_capacity) return -1;
    memcpy(package_root, root_start, root_length * sizeof(WCHAR));
    package_root[root_length] = L'\0';
    while (*cursor == L' ' || *cursor == L'\t') ++cursor;
    *compiler_arguments = cursor;
    return 1;
}

static void write_bridge_result(const char *text)
{
    HANDLE result;
    DWORD bytes_written = 0;

    if (result_path[0] == L'\0') return;
    result = CreateFileW(result_path, GENERIC_WRITE, FILE_SHARE_READ,
                         NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (result == INVALID_HANDLE_VALUE) return;
    WriteFile(result, text, (DWORD)strlen(text), &bytes_written, NULL);
    CloseHandle(result);
}

static int write_request(const char *arguments)
{
    HANDLE request;
    DWORD bytes_written = 0;
    char request_text[TIKO_BRIDGE_COMMAND_BYTES + 16];
    int length;

    length = _snprintf(request_text, sizeof(request_text),
                       "args=%s\r\n", arguments);
    if (length < 0 || (size_t)length >= sizeof(request_text)) return 0;

    request = CreateFileW(request_path, GENERIC_WRITE, FILE_SHARE_READ,
                          NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (request == INVALID_HANDLE_VALUE) return 0;

    if (!WriteFile(request, request_text, (DWORD)length,
                   &bytes_written, NULL) || bytes_written != (DWORD)length) {
        CloseHandle(request);
        DeleteFileW(request_path);
        return 0;
    }

    CloseHandle(request);
    return 1;
}

static int read_host_result(void)
{
    HANDLE response;
    DWORD bytes_read = 0;
    char result_text[32];
    int result_code;

    response = CreateFileW(response_path, GENERIC_READ, FILE_SHARE_READ,
                           NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (response == INVALID_HANDLE_VALUE) return -1;

    if (!ReadFile(response, result_text, sizeof(result_text) - 1,
                  &bytes_read, NULL) || bytes_read == 0) {
        CloseHandle(response);
        return -1;
    }

    CloseHandle(response);
    result_text[bytes_read] = '\0';
    if (sscanf(result_text, "%d", &result_code) != 1) return -1;
    return result_code;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous_instance,
                   LPWSTR command_line, int show_command)
{
    char arguments[TIKO_BRIDGE_COMMAND_BYTES];
    const WCHAR *argument_start;
    WCHAR package_root[MAX_PATH];
    int argument_length;
    int attempt;
    int result_code;
    int root_status;

    (void)instance;
    (void)previous_instance;
    (void)show_command;

    argument_start = command_line;
    if (argument_start == NULL) argument_start = L"";

    root_status = parse_bridge_root(argument_start, package_root,
                                    sizeof(package_root) / sizeof(package_root[0]),
                                    &argument_start);
    if (root_status < 0) return 3;
    if (root_status > 0) {
        if (!initialize_bridge_paths_from_root(package_root)) return 2;
    } else {
        if (!initialize_bridge_paths_from_module(instance)) return 2;
    }

    if (GetFileAttributesW(request_path) != INVALID_FILE_ATTRIBUTES) {
        write_bridge_result("A previous FBC bridge request is still active.\r\n");
        return 4;
    }
    if (DeleteFileW(response_path) == 0 &&
        GetLastError() != ERROR_FILE_NOT_FOUND) {
        write_bridge_result("Could not remove a stale FBC bridge response.\r\n");
        return 4;
    }

    argument_length = WideCharToMultiByte(
        CP_UTF8, 0, argument_start, -1,
        arguments, sizeof(arguments), NULL, NULL);
    if (argument_length == 0 || (size_t)argument_length >= sizeof(arguments)) {
        write_bridge_result("FBC bridge arguments exceed the command limit.\r\n");
        return 3;
    }

    if (!write_request(arguments)) {
        write_bridge_result("Could not write the FBC bridge request.\r\n");
        return 4;
    }
    {
        HANDLE result = CreateFileW(result_path, GENERIC_WRITE,
                                    FILE_SHARE_READ, NULL, CREATE_ALWAYS,
                                    FILE_ATTRIBUTE_NORMAL, NULL);
        DWORD bytes_written = 0;
        static const char waiting_text[] = "waiting for host compiler\r\n";
        if (result != INVALID_HANDLE_VALUE) {
            WriteFile(result, waiting_text, sizeof(waiting_text) - 1,
                      &bytes_written, NULL);
            CloseHandle(result);
        }
    }

    for (attempt = 0; attempt < 3600; ++attempt) {
        result_code = read_host_result();
        if (result_code >= 0) {
            char result_text[64];
            sprintf(result_text, "HOST_COMPILER_STATUS=%d\r\n", result_code);
            write_bridge_result(result_text);
            DeleteFileW(response_path);
            DeleteFileW(request_path);
            return result_code;
        }
        Sleep(100);
    }

    DeleteFileW(request_path);
    DeleteFileW(response_path);
    write_bridge_result("The host compiler did not answer before timeout.\r\n");
    return 5;
}

/* end of tiko-fbc-bridge.c */
