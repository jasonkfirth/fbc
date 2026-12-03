/*
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-send-f5.c

    Purpose:

        Launch a Tiko F5 smoke source and send F5 during a headless FS-UAE
        test.

    Responsibilities:

        - select one of the packaged smoke sources
        - expose the packaged FreeBASIC compiler path to the child process
        - start Tiko in a CLI process with the package's supported stack size
        - wait for its success marker when an F5 build is requested
        - open input.device and build a RAWKEY InputEvent
        - send the F5 down and up events through IND_WRITEEVENT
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
#include <proto/dos.h>
#include <proto/exec.h>
#include <proto/graphics.h>
#include <stddef.h>
#include <string.h>

/* Raw Amiga keyboard code 0x54 is F5, after F1-F4 at 0x50-0x53. */
#define AMIGA_RAWKEY_F5 0x54
#define AMIGA_F5_WAIT_TICKS 6000         /* Two minutes at 50 DOS ticks per second. */
#define AMIGA_F5_TIMEOUT_POLLS 150       /* 150 polls x 100 ticks gives five minutes. */
#define AMIGA_F5_POLL_TICKS 100          /* Poll the sample marker every two seconds. */
#define AMIGA_TIKO_CHILD_STACK_SIZE 1048576UL /* 1 MiB for the IDE child process. */
#define AMIGA_FBC_CHILD_STACK_SIZE 8388608UL  /* 8 MiB for compiler and GCC. */

struct GfxBase *GfxBase;
static const char *amiga_child_program;
static const char *amiga_child_arguments;
static const char *amiga_child_system_command;
static int amiga_child_run_system;
static ULONG amiga_child_stack_size = AMIGA_TIKO_CHILD_STACK_SIZE;

