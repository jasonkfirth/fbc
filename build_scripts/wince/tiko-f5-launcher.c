/*
    Project: FreeBASIC Windows CE qualification
    -------------------------------------------

    File: tiko-f5-launcher.c

    Purpose:

        Start the installed Tiko editor with a shared-folder BASIC source,
        select a private build profile, and send F5 on a CERF guest.

    Responsibilities:

        - provide Tiko with an isolated profile directory and working folder
        - start the installed CE editor with a source file argument
        - select GUI or console release build profiles for the source
        - find and activate the editor window before sending F5
        - verify the program marker and visible console behavior

    This file intentionally does NOT contain:

        - a Windows CE command processor or console window component
        - a FreeBASIC compiler or GCC toolchain
        - emulator startup or package installation logic
*/

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>
#include <tlhelp32.h>
#include <wchar.h>

#define TIKO_TEST_ROOT L"\\Storage Card"
#define TIKO_TEST_DONE L"\\Storage Card\\tiko-current-package-f5.done"
#define TIKO_APP_DIRECTORY TIKO_TEST_ROOT L"\\Tiko"
#define TIKO_SOURCE_DIRECTORY TIKO_TEST_ROOT L"\\settings-probe"
#define TIKO_TEST_SETTINGS TIKO_APP_DIRECTORY L"\\tiko-editor"
#define TIKO_NATIVE_SETTINGS TIKO_TEST_SETTINGS L"\\tiko_native.ini"
#define TIKO_EDITOR_PATH TIKO_TEST_ROOT L"\\Tiko\\tiko.exe"
#define TIKO_SAVED_SOURCE TIKO_APP_DIRECTORY L"\\untitled.bas"
#define TIKO_GUI_SOURCE TIKO_SOURCE_DIRECTORY L"\\gui.bas"
#define TIKO_CONSOLE_SOURCE TIKO_SOURCE_DIRECTORY L"\\console.bas"
#define TIKO_MAX_SOURCE_BYTES 8192
/* Allow two and a half minutes for FBC on the emulated CE ARM guest. */
#define TIKO_F5_MARKER_WAIT_ATTEMPTS 1500
#define TIKO_F5_MARKER_WAIT_MILLISECONDS 100

static HANDLE open_shared_output(const WCHAR *path)
{
    return CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL,
                       CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
}

static void write_shared_text(const WCHAR *path, const char *text)
{
    HANDLE file = open_shared_output(path);
    DWORD bytes_written = 0;

    if (file == INVALID_HANDLE_VALUE) return;
    WriteFile(file, text, (DWORD)strlen(text), &bytes_written, NULL);
    CloseHandle(file);
}

