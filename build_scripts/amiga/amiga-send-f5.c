/*
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-send-f5.c

    Purpose:

        Launch Tiko F5 smoke sources or a Workbench display-mode probe in a
        headless FS-UAE test.

    Responsibilities:

        - select one of the packaged smoke sources
        - expose the packaged FreeBASIC compiler path to the child process
        - select the package's native settings directory for clean VM runs
        - start Tiko in a CLI process with the package's supported stack size
        - wait for its success marker when an F5 build is requested
        - focus Tiko's editor window before injecting the F5 key
        - record the detected window title for readiness diagnostics
        - verify console-window behavior for terminal and graphics samples
        - click the Build and Run toolbar button for an input-path control
        - launch ScreenMode and inspect its active Workbench screen
        - open input.device and send bounded raw-key and mouse events
        - release the device resources on every exit path

    This file intentionally does NOT contain:

        - general Tiko startup configuration
        - screenshot capture or emulator control
*/

#include <devices/input.h>
#include <devices/inputevent.h>
#include <dos/dostags.h>
#include <dos/var.h>
#include <dos/dosextens.h>
#include <exec/io.h>
#include <exec/ports.h>
#include <graphics/gfxbase.h>
#include <intuition/intuitionbase.h>
#include <intuition/screens.h>
#include <proto/dos.h>
#include <proto/exec.h>
#include <proto/graphics.h>
#include <proto/intuition.h>
#include <stddef.h>
#include <string.h>

/* Raw Amiga keyboard code 0x54 is F5, after F1-F4 at 0x50-0x53. */
#define AMIGA_RAWKEY_F4 0x53
#define AMIGA_RAWKEY_DOWN 0x4D
#define AMIGA_RAWKEY_F5 0x54
#define AMIGA_F5_KEY_HOLD_TICKS 10        /* 200 ms at 50 DOS ticks per second. */
#define AMIGA_F5_WAIT_TICKS 500          /* Ten seconds at 50 DOS ticks per second. */
#define AMIGA_F5_TIMEOUT_POLLS 150       /* 150 polls x 100 ticks gives five minutes. */
#define AMIGA_F5_POLL_TICKS 100          /* Poll the sample marker every two seconds. */
#define AMIGA_TIKO_FBC_BIN_PATH "Tiko:toolchains/FreeBASIC/bin"
#define AMIGA_TIKO_WINDOW_WAIT_POLLS 180 /* One poll per second for three minutes. */
#define AMIGA_TIKO_WINDOW_POLL_TICKS 50  /* 50 DOS ticks equal one second. */
#define AMIGA_TIKO_CONSOLE_WAIT_POLLS 100 /* Ten seconds for a CON: window to open. */
#define AMIGA_TIKO_CONSOLE_POLL_TICKS 5  /* Check console startup every 100 ms. */
#define AMIGA_TIKO_MAX_SCREENS 64         /* Bound traversal of Intuition's screen list. */
#define AMIGA_TIKO_MAX_WINDOWS 256        /* Bound traversal of each screen's windows. */
#define AMIGA_TIKO_CHILD_STACK_SIZE 8388608UL /* 8 MiB for the Amiga IDE child. */
#define AMIGA_FBC_CHILD_STACK_SIZE 8388608UL  /* 8 MiB for compiler and GCC. */

struct GfxBase *GfxBase;
struct IntuitionBase *IntuitionBase;
static const char *amiga_child_program;
static const char *amiga_child_arguments;
static const char *amiga_child_system_command;
static int amiga_child_run_system;
static int amiga_child_use_console;
static int amiga_child_capture_output_to_file;
static int amiga_child_use_user_shell;
static int amiga_child_run_asynchronously;
static int amiga_child_use_nil_shell_handles;
static ULONG amiga_child_stack_size = AMIGA_TIKO_CHILD_STACK_SIZE;
static char amiga_last_window_title[128];
static int amiga_window_seen;

static void write_test_marker(const char *path, const char *value)
{
    BPTR output = Open((CONST_STRPTR)path, MODE_NEWFILE);
    if (output == 0) return;
    Write(output, (APTR)value, (LONG)strlen(value));
    Close(output);
}

static char *append_long_value(char *destination, LONG value)
{
    char digits[12];
    ULONG magnitude = value < 0 ? 0UL - (ULONG)value : (ULONG)value;
    unsigned int digit_count = 0;

    if (value < 0) *destination++ = '-';
    do {
        digits[digit_count++] = (char)('0' + magnitude % 10);
        magnitude /= 10;
    } while (magnitude != 0);
    while (digit_count != 0)
        *destination++ = digits[--digit_count];
    return destination;
}

static void write_system_result_marker(const char *path, LONG result,
                                       LONG io_error)
{
    static const char result_prefix[] = "rc=";
    static const char error_prefix[] = " ioerr=";
    char text[48];
    char *cursor = text;

    memcpy(cursor, result_prefix, sizeof(result_prefix) - 1);
    cursor += sizeof(result_prefix) - 1;
    cursor = append_long_value(cursor, result);
    memcpy(cursor, error_prefix, sizeof(error_prefix) - 1);
    cursor += sizeof(error_prefix) - 1;
    cursor = append_long_value(cursor, io_error);
    *cursor++ = '\n';
    *cursor = '\0';
    write_test_marker(path, text);
}

static void write_intuition_window_snapshot(void)
{
    static const char newline[] = "\n";
    static const char no_windows[] = "No Intuition windows\n";
    BPTR output;

    output = Open((CONST_STRPTR)"Tiko:amiga-f5-window-snapshot.log",
                  MODE_NEWFILE);
    if (output == 0) return;
    if (amiga_window_seen) {
        Write(output, (APTR)amiga_last_window_title,
              (LONG)strlen(amiga_last_window_title));
        Write(output, (APTR)newline, 1);
    } else {
        Write(output, (APTR)no_windows, (LONG)(sizeof(no_windows) - 1));
    }
    Close(output);
}

static int write_fbc_compile_script(void)
{
    static const char script[] =
        "Stack 8388608\n"
        "Tiko:toolchains/FreeBASIC/bin/fbc "
        "-v -Wc -v -prefix Tiko:toolchains/FreeBASIC -x "
        "Tiko:amiga-fbc-probe Tiko:terminal-f5.bas\n";
    BPTR output = Open((CONST_STRPTR)"Tiko:amiga-fbc-probe-startup",
                       MODE_NEWFILE);
    LONG bytes_written;

    if (output == 0) return 0;
    bytes_written = Write(output, (APTR)script, (LONG)(sizeof(script) - 1));
    Close(output);
    if (bytes_written != (LONG)(sizeof(script) - 1)) {
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-probe-startup");
        return 0;
    }
    return 1;
}

