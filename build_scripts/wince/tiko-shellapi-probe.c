/*
    Project: FreeBASIC Windows CE qualification
    -------------------------------------------

    File: tiko-shellapi-probe.c

    Purpose:

        Inspect the process handle and exit status returned by ShellExecuteExW
        on the Windows CE ROM used for Tiko qualification.

    Responsibilities:

        - launch the CE FBC proxy through the native shell API
        - wait on a returned process handle when available
        - record the launch, wait, and exit-code results on shared storage

    This file intentionally does NOT contain:

        - compiler or linker logic
        - Tiko UI automation
        - host bridge implementation
*/

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define TEST_ROOT L"\\Storage Card\\tiko-refresh-20261206"
#define PROXY_PATH TEST_ROOT L"\\Tiko\\tools\\tiko-fbc-bridge.exe"
#define BRIDGE_ARGUMENTS \
    L"--tiko-root \"\\Storage Card\\tiko-refresh-20261206\\Tiko\" -version"
#define RESULT_PATH TEST_ROOT L"\\shellapi-probe-result.txt"

static void write_result(const char *text)
{
    HANDLE file = CreateFileW(RESULT_PATH, GENERIC_WRITE, FILE_SHARE_READ,
                              NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD bytes_written = 0;

    if (file == INVALID_HANDLE_VALUE) return;
    WriteFile(file, text, (DWORD)strlen(text), &bytes_written, NULL);
    CloseHandle(file);
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous_instance,
                   LPWSTR command_line, int show_command)
{
    SHELLEXECUTEINFO execute_info;
    WCHAR module_path[MAX_PATH];
    char module_path_text[MAX_PATH * 4];
    char command_line_text[MAX_PATH * 4];
    DWORD wait_result = WAIT_FAILED;
    DWORD exit_code = STILL_ACTIVE;
    DWORD module_path_length;
    char result_text[512];
    BOOL launch_result;
    int path_converted;

    (void)instance;
    (void)previous_instance;
    (void)command_line;
    (void)show_command;

    module_path_length = GetModuleFileNameW(instance, module_path, MAX_PATH);
    path_converted = 0;
    if (module_path_length > 0 && module_path_length < MAX_PATH) {
        path_converted = WideCharToMultiByte(
            CP_UTF8, 0, module_path, -1, module_path_text,
            sizeof(module_path_text), NULL, NULL
        );
    }
    if (path_converted == 0) strcpy(module_path_text, "unavailable");
    path_converted = (command_line == NULL) ? 0 : WideCharToMultiByte(
        CP_UTF8, 0, command_line, -1, command_line_text,
        sizeof(command_line_text), NULL, NULL
    );
    if (path_converted == 0) strcpy(command_line_text, "unavailable");

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = PROXY_PATH;
    execute_info.lpParameters = BRIDGE_ARGUMENTS;
    execute_info.nShow = SW_SHOWNORMAL;

    launch_result = ShellExecuteEx(&execute_info);
    if (launch_result && execute_info.hProcess != NULL) {
        wait_result = WaitForSingleObject(execute_info.hProcess, 30000);
        if (wait_result == WAIT_OBJECT_0)
            GetExitCodeProcess(execute_info.hProcess, &exit_code);
        CloseHandle(execute_info.hProcess);
    }

    sprintf(result_text,
            "module=%s\r\ncommand=%s\r\nlaunch=%d error=%lu handle=%p wait=%lu exit=%lu\r\n",
            module_path_text, command_line_text, (int)launch_result,
            GetLastError(), execute_info.hProcess, wait_result, exit_code);
    write_result(result_text);
    return 0;
}

/* end of tiko-shellapi-probe.c */