static int prepare_build_profile(int gui_profile, DWORD *error_code)
{
    HANDLE settings_file;
    DWORD directory_attributes;
    DWORD bytes_written = 0;
    const char *settings_text = gui_profile ?
        "RestoreSession=0\r\nCheckUpdates=0\r\nAutoComplete=0\r\n"
        "CharacterAutoComplete=0\r\n"
        "ActiveBuildProfile=native-gui-release\r\n" :
        "RestoreSession=0\r\nCheckUpdates=0\r\nAutoComplete=0\r\n"
        "CharacterAutoComplete=0\r\n"
        "ActiveBuildProfile=native-console-release\r\n";

    directory_attributes = GetFileAttributesW(TIKO_TEST_SETTINGS);
    if (directory_attributes == INVALID_FILE_ATTRIBUTES) {
        CreateDirectoryW(TIKO_TEST_SETTINGS, NULL);
        directory_attributes = GetFileAttributesW(TIKO_TEST_SETTINGS);
    }
    if (directory_attributes == INVALID_FILE_ATTRIBUTES ||
        (directory_attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
        *error_code = GetLastError();
        return 0;
    }
    settings_file = CreateFileW(TIKO_NATIVE_SETTINGS, GENERIC_WRITE,
        FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (settings_file == INVALID_HANDLE_VALUE) {
        *error_code = GetLastError();
        return 0;
    }
    if (!WriteFile(settings_file, settings_text, (DWORD)strlen(settings_text),
                   &bytes_written, NULL) ||
        bytes_written != (DWORD)strlen(settings_text)) {
        *error_code = GetLastError();
        CloseHandle(settings_file);
        return 0;
    }
    CloseHandle(settings_file);
    return 1;
}

static DWORD strip_source_comments(char *source, DWORD source_length);

static int read_test_source(int gui_profile, char *source, DWORD capacity,
                            DWORD *source_length)
{
    HANDLE file;
    DWORD length;
    DWORD bytes_read = 0;
    const WCHAR *path = gui_profile ? TIKO_GUI_SOURCE : TIKO_CONSOLE_SOURCE;

    file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL,
                       OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return 0;
    length = GetFileSize(file, NULL);
    if (length == INVALID_FILE_SIZE || length >= capacity || length == 0) {
        CloseHandle(file);
        return 0;
    }
    if (!ReadFile(file, source, length, &bytes_read, NULL) || bytes_read != length) {
        CloseHandle(file);
        return 0;
    }
    CloseHandle(file);
    source[length] = '\0';
    *source_length = strip_source_comments(source, length);
    return 1;
}

static DWORD strip_source_comments(char *source, DWORD source_length)
{
    DWORD read_position = 0;
    DWORD write_position = 0;
    int inside_comment = 0;

    while (read_position < source_length) {
        DWORD line_start = read_position;
        DWORD line_end;
        DWORD content_start = line_start;
        int has_newline;

        while (read_position < source_length && source[read_position] != '\n')
            ++read_position;
        line_end = read_position;
        has_newline = read_position < source_length;
        if (has_newline) ++read_position;

        while (content_start < line_end &&
               (source[content_start] == ' ' || source[content_start] == '\t'))
            ++content_start;

        if (inside_comment) {
            DWORD index;
            for (index = content_start; index + 1 < line_end; ++index) {
                if (source[index] == '\'' && source[index + 1] == '/') {
                    inside_comment = 0;
                    break;
                }
            }
            continue;
        }

        if (content_start + 1 < line_end &&
            source[content_start] == '/' && source[content_start + 1] == '\'') {
            inside_comment = 1;
            continue;
        }

        while (line_start < line_end)
            source[write_position++] = source[line_start++];
        if (has_newline) source[write_position++] = '\n';
    }

    source[write_position] = '\0';
    return write_position;
}

static void press_key(BYTE key)
{
    keybd_event(key, 0, 0, 0);
    Sleep(20);
    keybd_event(key, 0, KEYEVENTF_KEYUP, 0);
    Sleep(15);
}

static void press_shortcut(BYTE modifier, BYTE key)
{
    keybd_event(modifier, 0, 0, 0);
    Sleep(100);
    keybd_event(key, 0, 0, 0);
    Sleep(80);
    keybd_event(key, 0, KEYEVENTF_KEYUP, 0);
    Sleep(80);
    keybd_event(modifier, 0, KEYEVENTF_KEYUP, 0);
    Sleep(500);
}

static int map_ascii_key(char character, BYTE *virtual_key, int *shift_down)
{
    *shift_down = 0;

    if (character >= 'a' && character <= 'z') {
        *virtual_key = (BYTE)(character - ('a' - 'A'));
        return 1;
    }
    if (character >= 'A' && character <= 'Z') {
        *virtual_key = (BYTE)character;
        *shift_down = 1;
        return 1;
    }
    if (character >= '0' && character <= '9') {
        *virtual_key = (BYTE)character;
        return 1;
    }

    switch (character) {
    case ' ': *virtual_key = VK_SPACE; return 1;
    case '!': *virtual_key = '1'; *shift_down = 1; return 1;
    case '@': *virtual_key = '2'; *shift_down = 1; return 1;
    case '#': *virtual_key = '3'; *shift_down = 1; return 1;
    case '$': *virtual_key = '4'; *shift_down = 1; return 1;
    case '%': *virtual_key = '5'; *shift_down = 1; return 1;
    case '^': *virtual_key = '6'; *shift_down = 1; return 1;
    case '&': *virtual_key = '7'; *shift_down = 1; return 1;
    case '*': *virtual_key = '8'; *shift_down = 1; return 1;
    case '(': *virtual_key = '9'; *shift_down = 1; return 1;
    case ')': *virtual_key = '0'; *shift_down = 1; return 1;
    case '-': *virtual_key = 0xbd; return 1;
    case '_': *virtual_key = 0xbd; *shift_down = 1; return 1;
    case '=': *virtual_key = 0xbb; return 1;
    case '+': *virtual_key = 0xbb; *shift_down = 1; return 1;
    case '[': *virtual_key = 0xdb; return 1;
    case ']': *virtual_key = 0xdd; return 1;
    case '{': *virtual_key = 0xdb; *shift_down = 1; return 1;
    case '}': *virtual_key = 0xdd; *shift_down = 1; return 1;
    case '\\': *virtual_key = 0xdc; return 1;
    case '|': *virtual_key = 0xdc; *shift_down = 1; return 1;
    case ';': *virtual_key = 0xba; return 1;
    case ':': *virtual_key = 0xba; *shift_down = 1; return 1;
    case '\'': *virtual_key = 0xde; return 1;
    case '"': *virtual_key = 0xde; *shift_down = 1; return 1;
    case ',': *virtual_key = 0xbc; return 1;
    case '<': *virtual_key = 0xbc; *shift_down = 1; return 1;
    case '.': *virtual_key = 0xbe; return 1;
    case '>': *virtual_key = 0xbe; *shift_down = 1; return 1;
    case '/': *virtual_key = 0xbf; return 1;
    case '?': *virtual_key = 0xbf; *shift_down = 1; return 1;
    case '`': *virtual_key = 0xc0; return 1;
    case '~': *virtual_key = 0xc0; *shift_down = 1; return 1;
    default: return 0;
    }
}

static int type_source_text(const char *source)
{
    const char *character = source;

    while (*character != '\0') {
        BYTE virtual_key;
        int shift_down;

        if (*character == '\r') {
            ++character;
            continue;
        }
        if (*character == '\n') {
            press_key(VK_RETURN);
            ++character;
            continue;
        }

        if (!map_ascii_key(*character, &virtual_key, &shift_down)) return 0;

        if (shift_down) {
            keybd_event(VK_SHIFT, 0, 0, 0);
            Sleep(15);
        }
        keybd_event(virtual_key, 0, 0, 0);
        Sleep(20);
        keybd_event(virtual_key, 0, KEYEVENTF_KEYUP, 0);
        if (shift_down) {
            Sleep(10);
            keybd_event(VK_SHIFT, 0, KEYEVENTF_KEYUP, 0);
        }
        Sleep(15);
        ++character;
    }
    return 1;
}

static int type_and_save_program(HWND editor_window, int gui_profile)
{
    RECT client_rect;
    char source[TIKO_MAX_SOURCE_BYTES];
    DWORD source_length = 0;
    int dialog_width;
    int tab_count;
    int attempt;

    if (!read_test_source(gui_profile, source, sizeof(source), &source_length)) {
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                          "Could not read the staged smoke source.\r\n");
        return 0;
    }

    DeleteFileW(TIKO_SAVED_SOURCE);
    press_shortcut(VK_CONTROL, 'N');
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Typing the smoke program into Tiko.\r\n");
    if (!type_source_text(source)) {
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                          "A smoke source character has no CE key mapping.\r\n");
        return 0;
    }
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Source typed. Opening Tiko's Save dialog.\r\n");

    press_shortcut(VK_CONTROL, 'S');
    if (!GetClientRect(editor_window, &client_rect)) return 0;
    dialog_width = client_rect.right - 16;
    if (dialog_width > 720) dialog_width = 720;
    tab_count = (dialog_width >= 600) ? 6 : 5;
    for (attempt = 0; attempt < tab_count; ++attempt) press_key(VK_TAB);
    press_shortcut(VK_CONTROL, 'A');
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Entering untitled.bas in the Save dialog.\r\n");
    if (!type_source_text("untitled.bas")) return 0;
    press_key(VK_RETURN);
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Save submitted; waiting for the source file.\r\n");
    for (attempt = 0; attempt < 30; ++attempt) {
        if (GetFileAttributesW(TIKO_SAVED_SOURCE) != INVALID_FILE_ATTRIBUTES) {
            write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                              "Smoke source saved.\r\n");
            return 1;
        }
        Sleep(100);
    }

    (void)source_length;
    return 0;
}