static int write_fbc_object_script(void)
{
    static const char script[] =
        "Stack 8388608\n"
        "Echo \"started\" >Tiko:amiga-fbc-object-started\n"
        "Tiko:toolchains/FreeBASIC/bin/fbc "
        "-v -Wc -v -prefix Tiko:toolchains/FreeBASIC "
        "-c -o Tiko:amiga-fbc-probe.o Tiko:terminal-f5.bas\n"
        "Echo \"$RC\" >Tiko:amiga-fbc-object-returned\n";
    BPTR output = Open((CONST_STRPTR)"Tiko:amiga-fbc-object-startup",
                       MODE_NEWFILE);
    LONG bytes_written;

    if (output == 0) return 0;
    bytes_written = Write(output, (APTR)script, (LONG)(sizeof(script) - 1));
    Close(output);
    if (bytes_written != (LONG)(sizeof(script) - 1)) {
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-object-startup");
        return 0;
    }
    return 1;
}

static int amiga_child_returned_successfully(void)
{
    char result[5];
    BPTR input = Open((CONST_STRPTR)"Tiko:amiga-f5-child-returned",
                      MODE_OLDFILE);
    LONG bytes_read;

    if (input == 0) return 0;
    bytes_read = Read(input, (APTR)result, sizeof(result));
    Close(input);
    return bytes_read == (LONG)sizeof(result) &&
        memcmp(result, "rc=0\n", sizeof(result)) == 0;
}

