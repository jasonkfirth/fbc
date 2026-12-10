/*
    Project: FreeBASIC Windows CE qualification
    -------------------------------------------

    File: tiko-ce-console-install.c

    Purpose:

        Install the optional CE command processor and Pocket Console driver
        into the disposable CERF guest used to qualify Tiko's console F5 path.

    Responsibilities:

        - copy the verified command.exe and console-driver payloads into the
          guest Windows folder
        - launch the console-driver CAB with WCELOAD before copying the
          verified driver files directly when the installer omits them
        - record the installed files and any shell-launch error on shared storage

    This file intentionally does NOT contain:

        - Windows CE ROM modification or package redistribution
        - Tiko's FreeBASIC build logic
        - a replacement console implementation
*/

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>

#define TEST_ROOT L"\\Storage Card"
#define COMMAND_SOURCE TEST_ROOT L"\\optional-console\\command.exe"
#define CONSOLE_SOURCE TEST_ROOT L"\\optional-console\\console.dll"
#define PORT_SOURCE TEST_ROOT L"\\optional-console\\port.dll"
#define CONSOLE_CAB TEST_ROOT L"\\optional-console\\pocketconsole.arm.cab"
#define COMMAND_DESTINATION L"\\Windows\\cmd.exe"
#define TIKO_F5_LAUNCHER TEST_ROOT L"\\tiko-f5-launcher.exe"
#define TIKO_TEST_DIRECTORY TEST_ROOT L"\\settings-probe"
#define CONSOLE_PROBE TEST_ROOT L"\\tiko-console-host-probe.exe"
#define SHELLAPI_PROBE TEST_ROOT L"\\tiko-shellapi-probe.exe"
#define CONSOLE_DLL_CE2 L"\\Windows\\drivers\\console\\console.dll"
#define PORT_DLL_CE2 L"\\Windows\\drivers\\console\\port.dll"
#define CONSOLE_DLL_CE L"\\Windows\\console.dll"
#define PORT_DLL_CE L"\\Windows\\port.dll"
#define INSTALL_RESULT TEST_ROOT L"\\console-install-result.txt"
#define INSTALL_DONE TEST_ROOT L"\\tiko-console-install-20261209.done"
#define F5_MODE TEST_ROOT L"\\f5-mode.txt"