#define TIKO_MAX_COMMAND_PROCESSES 32

struct command_processes
{
    DWORD process_ids[TIKO_MAX_COMMAND_PROCESSES];
    int count;
};

struct visible_console_windows
{
    const struct command_processes *processes;
    int count;
};

static int collect_command_processes(struct command_processes *processes)
{
    HANDLE snapshot;
    PROCESSENTRY32 process_entry;

    processes->count = 0;
    snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return -1;
    ZeroMemory(&process_entry, sizeof(process_entry));
    process_entry.dwSize = sizeof(process_entry);
    if (Process32First(snapshot, &process_entry)) {
        do {
            if (lstrcmpiW(process_entry.szExeFile, L"cmd.exe") == 0 ||
                lstrcmpiW(process_entry.szExeFile, L"command.exe") == 0) {
                if (processes->count >= TIKO_MAX_COMMAND_PROCESSES) {
                    CloseToolhelp32Snapshot(snapshot);
                    return -1;
                }
                processes->process_ids[processes->count] =
                    process_entry.th32ProcessID;
                ++processes->count;
            }
        } while (Process32Next(snapshot, &process_entry));
    } else {
        CloseToolhelp32Snapshot(snapshot);
        return -1;
    }
    CloseToolhelp32Snapshot(snapshot);
    return processes->count;
}

