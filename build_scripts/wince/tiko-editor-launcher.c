/*
    Project: FreeBASIC Windows CE qualification
    -------------------------------------------

    File: tiko-editor-launcher.c

    Purpose:

        Start the installed Tiko editor for CERF F5 qualification.

    Responsibilities:

        - launch Tiko from its installed shared-folder package
        - wait until Tiko's main window is visible
        - record that the editor is ready for UI automation

    This file intentionally does NOT contain:

        - FreeBASIC compilation
        - F5 or file-dialog input automation
        - emulator startup or ROM installation
*/

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define TIKO_TEST_ROOT L"\\Storage Card\\tiko-refresh-20261206"
#define TIKO_TEST_DONE L"\\Storage Card\\tiko-editor-launcher-20261206.done"
#define TIKO_TEST_CWD TIKO_TEST_ROOT L"\\settings-probe"
#define TIKO_EDITOR_PATH TIKO_TEST_ROOT L"\\Tiko\\tiko.exe"
#define TIKO_RESULT_PATH TIKO_TEST_ROOT L"\\f5-launcher-result.txt"

static void write_shared_text(const WCHAR *path, const char *text)
{
    HANDLE file = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD bytes_written = 0;

    if (file == INVALID_HANDLE_VALUE) return;
    WriteFile(file, text, (DWORD)strlen(text), &bytes_written, NULL);
    CloseHandle(file);
}

struct window_search
{
    HWND window;
};

static BOOL CALLBACK find_editor_window(HWND window, LPARAM parameter)
{
    struct window_search *search = (struct window_search *)parameter;
    WCHAR title[160];
    int title_length;

    if (!IsWindowVisible(window)) return TRUE;
    title_length = GetWindowTextW(window, title,
                                  (int)(sizeof(title) / sizeof(title[0])));
    if (title_length <= 0 || wcsstr(title, L"Tiko") == NULL) return TRUE;

    search->window = window;
    return FALSE;
}

static HWND wait_for_editor_window(void)
{
    struct window_search search;
    int attempt;

    search.window = NULL;
    for (attempt = 0; attempt < 300; ++attempt) {
        EnumWindows(find_editor_window, (LPARAM)&search);
        if (search.window != NULL) return search.window;
        Sleep(100);
    }
    return NULL;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous_instance,
                   LPWSTR command_line, int show_command)
{
    SHELLEXECUTEINFO execute_info;
    HWND editor_window;

    (void)instance;
    (void)previous_instance;
    (void)command_line;
    (void)show_command;

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = TIKO_EDITOR_PATH;
    execute_info.lpDirectory = TIKO_TEST_CWD;
    execute_info.nShow = SW_SHOWNORMAL;

    if (!ShellExecuteEx(&execute_info)) {
        char error_text[96];
        sprintf(error_text, "ShellExecuteEx failed: %lu\r\n", GetLastError());
        write_shared_text(TIKO_RESULT_PATH, error_text);
        return 2;
    }

    editor_window = wait_for_editor_window();
    if (editor_window == NULL) {
        write_shared_text(TIKO_RESULT_PATH, "Tiko window not found.\r\n");
        if (execute_info.hProcess != NULL) CloseHandle(execute_info.hProcess);
        return 3;
    }

    write_shared_text(TIKO_RESULT_PATH, "Tiko window ready for F5 automation.\r\n");
    write_shared_text(TIKO_TEST_DONE, "done\r\n");
    if (execute_info.hProcess != NULL) CloseHandle(execute_info.hProcess);
    return 0;
}

/* end of tiko-editor-launcher.c */