static void write_result(const char *message)
{
    HANDLE file = CreateFileW(INSTALL_RESULT, GENERIC_WRITE, FILE_SHARE_READ,
                              NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD bytes_written = 0;

    if (file == INVALID_HANDLE_VALUE) return;
    WriteFile(file, message, (DWORD)strlen(message), &bytes_written, NULL);
    CloseHandle(file);
}

static int copy_command_processor(void)
{
    return CopyFileW(COMMAND_SOURCE, COMMAND_DESTINATION, FALSE) != 0;
}

static int copy_console_driver_files(void)
{
    HKEY console_key;
    DWORD disposition;
    DWORD output_to = 0;
    LONG registry_result;

    if (!CreateDirectoryW(L"\\Windows\\drivers", NULL) &&
        GetLastError() != ERROR_ALREADY_EXISTS) return 0;
    if (!CreateDirectoryW(L"\\Windows\\drivers\\console", NULL) &&
        GetLastError() != ERROR_ALREADY_EXISTS) return 0;
    if (!CopyFileW(CONSOLE_SOURCE, CONSOLE_DLL_CE2, FALSE)) return 0;
    if (!CopyFileW(PORT_SOURCE, PORT_DLL_CE2, FALSE)) return 0;
    if (!CopyFileW(CONSOLE_SOURCE, CONSOLE_DLL_CE, FALSE)) return 0;
    if (!CopyFileW(PORT_SOURCE, PORT_DLL_CE, FALSE)) return 0;

    registry_result = RegCreateKeyExW(
        HKEY_LOCAL_MACHINE, L"Drivers\\Console", 0, NULL, 0,
        KEY_SET_VALUE, NULL, &console_key, &disposition
    );
    if (registry_result != ERROR_SUCCESS) return 0;
    registry_result = RegSetValueExW(
        console_key, L"OutputTo", 0, REG_DWORD,
        (const BYTE *)&output_to, sizeof(output_to)
    );
    RegCloseKey(console_key);
    if (registry_result != ERROR_SUCCESS) return 0;
    return -1;
}

static int launch_console_host_probe(void)
{
    SHELLEXECUTEINFO execute_info;

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = CONSOLE_PROBE;
    execute_info.lpDirectory = TEST_ROOT;
    execute_info.nShow = SW_SHOWNORMAL;
    if (!ShellExecuteEx(&execute_info)) return 0;
    if (execute_info.hProcess != NULL) {
        WaitForSingleObject(execute_info.hProcess, 10000);
        CloseHandle(execute_info.hProcess);
    }
    return 1;
}

static int launch_shellapi_probe(void)
{
    SHELLEXECUTEINFO execute_info;

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = SHELLAPI_PROBE;
    execute_info.lpDirectory = TEST_ROOT;
    execute_info.nShow = SW_SHOWNORMAL;
    if (!ShellExecuteEx(&execute_info)) return 0;
    if (execute_info.hProcess != NULL) {
        WaitForSingleObject(execute_info.hProcess, 10000);
        CloseHandle(execute_info.hProcess);
    }
    return 1;
}

static int launch_tiko_f5_test(void)
{
    SHELLEXECUTEINFO execute_info;

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.lpVerb = L"open";
    execute_info.lpFile = TIKO_F5_LAUNCHER;
    execute_info.lpDirectory = TIKO_TEST_DIRECTORY;
    execute_info.nShow = SW_SHOWNORMAL;
    return ShellExecuteEx(&execute_info) != 0;
}

static char requested_probe_mode(void)
{
    HANDLE mode_file;
    char mode_text[8] = { 0 };
    DWORD bytes_read = 0;

    mode_file = CreateFileW(F5_MODE, GENERIC_READ, FILE_SHARE_READ, NULL,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (mode_file == INVALID_HANDLE_VALUE) return '\0';
    ReadFile(mode_file, mode_text, sizeof(mode_text) - 1, &bytes_read, NULL);
    CloseHandle(mode_file);
    if (bytes_read == 0) return '\0';
    if (mode_text[0] == 'p' || mode_text[0] == 'P') return 'p';
    if (mode_text[0] == 'c' || mode_text[0] == 'C') return 'c';
    return '\0';
}

static int install_console_driver(void)
{
    SHELLEXECUTEINFO execute_info;
    static WCHAR install_arguments[] =
        L"/noaskdest \"" CONSOLE_CAB L"\"";

    ZeroMemory(&execute_info, sizeof(execute_info));
    execute_info.cbSize = sizeof(execute_info);
    execute_info.fMask = SEE_MASK_NOCLOSEPROCESS;
    execute_info.lpVerb = L"open";
    execute_info.lpFile = L"\\Windows\\wceload.exe";
    execute_info.lpParameters = install_arguments;
    execute_info.lpDirectory = TEST_ROOT;
    execute_info.nShow = SW_SHOWNORMAL;

    if (!ShellExecuteEx(&execute_info)) return 0;
    if (execute_info.hProcess != NULL) {
        DWORD wait_result = WaitForSingleObject(execute_info.hProcess, 60000);
        DWORD exit_code = STILL_ACTIVE;
        if (wait_result == WAIT_OBJECT_0)
            GetExitCodeProcess(execute_info.hProcess, &exit_code);
        CloseHandle(execute_info.hProcess);
        if (wait_result != WAIT_OBJECT_0) return 0;
        if (exit_code != 0) {
            char result_text[96];
            sprintf(result_text, "WCELOAD exit code: %lu\r\n", exit_code);
            write_result(result_text);
        }
    }
    return 1;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous_instance,
                   LPWSTR command_line, int show_command)
{
    DWORD console_attributes;
    DWORD port_attributes;
    char probe_mode;
    char result_text[160];

    (void)instance;
    (void)previous_instance;
    (void)show_command;

    if (!copy_command_processor()) {
        sprintf(result_text, "CopyFileW failed: %lu\r\n", GetLastError());
        write_result(result_text);
        return 2;
    }

    if (!install_console_driver()) {
        sprintf(result_text, "WCELOAD launch failed: %lu\r\n", GetLastError());
        write_result(result_text);
        return 3;
    }

    Sleep(1000);
    console_attributes = GetFileAttributesW(CONSOLE_DLL_CE2);
    port_attributes = GetFileAttributesW(PORT_DLL_CE2);
    if (console_attributes == INVALID_FILE_ATTRIBUTES ||
        port_attributes == INVALID_FILE_ATTRIBUTES) {
        if (!copy_console_driver_files()) {
            sprintf(result_text, "Console driver copy failed: %lu\r\n",
                    GetLastError());
            write_result(result_text);
            return 4;
        }
    }
    console_attributes = GetFileAttributesW(CONSOLE_DLL_CE2);
    port_attributes = GetFileAttributesW(PORT_DLL_CE2);
    if (console_attributes == INVALID_FILE_ATTRIBUTES)
        console_attributes = GetFileAttributesW(CONSOLE_DLL_CE);
    if (port_attributes == INVALID_FILE_ATTRIBUTES)
        port_attributes = GetFileAttributesW(PORT_DLL_CE);

    if (console_attributes == INVALID_FILE_ATTRIBUTES ||
        port_attributes == INVALID_FILE_ATTRIBUTES) {
        write_result("WCELOAD completed; console driver files are absent from CE2 and Windows folders.\r\n");
        {
            HANDLE done = CreateFileW(INSTALL_DONE, GENERIC_WRITE, FILE_SHARE_READ,
                                      NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            DWORD bytes_written = 0;
            if (done != INVALID_HANDLE_VALUE) {
                WriteFile(done, "done\r\n", 6, &bytes_written, NULL);
                CloseHandle(done);
            }
        }
        return 4;
    }

    probe_mode = requested_probe_mode();
    if (command_line != NULL && (command_line[0] == L'p' || command_line[0] == L'c'))
        probe_mode = (char)command_line[0];
    if (probe_mode == 'p') {
        if (!launch_shellapi_probe()) {
            sprintf(result_text, "Console drivers installed; probe launch failed: %lu\r\n",
                    GetLastError());
            write_result(result_text);
            return 5;
        }
        write_result("Console drivers installed; ShellExecuteEx probe launched.\r\n");
    } else if (probe_mode == 'c') {
        if (!launch_console_host_probe()) {
            sprintf(result_text, "Console drivers installed; console probe launch failed: %lu\r\n",
                    GetLastError());
            write_result(result_text);
            return 5;
        }
        write_result("command.exe and console driver files are installed; console host probe launched.\r\n");
    } else {
        if (!launch_tiko_f5_test()) {
            sprintf(result_text, "Console drivers installed; F5 test launch failed: %lu\r\n",
                    GetLastError());
            write_result(result_text);
            return 5;
        }
        write_result("command.exe and console driver files are installed; Tiko launched.\r\n");
    }
    {
        HANDLE done = CreateFileW(INSTALL_DONE, GENERIC_WRITE, FILE_SHARE_READ,
                                  NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        DWORD bytes_written = 0;
        if (done != INVALID_HANDLE_VALUE) {
            WriteFile(done, "done\r\n", 6, &bytes_written, NULL);
            CloseHandle(done);
        }
    }
    return 0;
}

/* end of tiko-ce-console-install.c */