static BOOL CALLBACK count_visible_console_window(HWND window, LPARAM parameter)
{
    struct visible_console_windows *search =
        (struct visible_console_windows *)parameter;
    DWORD process_id = 0;
    int process_index;
    WCHAR title[160];

    if (!IsWindowVisible(window)) return TRUE;
    if (GetWindowTextW(window, title, (int)(sizeof(title) / sizeof(title[0]))) > 0 &&
        wcsstr(title, L"Command Prompt") != NULL) {
        ++search->count;
        return TRUE;
    }
    GetWindowThreadProcessId(window, &process_id);
    for (process_index = 0; process_index < search->processes->count;
         ++process_index) {
        if (search->processes->process_ids[process_index] == process_id) {
            ++search->count;
            break;
        }
    }
    return TRUE;
}

static int count_visible_console_windows(
    const struct command_processes *processes
)
{
    struct visible_console_windows search;

    search.processes = processes;
    search.count = 0;
    EnumWindows(count_visible_console_window, (LPARAM)&search);
    return search.count;
}

struct window_search
{
    DWORD process_id;
    HWND window;
};

static BOOL CALLBACK find_editor_window(HWND window, LPARAM parameter)
{
    struct window_search *search = (struct window_search *)parameter;
    DWORD window_process_id = 0;
    WCHAR title[160];
    int title_length;

    if (!IsWindowVisible(window)) return TRUE;
    GetWindowThreadProcessId(window, &window_process_id);
    if (search->process_id != 0 && window_process_id != search->process_id)
        return TRUE;
    title_length = GetWindowTextW(window, title, (int)(sizeof(title) / sizeof(title[0])));
    if (title_length <= 0) return TRUE;
    if (wcsstr(title, L"Tiko") == NULL) return TRUE;

    search->window = window;
    return FALSE;
}

static HWND wait_for_editor_window(DWORD process_id)
{
    struct window_search search;
    int attempt;

    search.process_id = process_id;
    search.window = NULL;
    for (attempt = 0; attempt < 300; ++attempt) {
        EnumWindows(find_editor_window, (LPARAM)&search);
        if (search.window != NULL) return search.window;
        Sleep(100);
    }
    return NULL;
}