static int amiga_set_fbc_environment_variables(void)
{
    static const char gcc_path[] = "GG:bin/gcc";
    static const char hunk_path[] = "GG:bin/elf2hunk";
    static const char tool_path[] = "GG:bin";
    static const char compiler_path[] = "GG:bin";
    static const char gcc_exec_prefix[] = "GG:lib/gcc-lib/";
    static const char freebasic_path[] = AMIGA_TIKO_FBC_BIN_PATH "/fbc";
    static const char config_path[] = "Tiko:";
    BPTR hunk_converter;

    if (!SetVar((CONST_STRPTR)"TIKO_FBC", (CONST_STRPTR)freebasic_path,
                sizeof(freebasic_path) - 1, GVF_GLOBAL_ONLY) ||
        !SetVar((CONST_STRPTR)"TIKO_FBC", (CONST_STRPTR)freebasic_path,
                sizeof(freebasic_path) - 1, GVF_LOCAL_ONLY) ||
        !SetVar((CONST_STRPTR)"XDG_CONFIG_HOME", (CONST_STRPTR)config_path,
                sizeof(config_path) - 1, GVF_GLOBAL_ONLY) ||
        !SetVar((CONST_STRPTR)"XDG_CONFIG_HOME", (CONST_STRPTR)config_path,
                sizeof(config_path) - 1, GVF_LOCAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-compiler-env-failed", "failed\n");
        return 0;
    }
    if (!SetVar((CONST_STRPTR)"GCC", (CONST_STRPTR)gcc_path,
                sizeof(gcc_path) - 1, GVF_GLOBAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-gcc-env-failed", "failed\n");
        return 0;
    }
    if (!SetVar((CONST_STRPTR)"GCC", (CONST_STRPTR)gcc_path,
                sizeof(gcc_path) - 1, GVF_LOCAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-gcc-local-env-failed", "failed\n");
        return 0;
    }
    if (!SetVar((CONST_STRPTR)"PATH", (CONST_STRPTR)tool_path,
                sizeof(tool_path) - 1, GVF_GLOBAL_ONLY) ||
        !SetVar((CONST_STRPTR)"PATH", (CONST_STRPTR)tool_path,
                sizeof(tool_path) - 1, GVF_LOCAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-path-env-failed", "failed\n");
        return 0;
    }
    if (!SetVar((CONST_STRPTR)"COMPILER_PATH", (CONST_STRPTR)compiler_path,
                sizeof(compiler_path) - 1, GVF_GLOBAL_ONLY) ||
        !SetVar((CONST_STRPTR)"COMPILER_PATH", (CONST_STRPTR)compiler_path,
                sizeof(compiler_path) - 1, GVF_LOCAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-compiler-path-env-failed", "failed\n");
        return 0;
    }
    if (!SetVar((CONST_STRPTR)"GCC_EXEC_PREFIX", (CONST_STRPTR)gcc_exec_prefix,
                sizeof(gcc_exec_prefix) - 1, GVF_GLOBAL_ONLY) ||
        !SetVar((CONST_STRPTR)"GCC_EXEC_PREFIX", (CONST_STRPTR)gcc_exec_prefix,
                sizeof(gcc_exec_prefix) - 1, GVF_LOCAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-gcc-prefix-env-failed", "failed\n");
        return 0;
    }
    write_test_marker("Tiko:amiga-f5-gcc-env-set", "set\n");

    hunk_converter = Lock((CONST_STRPTR)hunk_path, SHARED_LOCK);
    if (hunk_converter != 0) {
        UnLock(hunk_converter);
        if (!SetVar((CONST_STRPTR)"ELF2HUNK", (CONST_STRPTR)hunk_path,
                    sizeof(hunk_path) - 1, GVF_GLOBAL_ONLY))
            return 0;
        if (!SetVar((CONST_STRPTR)"ELF2HUNK", (CONST_STRPTR)hunk_path,
                    sizeof(hunk_path) - 1, GVF_LOCAL_ONLY))
            return 0;
    }

    write_test_marker("Tiko:amiga-f5-gcc-pack-ready", "ready\n");
    return 1;
}

static int amiga_prepare_fbc_environment(void)
{
    BPTR toolchain_directory;

    /* The clean test volume stages GCC-Pack as SYS:GG.  Assign it before
       resolving a GG: path, or DOS may wait for a volume named GG. */
    toolchain_directory = Lock((CONST_STRPTR)"SYS:GG", SHARED_LOCK);
    if (toolchain_directory == 0) {
        write_test_marker("Tiko:amiga-f5-gcc-root-lock-failed", "failed\n");
        return 0;
    }
    UnLock(toolchain_directory);

    /* GCC starts as and ld in child processes that must resolve GG: too. */
    if (!AssignPath((CONST_STRPTR)"GG", (CONST_STRPTR)"SYS:GG")) {
        write_test_marker("Tiko:amiga-f5-gcc-assign-failed", "failed\n");
        return 0;
    }
    write_test_marker("Tiko:amiga-f5-gcc-assigned", "assigned\n");
    return amiga_set_fbc_environment_variables();
}

static int amiga_add_guest_tools_to_cli_path(void)
{
    static const char gcc_path_command[] = "Path GG:bin ADD";
    static const char fbc_path_command[] =
        "Path " AMIGA_TIKO_FBC_BIN_PATH " ADD";
    BPTR input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
    LONG gcc_result, fbc_result;

    if (input == 0) return 0;
    /* Nested GCC tools and Tiko's configured FBC alias share this CLI path. */
    gcc_result = Execute((CONST_STRPTR)gcc_path_command, 0, input);
    fbc_result = Execute((CONST_STRPTR)fbc_path_command, 0, input);
    Close(input);
    return gcc_result != 0 && fbc_result != 0;
}

static LONG amiga_run_child_program(void)
{
    struct CommandLineInterface *cli = Cli();
    struct TagItem system_tags[] = {
        { SYS_Input, 0 },
        { SYS_Output, 0 },
        { SYS_Asynch, FALSE },
        { SYS_UserShell, FALSE },
        { TAG_DONE, 0 }
    };
    BPTR system_input = 0;
    BPTR system_output = 0;
    BPTR previous_module = 0;
    BPTR segment;
    BPTR working_directory;
    BPTR program_directory;
    BPTR previous_program_directory;
    char previous_name[128];
    LONG result, system_error;

    write_test_marker("Tiko:amiga-f5-child-entered", "entered\n");
    /* Establish the working directory with a lock owned by this process.
       DOS releases its current directory lock when the child exits. */
    working_directory = Lock((CONST_STRPTR)"Tiko:", SHARED_LOCK);
    if (working_directory == 0) return 20;
    UnLock(CurrentDir(working_directory));
    if (!amiga_set_fbc_environment_variables())
        return 20;
    /* Path is CLI-local, so add GG:bin in the process that invokes GCC. */
    if (!amiga_add_guest_tools_to_cli_path()) {
        write_test_marker("Tiko:amiga-f5-gcc-path-failed", "failed\n");
        return 20;
    }
    if (amiga_child_run_system) {
        BPTR tool_console = 0;
        BPTR previous_error = 0;
        int restore_error = 0;
        struct Process *process = (struct Process *)FindTask(NULL);

        if (amiga_child_use_console) {
            if (amiga_child_capture_output_to_file)
                tool_console = Open(
                    (CONST_STRPTR)"Tiko:amiga-f5-system-output.log",
                    MODE_NEWFILE
                );
            else
                tool_console = Open(
                    (CONST_STRPTR)"CON:0/0/800/560/FreeBASIC linker output",
                    MODE_NEWFILE
                );
            if (tool_console == 0) return 20;
            if (process == NULL) {
                Close(tool_console);
                return 20;
            }
            previous_error = process->pr_CES;
            process->pr_CES = tool_console;
            restore_error = 1;
            system_tags[0].ti_Data = (ULONG)tool_console;
            system_tags[1].ti_Data = (ULONG)tool_console;
        } else {
            if (amiga_child_use_nil_shell_handles) {
                system_input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
                system_output = Open((CONST_STRPTR)"NIL:", MODE_NEWFILE);
                if (system_input == 0 || system_output == 0) {
                    if (system_input != 0) Close(system_input);
                    if (system_output != 0) Close(system_output);
                    return 20;
                }
                system_tags[0].ti_Data = (ULONG)system_input;
                system_tags[1].ti_Data = (ULONG)system_output;
            } else {
                if (process == NULL) return 20;
                /* SystemTagList takes error output from pr_CES separately. */
                previous_error = process->pr_CES;
                process->pr_CES = (BPTR)Output();
                restore_error = 1;
                system_tags[0].ti_Data = (ULONG)Input();
                system_tags[1].ti_Data = (ULONG)Output();
            }
        }
        system_tags[2].ti_Data =
            (ULONG)(amiga_child_run_asynchronously != 0);
        system_tags[3].ti_Data =
            (ULONG)(amiga_child_use_user_shell != 0);
        result = SystemTagList((CONST_STRPTR)amiga_child_system_command,
                               system_tags);
        /* DOS calls after SystemTagList can overwrite its failure code. */
        system_error = IoErr();
        if (restore_error)
            process->pr_CES = previous_error;
        if (amiga_child_capture_output_to_file && tool_console != 0)
            Close(tool_console);
        if (amiga_child_use_nil_shell_handles && result == -1) {
            Close(system_input);
            Close(system_output);
        }
        if (result == 0)
            write_test_marker("Tiko:amiga-f5-child-returned", "rc=0\n");
        else
            write_system_result_marker("Tiko:amiga-f5-child-returned",
                                       result, system_error);
        if (amiga_child_use_console && !amiga_child_capture_output_to_file)
            Delay(150);
        return result;
    }
    segment = LoadSeg((CONST_STRPTR)amiga_child_program);
    if (segment == 0) {
        write_test_marker("Tiko:amiga-f5-child-load-failed", "load failed\n");
        return 20;
    }
    write_test_marker("Tiko:amiga-f5-child-loaded", "loaded\n");
    program_directory = Lock((CONST_STRPTR)"Tiko:", SHARED_LOCK);
    if (program_directory == 0) {
        UnLoadSeg(segment);
        return 20;
    }
    if (!GetProgramName((STRPTR)previous_name, sizeof(previous_name)))
        previous_name[0] = '\0';
    SetProgramName((CONST_STRPTR)amiga_child_program);
    previous_program_directory = SetProgramDir(program_directory);
    if (cli != NULL) {
        previous_module = cli->cli_Module;
        cli->cli_Module = segment;
    }

    write_test_marker("Tiko:amiga-f5-runcommand-entered", "entered\n");
    result = RunCommand(segment, amiga_child_stack_size,
        (CONST_STRPTR)amiga_child_arguments,
        (LONG)strlen(amiga_child_arguments));
    write_test_marker("Tiko:amiga-f5-runcommand-returned",
        result == 0 ? "rc=0\n" : "rc=nonzero\n");
    write_test_marker("Tiko:amiga-f5-child-returned",
        result == 0 ? "rc=0\n" : "rc=nonzero\n");

    SetProgramName((CONST_STRPTR)previous_name);
    program_directory = SetProgramDir(previous_program_directory);
    if (program_directory != 0) UnLock(program_directory);
    if (cli != NULL) cli->cli_Module = previous_module;
    UnLoadSeg(segment);
    return result;
}

static int send_raw_key(UWORD raw_key_code)
{
    struct MsgPort *reply_port;
    struct IOStdReq *input_request;
    struct InputEvent event = { 0 };
    int result = 0;

    reply_port = CreateMsgPort();
    if (reply_port == NULL) return 20;

    input_request = (struct IOStdReq *)CreateIORequest(
        reply_port, sizeof(struct IOStdReq)
    );
    if (input_request == NULL) {
        DeleteMsgPort(reply_port);
        return 20;
    }

    if (OpenDevice((CONST_STRPTR)"input.device", 0,
                   (struct IORequest *)input_request, 0) != 0) {
        DeleteIORequest((struct IORequest *)input_request);
        DeleteMsgPort(reply_port);
        return 20;
    }

    /* IND_WRITEEVENT forwards each structure through the input handler chain. */
    event.ie_Class = IECLASS_RAWKEY;
    event.ie_Code = raw_key_code;
    input_request->io_Command = IND_WRITEEVENT;
    input_request->io_Data = (APTR)&event;
    input_request->io_Length = sizeof(struct InputEvent);
    if (DoIO((struct IORequest *)input_request) != 0) result = 20;

    /* Keep the synthetic key down long enough for the GUI input loop to poll. */
    Delay(AMIGA_F5_KEY_HOLD_TICKS);

    event.ie_Code = IECODE_UP_PREFIX | raw_key_code;
    input_request->io_Command = IND_WRITEEVENT;
    input_request->io_Data = (APTR)&event;
    input_request->io_Length = sizeof(struct InputEvent);
    if (DoIO((struct IORequest *)input_request) != 0) result = 20;

    CloseDevice((struct IORequest *)input_request);
    DeleteIORequest((struct IORequest *)input_request);
    DeleteMsgPort(reply_port);
    return result;
}

static int send_f5(void)
{
    return send_raw_key(AMIGA_RAWKEY_F5);
}

static int send_mouse_click(LONG x, LONG y)
{
    struct MsgPort *reply_port;
    struct IOStdReq *input_request;
    struct InputEvent events[3] = { 0 };
    size_t index;
    int result = 0;

    reply_port = CreateMsgPort();
    if (reply_port == NULL) return 20;

    input_request = (struct IOStdReq *)CreateIORequest(
        reply_port, sizeof(struct IOStdReq)
    );
    if (input_request == NULL) {
        DeleteMsgPort(reply_port);
        return 20;
    }

    if (OpenDevice((CONST_STRPTR)"input.device", 0,
                   (struct IORequest *)input_request, 0) != 0) {
        DeleteIORequest((struct IORequest *)input_request);
        DeleteMsgPort(reply_port);
        return 20;
    }

    /* Pointer positions are screen-relative, as required by input.device. */
    events[0].ie_Class = IECLASS_POINTERPOS;
    events[0].ie_Code = IECODE_NOBUTTON;
    events[0].ie_X = x;
    events[0].ie_Y = y;

    events[1].ie_Class = IECLASS_RAWMOUSE;
    events[1].ie_Code = IECODE_LBUTTON;

    events[2].ie_Class = IECLASS_RAWMOUSE;
    events[2].ie_Code = IECODE_UP_PREFIX | IECODE_LBUTTON;

    for (index = 0; index < sizeof(events) / sizeof(events[0]); ++index) {
        input_request->io_Command = IND_WRITEEVENT;
        input_request->io_Data = (APTR)&events[index];
        input_request->io_Length = sizeof(struct InputEvent);
        if (DoIO((struct IORequest *)input_request) != 0) result = 20;
        Delay(3);
    }

    CloseDevice((struct IORequest *)input_request);
    DeleteIORequest((struct IORequest *)input_request);
    DeleteMsgPort(reply_port);
    return result;
}

static int activate_tiko_editor_for_shortcut(void)
{
    /* Make the editor pane active before sending its F5 shortcut. */
    return send_mouse_click(500, 300);
}

static int wait_for_tiko_editor_window(void)
{
    struct IntuitionBase *intuition_base;
    unsigned int attempt;
    int ready = 0;

    intuition_base = (struct IntuitionBase *)OpenLibrary(
        (CONST_STRPTR)"intuition.library", 39
    );
    if (intuition_base == NULL) return 0;
    IntuitionBase = intuition_base;
    amiga_last_window_title[0] = '\0';
    amiga_window_seen = 0;

    /* Startup on a 68020 can take longer than a fixed delay. Wait until
       Intuition reports the editor's window before delivering its shortcut. */
    for (attempt = 0; attempt < AMIGA_TIKO_WINDOW_WAIT_POLLS; ++attempt) {
        ULONG intuition_lock = LockIBase(0);
        struct Screen *screen = IntuitionBase->FirstScreen;
        unsigned int screen_count;

        for (screen_count = 0; screen != NULL &&
             screen_count < AMIGA_TIKO_MAX_SCREENS;
             ++screen_count, screen = screen->NextScreen) {
            struct Window *window = screen->FirstWindow;
            unsigned int window_count;

            for (window_count = 0; window != NULL &&
                 window_count < AMIGA_TIKO_MAX_WINDOWS;
                 ++window_count, window = window->NextWindow) {
                if (window->Title != NULL) {
                    size_t title_length = strlen((const char *)window->Title);
                    if (title_length >= sizeof(amiga_last_window_title))
                        title_length = sizeof(amiga_last_window_title) - 1;
                    memcpy(amiga_last_window_title, window->Title, title_length);
                    amiga_last_window_title[title_length] = '\0';
                    amiga_window_seen = 1;
                    if (strcmp((const char *)window->Title, "Tiko Editor") == 0) {
                        ready = 1;
                        break;
                    }
                }
            }
            if (ready) break;
        }
        UnlockIBase(intuition_lock);

        if (ready) break;
        Delay(AMIGA_TIKO_WINDOW_POLL_TICKS);
    }

    CloseLibrary((struct Library *)intuition_base);
    IntuitionBase = NULL;
    return ready;
}

static int wait_for_tiko_console_window(void)
{
    struct IntuitionBase *intuition_base;
    struct Screen *console_screen = NULL;
    struct Window *console_window = NULL;
    unsigned int attempt;
    int ready = 0;

    intuition_base = (struct IntuitionBase *)OpenLibrary(
        (CONST_STRPTR)"intuition.library", 39
    );
    if (intuition_base == NULL) return 0;
    IntuitionBase = intuition_base;

    for (attempt = 0; attempt < AMIGA_TIKO_CONSOLE_WAIT_POLLS; ++attempt) {
        ULONG intuition_lock = LockIBase(0);
        struct Screen *screen = IntuitionBase->FirstScreen;
        unsigned int screen_count;
        console_screen = NULL;
        console_window = NULL;

        for (screen_count = 0; screen != NULL &&
             screen_count < AMIGA_TIKO_MAX_SCREENS;
             ++screen_count, screen = screen->NextScreen) {
            struct Window *window = screen->FirstWindow;
            unsigned int window_count;

            for (window_count = 0; window != NULL &&
                 window_count < AMIGA_TIKO_MAX_WINDOWS;
                 ++window_count, window = window->NextWindow) {
                if (window->Title != NULL &&
                    strcmp((const char *)window->Title, "Tiko Console") == 0) {
                    console_screen = screen;
                    console_window = window;
                    ready = 1;
                    break;
                }
            }
            if (ready) break;
        }
        UnlockIBase(intuition_lock);

        if (ready) {
            /* The console can belong to Workbench while Tiko uses its own screen. */
            ScreenToFront(console_screen);
            WindowToFront(console_window);
            ActivateWindow(console_window);
            break;
        }
        Delay(AMIGA_TIKO_CONSOLE_POLL_TICKS);
    }

    CloseLibrary((struct Library *)intuition_base);
    IntuitionBase = NULL;
    return ready;
}

static int amiga_open_library_probe(void)
{
    struct IntuitionBase *intuition_base;
    struct GfxBase *graphics_base;
    struct Library *cybergraphics_base;

    intuition_base = (struct IntuitionBase *)OpenLibrary(
        (CONST_STRPTR)"intuition.library", 39
    );
    write_test_marker("Tiko:amiga-intuition-open.ok",
        intuition_base != NULL ? "opened\n" : "failed\n");

    graphics_base = (struct GfxBase *)OpenLibrary(
        (CONST_STRPTR)"graphics.library", 39
    );
    write_test_marker("Tiko:amiga-graphics-open.ok",
        graphics_base != NULL ? "opened\n" : "failed\n");

    cybergraphics_base = OpenLibrary(
        (CONST_STRPTR)"cybergraphics.library", 41
    );
    write_test_marker("Tiko:amiga-cybergraphics-open.ok",
        cybergraphics_base != NULL ? "opened\n" : "not installed\n");

    if (cybergraphics_base != NULL)
        CloseLibrary(cybergraphics_base);
    if (graphics_base != NULL)
        CloseLibrary((struct Library *)graphics_base);
    if (intuition_base != NULL)
        CloseLibrary((struct Library *)intuition_base);

    return intuition_base != NULL && graphics_base != NULL ? 0 : 20;
}

static int send_mouse_drag(void)
{
    struct MsgPort *reply_port;
    struct IOStdReq *input_request;
    struct InputEvent events[5] = { 0 };
    size_t index;
    int result = 0;

    reply_port = CreateMsgPort();
    if (reply_port == NULL) return 20;
    input_request = (struct IOStdReq *)CreateIORequest(
        reply_port, sizeof(struct IOStdReq)
    );
    if (input_request == NULL) {
        DeleteMsgPort(reply_port);
        return 20;
    }
    if (OpenDevice((CONST_STRPTR)"input.device", 0,
                   (struct IORequest *)input_request, 0) != 0) {
        DeleteIORequest((struct IORequest *)input_request);
        DeleteMsgPort(reply_port);
        return 20;
    }

    /* The test window leaves a visible size-gadget margin on the AGA screen. */
    events[0].ie_Class = IECLASS_POINTERPOS;
    events[0].ie_Code = IECODE_NOBUTTON;
    events[0].ie_X = 788;
    events[0].ie_Y = 590;

    events[1].ie_Class = IECLASS_RAWMOUSE;
    events[1].ie_Code = IECODE_LBUTTON;

    events[2].ie_Class = IECLASS_POINTERPOS;
    events[2].ie_Code = IECODE_NOBUTTON;
    events[2].ie_X = 755;
    events[2].ie_Y = 565;

    events[3].ie_Class = IECLASS_POINTERPOS;
    events[3].ie_Code = IECODE_NOBUTTON;
    events[3].ie_X = 700;
    events[3].ie_Y = 510;

    events[4].ie_Class = IECLASS_RAWMOUSE;
    events[4].ie_Code = IECODE_UP_PREFIX | IECODE_LBUTTON;

    for (index = 0; index < sizeof(events) / sizeof(events[0]); ++index) {
        input_request->io_Command = IND_WRITEEVENT;
        input_request->io_Data = (APTR)&events[index];
        input_request->io_Length = sizeof(struct InputEvent);
        if (DoIO((struct IORequest *)input_request) != 0) result = 20;
        Delay(3);
    }

    CloseDevice((struct IORequest *)input_request);
    DeleteIORequest((struct IORequest *)input_request);
    DeleteMsgPort(reply_port);
    return result;
}

int main(int argc, char **argv)
{
    const char *mode = "terminal";
    const char *marker_path;
    const char *program_path = "Tiko:Tiko";
    static const char compiler_path[] =
        "Tiko:toolchains/FreeBASIC/bin/fbc";
    static const char compiler_stock_path[] =
        "Tiko:toolchains/FreeBASIC-1.20.6/bin/fbc";
    static const char terminal_arguments[] = "terminal-f5.bas\n";
    static const char compiler_version_arguments[] = "-version\n";
    static const char compiler_object_arguments[] =
        "-v -Wc -v -prefix Tiko:toolchains/FreeBASIC "
        "-c -o Tiko:amiga-fbc-probe.o Tiko:terminal-f5.bas\n";
    static const char compiler_stock_link_arguments[] =
        "-v -Wc -v -prefix Tiko:toolchains/FreeBASIC-1.20.6 "
        "-x Tiko:amiga-fbc-stock-probe Tiko:terminal-f5.bas\n";
    static const char compiler_gfx_arguments[] =
        "-prefix Tiko:toolchains/FreeBASIC "
        "-x Tiko:gui-f5-manual Tiko:gui-f5.bas\n";
    static const char compiler_gfx_system_command[] =
        "Tiko:toolchains/FreeBASIC/bin/fbc "
        "-v -Wc -v -prefix Tiko:toolchains/FreeBASIC "
        "-x Tiko:gui-f5-manual Tiko:gui-f5.bas";
    static const char compiler_compile_command[] =
        "C:Execute Tiko:amiga-fbc-probe-startup";
    static const char compiler_object_command[] =
        "C:Execute Tiko:amiga-fbc-object-startup";
    static const char archive_build_command[] = "C:Execute Tiko:blibs";
    static const char gcc_compile_arguments[] =
        "-B GG:lib/gcc-lib/ -m68020 -msoft-float -fno-common "
        "-c -nostdlib -nostdinc -Wall "
        "-Werror-implicit-function-declaration -O0 "
        "-fno-strict-aliasing -fno-exceptions "
        "\"Tiko:3CD6C399.c\" -o "
        "\"Tiko:amiga-gcc-probe.o\" -v\n";
    static const char gcc_link_arguments[] =
        "-B GG:lib/gcc-lib/ -o \"Tiko:amiga-fbc-link-probe\" "
        "-Wl,--whole-archive -lfbsoftfloat -Wl,--no-whole-archive "
        "-L \"Tiko:toolchains/FreeBASIC/lib/freebasic/amiga-m68k\" "
        "-L \"Tiko:\" "
        "\"Tiko:toolchains/FreeBASIC/lib/freebasic/amiga-m68k/fbrt0.o\" "
        "\"Tiko:terminal-f5.fbc-42D3E318-3ED7F668.o\" "
        "-Wl,--start-group -lfb -lgcc -lamiga -lpthread -lm -lffi "
        "-m68020 -msoft-float -Wl,--end-group -v\n";
    static const char gcc_link_system_command[] =
        "GG:bin/gcc -B GG:lib/gcc-lib/ "
        "-o \"Tiko:amiga-fbc-link-probe\" "
        "-Wl,--whole-archive -lfbsoftfloat -Wl,--no-whole-archive "
        "-L \"Tiko:toolchains/FreeBASIC/lib/freebasic/amiga-m68k\" "
        "-L \"Tiko:\" "
        "\"Tiko:toolchains/FreeBASIC/lib/freebasic/amiga-m68k/fbrt0.o\" "
        "\"Tiko:terminal-f5.fbc-42D3E318-3ED7F668.o\" "
        "-Wl,--start-group -lfb -lgcc -lamiga -lpthread -lm -lffi "
        "-m68020 -msoft-float -Wl,--end-group -v";
    static const char gcc_system_command[] =
        "GG:bin/gcc -m68020 -msoft-float -fno-common "
        "-DFB_SFX_MT_ENABLED=1 -DDISABLE_X11 -DDISABLE_XPM "
        "-DDISABLE_OPENGL -DDISABLE_FBDEV -DDISABLE_NCURSES "
        "-DDISABLE_LANGINFO -DDISABLE_GPM -B GG:lib/gcc-lib/ "
        "-I Tiko:GG/include -I Tiko:GG/os-include "
        "-I Tiko:rtlib/include "
        "-I Tiko:toolchains/FreeBASIC/lib/freebasic/amiga-m68k/include "
        "-I Tiko:rtlib -c "
        "Tiko:rtlib/drivers/amiga/static/fbrt0.c "
        "-o Tiko:amiga-gcc-probe.o -v";
    static const char gcc_gfx_system_command[] =
        "GG:bin/gcc -B GG:lib/gcc-lib/ -m68020 -msoft-float "
        "-fno-common -nostdlib -nostdinc -O0 "
        "-fno-strict-aliasing -fno-exceptions -c "
        "Tiko:3CD6C399.c -o Tiko:amiga-gcc-probe.o -v";
    static const char assembler_system_command[] =
        "GG:bin/as -m68020 -o Tiko:amiga-gcc-probe.o "
        "Tiko:amiga-gcc-probe.s";
    static const char dos_async_probe_command[] =
        "NewShell "
        "\"CON:10/10/600/200/Tiko Console/CLOSE/AUTO\" "
        "FROM \"T:run-probe.script\"";
    static const char dos_async_execute_command[] =
        "C:Execute \"T:probe.script\"";
    static const char shell_probe_arguments[] = "\n";
    static const char resize_arguments[] = "\n";
    struct GfxBase *graphics_base;
    struct Process *tiko_process;
    BPTR child_input;
    BPTR child_output;
    BPTR child_error;
    const char *graphics_debug_setting;
    const char *shell_debug_setting;
    int attempt;
    int compiler_probe_only = 0;

    write_test_marker("Tiko:amiga-f5-parent-started", "started\n");
    if (argc > 2) {
        write_test_marker("Tiko:amiga-f5-arguments-invalid", "invalid\n");
        return 20;
    }
    if (argc == 2) {
        mode = argv[1];
        if (strcmp(mode, "terminal-host") == 0)
            mode = "terminal";
    }
    if (strcmp(mode, "library-open-probe") == 0)
        return amiga_open_library_probe();

    if (strcmp(mode, "terminal") == 0 ||
        strcmp(mode, "display") == 0) {
        marker_path = "Tiko:terminal-f5.ok";
        amiga_child_program = program_path;
        amiga_child_arguments = terminal_arguments;
    } else if (strcmp(mode, "toolbar-run") == 0) {
        marker_path = "Tiko:terminal-f5.ok";
        amiga_child_program = program_path;
        amiga_child_arguments = terminal_arguments;
    } else if (strcmp(mode, "key-f4-probe") == 0) {
        marker_path = "Tiko:amiga-f4-probe-complete";
        amiga_child_program = program_path;
        amiga_child_arguments = terminal_arguments;
    } else if (strcmp(mode, "screenmode-scroll") == 0) {
        marker_path = "Tiko:amiga-screenmode-scroll-sent";
        program_path = "SYS:Prefs/ScreenMode";
        amiga_child_program = program_path;
        amiga_child_arguments = "\n";
    } else if (strcmp(mode, "screenmode-down") == 0) {
        marker_path = "Tiko:amiga-screenmode-down-sent";
        amiga_child_program = "Tiko:bin/screen-info";
        amiga_child_arguments = "\n";
    } else if (strcmp(mode, "screenmode-launch") == 0) {
        marker_path = "Tiko:amiga-screenmode-launch-complete";
        amiga_child_program = "SYS:Prefs/ScreenMode";
        amiga_child_arguments = "\n";
    } else if (strcmp(mode, "gfxlib") == 0) {
        marker_path = "Tiko:gui-f5.ok";
        amiga_child_arguments = "gui-f5.bas\n";
    } else if (strcmp(mode, "resize") == 0) {
        marker_path = "Tiko:amiga-resize.ok";
        amiga_child_arguments = resize_arguments;
        program_path = "Tiko:resizable-smoke";
        amiga_child_program = program_path;
    } else if (strcmp(mode, "fbc-version") == 0) {
        marker_path = "Tiko:amiga-fbc-probe-complete";
        program_path = compiler_path;
        amiga_child_program = compiler_path;
        amiga_child_arguments = compiler_version_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-compile") == 0) {
        marker_path = "Tiko:amiga-fbc-probe-complete";
        amiga_child_system_command = compiler_compile_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-object") == 0) {
        marker_path = "Tiko:amiga-fbc-object-complete";
        amiga_child_system_command = compiler_object_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-object-direct") == 0) {
        marker_path = "Tiko:amiga-fbc-object-direct-complete";
        program_path = compiler_path;
        amiga_child_program = program_path;
        amiga_child_arguments = compiler_object_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-stock-link") == 0) {
        marker_path = "Tiko:amiga-fbc-stock-link-complete";
        program_path = compiler_path;
        amiga_child_program = program_path;
        amiga_child_arguments = compiler_stock_link_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-stock-full") == 0) {
        marker_path = "Tiko:amiga-fbc-stock-link-complete";
        program_path = compiler_stock_path;
        amiga_child_program = program_path;
        amiga_child_arguments = compiler_stock_link_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-gfx-compile") == 0) {
        marker_path = "Tiko:amiga-fbc-gfx-compile-complete";
        program_path = compiler_path;
        amiga_child_program = compiler_path;
        amiga_child_arguments = compiler_gfx_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "fbc-gfx-system") == 0) {
        marker_path = "Tiko:amiga-fbc-gfx-system-complete";
        amiga_child_system_command = compiler_gfx_system_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        amiga_child_capture_output_to_file = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-gfx-system") == 0) {
        marker_path = "Tiko:amiga-gcc-gfx-system-complete";
        amiga_child_system_command = gcc_gfx_system_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        amiga_child_capture_output_to_file = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gfx-run") == 0) {
        marker_path = "Tiko:amiga-gfx-run-complete";
        program_path = "Tiko:gui-f5-manual";
        amiga_child_program = program_path;
        amiga_child_arguments = "\n";
        compiler_probe_only = 1;
    } else if (strcmp(mode, "archive-build") == 0) {
        marker_path = "Tiko:amiga-archive-build-complete";
        amiga_child_system_command = archive_build_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-direct") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        program_path = "GG:bin/gcc";
        amiga_child_program = program_path;
        amiga_child_arguments = gcc_compile_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-link-direct") == 0) {
        marker_path = "Tiko:amiga-fbc-link-probe-complete";
        program_path = "GG:bin/gcc";
        amiga_child_program = program_path;
        amiga_child_arguments = gcc_link_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-link-system") == 0) {
        marker_path = "Tiko:amiga-fbc-link-probe-complete";
        amiga_child_system_command = gcc_link_system_command;
        amiga_child_run_system = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-system") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        amiga_child_system_command = gcc_system_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "shell-child") == 0) {
        marker_path = "Tiko:shell-exec-probe-complete";
        program_path = "Tiko:shell-gcc-probe";
        amiga_child_program = program_path;
        amiga_child_arguments = shell_probe_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "as-direct") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        amiga_child_system_command = assembler_system_command;
        amiga_child_run_system = 1;
        amiga_child_use_console = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "dos-async-probe") == 0) {
        marker_path = "Tiko:amiga-dos-async-probe-complete";
        amiga_child_system_command = dos_async_probe_command;
        amiga_child_run_system = 1;
        amiga_child_use_user_shell = 1;
        amiga_child_run_asynchronously = 1;
        amiga_child_use_nil_shell_handles = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "dos-async-execute-probe") == 0) {
        marker_path = "Tiko:amiga-dos-async-execute-probe-complete";
        amiga_child_system_command = dos_async_execute_command;
        amiga_child_run_system = 1;
        amiga_child_use_user_shell = 1;
        amiga_child_run_asynchronously = 1;
        amiga_child_use_nil_shell_handles = 1;
        compiler_probe_only = 1;
    } else {
        write_test_marker("Tiko:amiga-f5-mode-invalid", "invalid\n");
        return 20;
    }
    if (compiler_probe_only)
        amiga_child_stack_size = AMIGA_FBC_CHILD_STACK_SIZE;
    if (strcmp(mode, "gfxlib") == 0)
        amiga_child_program = program_path;

    /* The global variable is inherited by Tiko's asynchronous CLI process. */
    if (!SetVar((CONST_STRPTR)"TIKO_FBC", (CONST_STRPTR)compiler_path,
                sizeof(compiler_path) - 1,
                GVF_GLOBAL_ONLY)) {
        write_test_marker("Tiko:amiga-f5-compiler-env-failed", "failed\n");
        return 20;
    }
    if (!amiga_prepare_fbc_environment()) {
        write_test_marker("Tiko:amiga-f5-gcc-pack-setup-failed", "failed\n");
        return 20;
    }
    DeleteFile((CONST_STRPTR)marker_path);
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-child-created");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-child-entered");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-child-returned");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-child-load-failed");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-child-loaded");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-runcommand-entered");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-runcommand-returned");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-editor-window-ready");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-window-snapshot.log");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-console-window-ready");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-console-window-missing");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-graphical-no-console-window");
    DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-graphical-console-window-unexpected");
    if (strcmp(mode, "dos-async-execute-probe") == 0)
        DeleteFile((CONST_STRPTR)"SYS:T/probe.ok");
    if (strcmp(mode, "fbc-compile") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-probe");
    if (strcmp(mode, "fbc-object") == 0) {
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-probe.o");
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-object-started");
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-object-returned");
    }
    if (strcmp(mode, "fbc-object-direct") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-probe.o");
    if (strcmp(mode, "fbc-stock-link") == 0 ||
        strcmp(mode, "fbc-stock-full") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-stock-probe");
    if (strcmp(mode, "fbc-gfx-compile") == 0) {
        DeleteFile((CONST_STRPTR)"Tiko:gui-f5-manual");
        DeleteFile((CONST_STRPTR)"Tiko:gui-f5.ok");
    }
    if (strcmp(mode, "fbc-gfx-system") == 0) {
        DeleteFile((CONST_STRPTR)"Tiko:gui-f5-manual");
        DeleteFile((CONST_STRPTR)"Tiko:gui-f5.ok");
        DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-system-output.log");
    }
    if (strcmp(mode, "gcc-gfx-system") == 0) {
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
        DeleteFile((CONST_STRPTR)"Tiko:amiga-f5-system-output.log");
    }
    if (strcmp(mode, "gfx-run") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:gui-f5.ok");
    if (strcmp(mode, "archive-build") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-archive-build-complete");
    if (strcmp(mode, "gcc-direct") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
    if (strcmp(mode, "gcc-link-direct") == 0 ||
        strcmp(mode, "gcc-link-system") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-link-probe");
    if (strcmp(mode, "gcc-system") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
    if (strcmp(mode, "as-direct") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
    if (strcmp(mode, "shell-child") == 0) {
        DeleteFile((CONST_STRPTR)"Tiko:shell-exec-probe.o");
        DeleteFile((CONST_STRPTR)"Tiko:shell-exec-probe.result");
    }
    if (strcmp(mode, "fbc-compile") == 0 && !write_fbc_compile_script()) {
        write_test_marker("Tiko:amiga-fbc-script-failed", "failed\n");
        return 20;
    }
    if (strcmp(mode, "fbc-object") == 0 && !write_fbc_object_script()) {
        write_test_marker("Tiko:amiga-fbc-script-failed", "failed\n");
        return 20;
    }

    /* The GUI probe needs startup traces to separate screen from window setup. */
    graphics_debug_setting = strcmp(mode, "gfxlib") == 0 ? "1" : "0";
    SetVar((CONST_STRPTR)"FB_GFX_AMIGA_DEBUG",
        (CONST_STRPTR)graphics_debug_setting, 1,
        GVF_GLOBAL_ONLY);
    shell_debug_setting = strcmp(mode, "gfxlib") == 0 ? "1" : "0";
    SetVar((CONST_STRPTR)"FB_AMIGA_SHELL_DEBUG",
        (CONST_STRPTR)shell_debug_setting, 1,
        GVF_GLOBAL_ONLY);

    /* ROM-only test volumes skip SetPatch, which normally enables AGA modes. */
    graphics_base = (struct GfxBase *)OpenLibrary(
        (CONST_STRPTR)"graphics.library", 39
    );
    if (graphics_base == NULL) return 20;
    GfxBase = graphics_base;
    SetChipRev(SETCHIPREV_BEST);
    CloseLibrary((struct Library *)graphics_base);
    GfxBase = NULL;
    write_test_marker("Tiko:amiga-f5-chip-enabled", "enabled\n");

    child_input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
    child_output = Open((CONST_STRPTR)"Tiko:amiga-f5-child-output.log", MODE_NEWFILE);
    child_error = Open((CONST_STRPTR)"Tiko:amiga-f5-child-error.log", MODE_NEWFILE);
    if (child_input == 0 || child_output == 0 || child_error == 0) {
        if (child_input != 0) Close(child_input);
        if (child_output != 0) Close(child_output);
        if (child_error != 0) Close(child_error);
        return 20;
    }

    tiko_process = CreateNewProcTags(
        NP_Entry, (ULONG)amiga_run_child_program,
        NP_Cli, DOSTRUE,
        NP_StackSize, amiga_child_stack_size,
        NP_Input, (ULONG)child_input,
        NP_Output, (ULONG)child_output,
        NP_Error, (ULONG)child_error,
        NP_CloseInput, DOSTRUE,
        NP_CloseOutput, DOSTRUE,
        NP_CloseError, DOSTRUE,
        NP_Name, (ULONG)(compiler_probe_only ? "FBC native probe" :
                         "Tiko F5 test"),
        TAG_DONE
    );
    if (tiko_process == NULL) {
        Close(child_input);
        Close(child_output);
        Close(child_error);
        return 20;
    }
    write_test_marker("Tiko:amiga-f5-child-created", "created\n");

    if (compiler_probe_only) {
        if (strcmp(mode, "gfx-run") == 0) {
            if (wait_for_tiko_console_window())
                write_test_marker(
                    "Tiko:amiga-f5-graphical-console-window-unexpected",
                    "unexpected\n"
                );
            else
                write_test_marker("Tiko:amiga-f5-graphical-no-console-window",
                                  "no console window\n");
        }
        /* This probe separates native compiler startup from Tiko's Shell path. */
        for (attempt = 0; attempt < AMIGA_F5_TIMEOUT_POLLS; ++attempt) {
            BPTR marker = Lock((CONST_STRPTR)"Tiko:amiga-f5-child-returned",
                               SHARED_LOCK);
            if (marker != 0) {
                UnLock(marker);
                if (!amiga_child_returned_successfully()) {
                    write_test_marker(marker_path, "failed\n");
                    return 20;
                }
                if (strcmp(mode, "fbc-compile") == 0) {
                    BPTR executable = Lock((CONST_STRPTR)"Tiko:amiga-fbc-probe",
                                           SHARED_LOCK);
                    if (executable == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(executable);
                }
                if (strcmp(mode, "fbc-object") == 0 ||
                    strcmp(mode, "fbc-object-direct") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-fbc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                if (strcmp(mode, "fbc-stock-link") == 0 ||
                    strcmp(mode, "fbc-stock-full") == 0) {
                    BPTR executable = Lock(
                        (CONST_STRPTR)"Tiko:amiga-fbc-stock-probe",
                        SHARED_LOCK
                    );
                    if (executable == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(executable);
                }
                if (strcmp(mode, "fbc-gfx-compile") == 0) {
                    BPTR executable = Lock((CONST_STRPTR)"Tiko:gui-f5-manual",
                                           SHARED_LOCK);
                    if (executable == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(executable);
                }
                if (strcmp(mode, "fbc-gfx-system") == 0) {
                    BPTR executable = Lock((CONST_STRPTR)"Tiko:gui-f5-manual",
                                           SHARED_LOCK);
                    if (executable == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(executable);
                }
                if (strcmp(mode, "gcc-gfx-system") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-gcc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                if (strcmp(mode, "gfx-run") == 0) {
                    BPTR result = Lock((CONST_STRPTR)"Tiko:gui-f5.ok",
                                       SHARED_LOCK);
                    if (result == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(result);
                }
                if (strcmp(mode, "gcc-direct") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-gcc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                if (strcmp(mode, "gcc-link-direct") == 0 ||
                    strcmp(mode, "gcc-link-system") == 0) {
                    BPTR executable = Lock(
                        (CONST_STRPTR)"Tiko:amiga-fbc-link-probe",
                        SHARED_LOCK
                    );
                    if (executable == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(executable);
                }
                if (strcmp(mode, "gcc-system") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-gcc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                if (strcmp(mode, "as-direct") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-gcc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                if (strcmp(mode, "shell-child") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:shell-exec-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
                }
                write_test_marker(marker_path, "completed\n");
                return 0;
            }
            Delay(AMIGA_F5_POLL_TICKS);
        }
        return 20;
    }

    /* A visible Tiko window confirms that native display setup completed. */
    if (strcmp(mode, "screenmode-scroll") != 0 &&
        strcmp(mode, "screenmode-down") != 0 &&
        strcmp(mode, "screenmode-launch") != 0 &&
        !wait_for_tiko_editor_window()) {
        write_intuition_window_snapshot();
        write_test_marker("Tiko:amiga-f5-editor-window-timeout", "timeout\n");
        return 20;
    }
    write_test_marker("Tiko:amiga-f5-editor-window-ready", "ready\n");

    /* Finish the editor's initial layout before sending a shortcut. */
    Delay(AMIGA_F5_WAIT_TICKS);
    if (strcmp(mode, "display") == 0) {
        for (;;) Delay(100);
    }
    if (strcmp(mode, "resize") == 0) {
        if (send_mouse_drag() != 0) return 20;
        for (attempt = 0; attempt < AMIGA_F5_TIMEOUT_POLLS; ++attempt) {
            BPTR marker = Lock((CONST_STRPTR)marker_path, SHARED_LOCK);
            if (marker != 0) {
                UnLock(marker);
                write_test_marker("Tiko:amiga-resize-helper.ok", "resized\n");
                for (;;) Delay(100);
            }
            Delay(AMIGA_F5_POLL_TICKS);
        }
        return 20;
    }
    if (strcmp(mode, "key-f4-probe") == 0) {
        if (activate_tiko_editor_for_shortcut() != 0 ||
            send_raw_key(AMIGA_RAWKEY_F4) != 0) return 20;
        write_test_marker("Tiko:amiga-f4-probe-sent", "sent\n");
        return 0;
    }
    if (strcmp(mode, "screenmode-scroll") == 0) {
        /* Use the visible Workbench screen to reach ScreenMode's mode list. */
        if (send_mouse_click(300, 113) != 0) return 20;
        write_test_marker("Tiko:amiga-screenmode-scroll-sent", "sent\n");
        return 0;
    }
    if (strcmp(mode, "screenmode-down") == 0) {
        if (send_raw_key(AMIGA_RAWKEY_DOWN) != 0) return 20;
        write_test_marker("Tiko:amiga-screenmode-down-sent", "sent\n");
        return 0;
    }
    if (strcmp(mode, "screenmode-launch") == 0) {
        write_test_marker("Tiko:amiga-screenmode-launch-complete", "started\n");
        return 0;
    }
    if (strcmp(mode, "toolbar-run") == 0) {
        /* The Workbench screen in this test volume is 800x600. */
        if (send_mouse_click(242, 78) != 0) return 20;
        write_test_marker("Tiko:amiga-f5-toolbar-clicked", "clicked\n");
    } else {
        if (activate_tiko_editor_for_shortcut() != 0 || send_f5() != 0)
            return 20;
        write_test_marker("Tiko:amiga-f5-key-sent", "sent\n");
    }

    /* A marker written by the sample proves that compilation and execution
       both completed. A missing marker bounds the test to five minutes. */
    for (attempt = 0; attempt < AMIGA_F5_TIMEOUT_POLLS; ++attempt) {
        BPTR marker = Lock((CONST_STRPTR)marker_path, SHARED_LOCK);
        if (marker != 0) {
            UnLock(marker);
            /* F5 starts compilation asynchronously, so inspect console
               windows only after the sample has had time to launch. */
            if (strcmp(mode, "terminal") == 0 ||
                strcmp(mode, "toolbar-run") == 0) {
                if (wait_for_tiko_console_window()) {
                    write_test_marker(
                        "Tiko:amiga-f5-console-window-ready", "ready\n");
                    write_test_marker(
                        "Tiko:amiga-f5-console-window-front", "front\n");
                } else {
                    write_test_marker(
                        "Tiko:amiga-f5-console-window-missing", "missing\n");
                    return 20;
                }
            } else if (strcmp(mode, "gfxlib") == 0) {
                if (wait_for_tiko_console_window()) {
                    write_test_marker(
                        "Tiko:amiga-f5-graphical-console-window-unexpected",
                        "unexpected\n");
                    return 20;
                }
                write_test_marker(
                    "Tiko:amiga-f5-graphical-no-console-window",
                    "no console window\n");
            }
            for (;;) Delay(100);
        }
        Delay(AMIGA_F5_POLL_TICKS);
    }

    return 20;
}

/* end of amiga-send-f5.c */