static void write_test_marker(const char *path, const char *value)
{
    BPTR output = Open((CONST_STRPTR)path, MODE_NEWFILE);
    if (output == 0) return;
    Write(output, (APTR)value, (LONG)strlen(value));
    Close(output);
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
    BPTR hunk_converter;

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

static int amiga_add_gcc_bin_to_cli_path(void)
{
    BPTR input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
    LONG result;

    if (input == 0) return 0;
    /* The Shell path is inherited by GCC's nested assembler process. */
    result = Execute((CONST_STRPTR)"Path GG:bin ADD", 0, input);
    Close(input);
    return result != 0;
}

static LONG amiga_run_child_program(void)
{
    struct CommandLineInterface *cli = Cli();
    struct TagItem system_tags[] = {
        { SYS_Input, 0 },
        { SYS_Output, 0 },
        { SYS_Asynch, FALSE },
        { TAG_DONE, 0 }
    };
    BPTR previous_module = 0;
    BPTR segment;
    BPTR program_directory;
    BPTR previous_program_directory;
    char previous_name[128];
    LONG result;

    write_test_marker("Tiko:amiga-f5-child-entered", "entered\n");
    if (!amiga_set_fbc_environment_variables())
        return 20;
    /* Path is CLI-local, so add GG:bin in the process that invokes GCC. */
    if (!amiga_add_gcc_bin_to_cli_path()) {
        write_test_marker("Tiko:amiga-f5-gcc-path-failed", "failed\n");
        return 20;
    }
    if (amiga_child_run_system) {
        system_tags[0].ti_Data = (ULONG)Input();
        system_tags[1].ti_Data = (ULONG)Output();
        result = SystemTagList((CONST_STRPTR)amiga_child_system_command,
                               system_tags);
        write_test_marker("Tiko:amiga-f5-child-returned",
            result == 0 ? "rc=0\n" : "rc=nonzero\n");
        return result;
    }
    segment = LoadSeg((CONST_STRPTR)amiga_child_program);
    if (segment == 0) {
        write_test_marker("Tiko:amiga-f5-child-load-failed", "load failed\n");
        return 20;
    }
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

    result = RunCommand(segment, amiga_child_stack_size,
        (CONST_STRPTR)amiga_child_arguments,
        (LONG)strlen(amiga_child_arguments));
    write_test_marker("Tiko:amiga-f5-child-returned",
        result == 0 ? "rc=0\n" : "rc=nonzero\n");

    SetProgramName((CONST_STRPTR)previous_name);
    program_directory = SetProgramDir(previous_program_directory);
    if (program_directory != 0) UnLock(program_directory);
    if (cli != NULL) cli->cli_Module = previous_module;
    UnLoadSeg(segment);
    return result;
}

static int send_f5(void)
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
    event.ie_Code = AMIGA_RAWKEY_F5;
    input_request->io_Command = IND_WRITEEVENT;
    input_request->io_Data = (APTR)&event;
    input_request->io_Length = sizeof(struct InputEvent);
    if (DoIO((struct IORequest *)input_request) != 0) result = 20;

    Delay(2);

    event.ie_Code = IECODE_UP_PREFIX | AMIGA_RAWKEY_F5;
    input_request->io_Command = IND_WRITEEVENT;
    input_request->io_Data = (APTR)&event;
    input_request->io_Length = sizeof(struct InputEvent);
    if (DoIO((struct IORequest *)input_request) != 0) result = 20;

    CloseDevice((struct IORequest *)input_request);
    DeleteIORequest((struct IORequest *)input_request);
    DeleteMsgPort(reply_port);
    return result;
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
        "Tiko:toolchains/FreeBASIC-1.20.6/bin/fbc";
    static const char terminal_arguments[] = "terminal-f5.bas\n";
    static const char compiler_version_arguments[] = "-version\n";
    static const char compiler_compile_arguments[] =
		"-v -Wc -v -prefix Tiko:toolchains/FreeBASIC-1.20.6 -x "
        "Tiko:amiga-fbc-probe Tiko:terminal-f5.bas\n";
    static const char gcc_compile_arguments[] =
        "-B GG:lib/gcc-lib/ -m68020 -msoft-float -fno-common "
        "-c -nostdlib -nostdinc -Wall "
        "-Werror-implicit-function-declaration -O0 "
        "-fno-strict-aliasing -fno-exceptions "
        "\"Tiko:amiga-gcc-probe.c\" -o "
        "\"Tiko:amiga-gcc-probe.o\" -v\n";
    static const char gcc_system_command[] =
        "\"GG:bin/gcc\" \"-m68020\" \"-msoft-float\" \"-fno-common\" "
        "\"-B\" \"GG:lib/gcc-lib/\" \"-c\" \"-nostdlib\" "
        "\"-nostdinc\" \"-Wall\" \"-Werror-implicit-function-declaration\" "
        "\"-O0\" \"-fno-strict-aliasing\" \"-fno-exceptions\" "
        "\"Tiko:amiga-gcc-probe.c\" \"-o\" "
        "\"Tiko:amiga-gcc-probe.o\" \"-v\"";
    static const char assembler_arguments[] =
        "-o Tiko:amiga-gcc-probe.o "
        "Tiko:amiga-gcc-probe.s\n";
    static const char resize_arguments[] = "\n";
    struct GfxBase *graphics_base;
    struct Process *tiko_process;
    BPTR tiko_directory;
    BPTR child_input;
    BPTR child_output;
    BPTR child_error;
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

    if (strcmp(mode, "terminal") == 0 ||
        strcmp(mode, "display") == 0) {
        marker_path = "Tiko:terminal-f5.ok";
        amiga_child_program = program_path;
        amiga_child_arguments = terminal_arguments;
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
        program_path = compiler_path;
        amiga_child_program = compiler_path;
        amiga_child_arguments = compiler_compile_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-direct") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        program_path = "GG:bin/gcc";
        amiga_child_program = program_path;
        amiga_child_arguments = gcc_compile_arguments;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "gcc-system") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        amiga_child_system_command = gcc_system_command;
        amiga_child_run_system = 1;
        compiler_probe_only = 1;
    } else if (strcmp(mode, "as-direct") == 0) {
        marker_path = "Tiko:amiga-gcc-probe-complete";
        program_path = "GG:bin/as";
        amiga_child_program = program_path;
        amiga_child_arguments = assembler_arguments;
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
    if (strcmp(mode, "fbc-compile") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-fbc-probe");
    if (strcmp(mode, "gcc-direct") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
    if (strcmp(mode, "gcc-system") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");
    if (strcmp(mode, "as-direct") == 0)
        DeleteFile((CONST_STRPTR)"Tiko:amiga-gcc-probe.o");

    SetVar((CONST_STRPTR)"FB_GFX_AMIGA_DEBUG", (CONST_STRPTR)"1", 1,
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

    tiko_directory = Lock((CONST_STRPTR)"Tiko:", SHARED_LOCK);
    if (tiko_directory == 0) return 20;
    child_input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
    child_output = Open((CONST_STRPTR)"Tiko:amiga-f5-child-output.log", MODE_NEWFILE);
    child_error = Open((CONST_STRPTR)"Tiko:amiga-f5-child-error.log", MODE_NEWFILE);
    if (child_input == 0 || child_output == 0 || child_error == 0) {
        if (child_input != 0) Close(child_input);
        if (child_output != 0) Close(child_output);
        if (child_error != 0) Close(child_error);
        UnLock(tiko_directory);
        return 20;
    }

    tiko_process = CreateNewProcTags(
        NP_Entry, (ULONG)amiga_run_child_program,
        NP_Cli, DOSTRUE,
        NP_StackSize, amiga_child_stack_size,
        NP_CurrentDir, (ULONG)tiko_directory,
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
    UnLock(tiko_directory);
    if (tiko_process == NULL) {
        Close(child_input);
        Close(child_output);
        Close(child_error);
        return 20;
    }
    write_test_marker("Tiko:amiga-f5-child-created", "created\n");

    if (compiler_probe_only) {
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
                if (strcmp(mode, "gcc-direct") == 0) {
                    BPTR object = Lock((CONST_STRPTR)"Tiko:amiga-gcc-probe.o",
                                       SHARED_LOCK);
                    if (object == 0) {
                        write_test_marker(marker_path, "failed\n");
                        return 20;
                    }
                    UnLock(object);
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
                write_test_marker(marker_path, "completed\n");
                return 0;
            }
            Delay(AMIGA_F5_POLL_TICKS);
        }
        return 20;
    }

    /* Let the editor open the source window before it receives F5. */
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
    if (send_f5() != 0) return 20;
    write_test_marker("Tiko:amiga-f5-key-sent", "sent\n");

    /* A marker written by the sample proves that compilation and execution
       both completed. A missing marker bounds the test to five minutes. */
    for (attempt = 0; attempt < AMIGA_F5_TIMEOUT_POLLS; ++attempt) {
        BPTR marker = Lock((CONST_STRPTR)marker_path, SHARED_LOCK);
        if (marker != 0) {
            UnLock(marker);
            for (;;) Delay(100);
        }
        Delay(AMIGA_F5_POLL_TICKS);
    }

    return 20;
}

/* end of amiga-send-f5.c */