static int test_program_marker_exists(int gui_profile)
{
    WCHAR marker_path[MAX_PATH];
    HANDLE marker;
    DWORD bytes_read = 0;
    char marker_text[96];
    const char *expected_text = gui_profile ?
        "TIKO_WINCE_GFX_F5_OK" : "TIKO_WINCE_CONSOLE_F5_OK";

    lstrcpyW(marker_path, TIKO_TEST_ROOT);
    lstrcatW(marker_path, gui_profile ? L"\\gui-result.txt" :
                                         L"\\console-result.txt");
    marker = CreateFileW(marker_path, GENERIC_READ, FILE_SHARE_READ,
                         NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (marker == INVALID_HANDLE_VALUE) return 0;
    if (!ReadFile(marker, marker_text, sizeof(marker_text) - 1,
                  &bytes_read, NULL) || bytes_read == 0) {
        CloseHandle(marker);
        return 0;
    }
    CloseHandle(marker);
    marker_text[bytes_read] = '\0';
    return strstr(marker_text, expected_text) != NULL;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous_instance,
                   LPWSTR command_line, int show_command)
{
    WCHAR mode_path[MAX_PATH];
    HANDLE mode_file;
    DWORD bytes_read = 0;
    char mode_text[16] = { 0 };
    char result_text[192];
    int gui_profile;
    int visible_windows_before;
    int visible_windows_after;
    struct command_processes command_processes_before;
    struct command_processes command_processes_after;
    int result_status = 0;
    DWORD profile_error = 0;
    SHELLEXECUTEINFO execute_info;
    HWND editor_window;
    int attempt;

    (void)instance;
    (void)previous_instance;
    (void)command_line;
    (void)show_command;

    lstrcpyW(mode_path, TIKO_TEST_ROOT);
    lstrcatW(mode_path, L"\\f5-mode.txt");
    mode_file = CreateFileW(mode_path, GENERIC_READ, FILE_SHARE_READ,
                            NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (mode_file != INVALID_HANDLE_VALUE) {
        ReadFile(mode_file, mode_text, sizeof(mode_text) - 1, &bytes_read, NULL);
        CloseHandle(mode_file);
    }
    gui_profile = (mode_text[0] == 'g' || mode_text[0] == 'G');
    DeleteFileW(TIKO_TEST_ROOT L"\\gui-result.txt");
    DeleteFileW(TIKO_TEST_ROOT L"\\console-result.txt");
    DeleteFileW(TIKO_SAVED_SOURCE);
    if (!prepare_build_profile(gui_profile, &profile_error)) {
        sprintf(result_text, "Could not prepare the private build profile: %lu\r\n",
                profile_error);
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt", result_text);
        write_shared_text(TIKO_TEST_DONE, "done\r\n");
        return 4;
    }
    if (collect_command_processes(&command_processes_before) < 0) {
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                          "Could not inspect the CE process list.\r\n");
        write_shared_text(TIKO_TEST_DONE, "done\r\n");
        return 5;
    }
    visible_windows_before =
        count_visible_console_windows(&command_processes_before);

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = TIKO_EDITOR_PATH;
    execute_info.lpDirectory = TIKO_APP_DIRECTORY;
    execute_info.nShow = SW_SHOWNORMAL;

    if (!ShellExecuteEx(&execute_info)) {
        sprintf(result_text, "ShellExecuteEx failed: %lu\r\n", GetLastError());
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt", result_text);
        write_shared_text(TIKO_TEST_DONE, "done\r\n");
        return 2;
    }
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Tiko process created; waiting for its window.\r\n");

    editor_window = wait_for_editor_window(0);
    if (editor_window == NULL) {
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                          "Tiko window not found.\r\n");
        if (execute_info.hProcess != NULL) CloseHandle(execute_info.hProcess);
        write_shared_text(TIKO_TEST_DONE, "done\r\n");
        return 3;
    }

    SetForegroundWindow(editor_window);
    Sleep(1000);
    if (!type_and_save_program(editor_window, gui_profile)) {
        write_shared_text(TIKO_TEST_DONE, "done\r\n");
        if (execute_info.hProcess != NULL) CloseHandle(execute_info.hProcess);
        return 9;
    }
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "Smoke program typed and saved in Tiko. Sending F5.\r\n");
    keybd_event(VK_F5, 0, 0, 0);
    Sleep(100);
    keybd_event(VK_F5, 0, KEYEVENTF_KEYUP, 0);
    write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                      "F5 sent to Tiko.\r\n");

    for (attempt = 0; attempt < TIKO_F5_MARKER_WAIT_ATTEMPTS; ++attempt) {
        if (test_program_marker_exists(gui_profile)) break;
        Sleep(TIKO_F5_MARKER_WAIT_MILLISECONDS);
    }

    if (test_program_marker_exists(gui_profile)) {
        Sleep(500);
        if (collect_command_processes(&command_processes_after) < 0) {
            write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                              "Could not inspect CE process list after F5.\r\n");
            write_shared_text(TIKO_TEST_DONE, "done\r\n");
            return 6;
        }
        visible_windows_after =
            count_visible_console_windows(&command_processes_after);
        if (gui_profile &&
            visible_windows_after == visible_windows_before)
            write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                              "GUI program marker passed; no console window appeared.\r\n");
        else if (!gui_profile &&
                 visible_windows_after > visible_windows_before)
            write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                              "Console program marker passed; Command Prompt window appeared.\r\n");
        else {
            sprintf(result_text,
                    "Console check failed; command processes %d to %d, visible windows %d to %d.\r\n",
                    command_processes_before.count,
                    command_processes_after.count,
                    visible_windows_before,
                    visible_windows_after);
            write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                              result_text);
        }
        if ((gui_profile &&
             visible_windows_after != visible_windows_before) ||
            (!gui_profile &&
             visible_windows_after <= visible_windows_before))
            result_status = 7;
    } else {
        write_shared_text(TIKO_TEST_ROOT L"\\f5-launcher-result.txt",
                          "F5 sent; no test program marker appeared.\r\n");
        result_status = 8;
    }

    write_shared_text(TIKO_TEST_DONE, "done\r\n");
    if (execute_info.hProcess != NULL) CloseHandle(execute_info.hProcess);
    return result_status;
}

/* end of tiko-f5-launcher.c */
