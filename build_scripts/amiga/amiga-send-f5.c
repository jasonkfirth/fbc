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
        - launch Tiko and wait for its success marker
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
#include <exec/io.h>
#include <exec/ports.h>
#include <proto/dos.h>
#include <proto/exec.h>
#include <string.h>

/* Raw Amiga keyboard code 0x54 is F5, after F1-F4 at 0x50-0x53. */
#define AMIGA_RAWKEY_F5 0x54
#define AMIGA_F5_WAIT_TICKS 250
#define AMIGA_F5_TIMEOUT_POLLS 150
#define AMIGA_F5_POLL_TICKS 100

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

    if (OpenDevice("input.device", 0, (struct IORequest *)input_request, 0) != 0) {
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

int main(int argc, char **argv)
{
    const char *marker_path;
    const char *command;
    static const char compiler_path[] =
        "Tiko:toolchains/FreeBASIC/bin/fbc";
    int attempt;

    if (argc != 2) return 20;
    if (strcmp(argv[1], "terminal") == 0) {
        marker_path = "Tiko:terminal-f5.ok";
        command = "Tiko:Tiko Tiko:terminal-f5.bas";
    } else if (strcmp(argv[1], "gfxlib") == 0) {
        marker_path = "Tiko:gfxlib-f5.ok";
        command = "Tiko:Tiko Tiko:gfxlib-f5.bas";
    } else {
        return 20;
    }

    /* The global variable is inherited by Tiko's asynchronous CLI process. */
    if (!SetVar("TIKO_FBC", compiler_path, sizeof(compiler_path) - 1,
                GVF_GLOBAL_ONLY)) return 20;
    DeleteFile(marker_path);

    if (SystemTags(command, SYS_Asynch, DOSTRUE, TAG_DONE) == 0) return 20;

    /* Let the editor open the source window before it receives F5. */
    Delay(AMIGA_F5_WAIT_TICKS);
    if (send_f5() != 0) return 20;

    /* A marker written by the sample proves that compilation and execution
       both completed. A missing marker bounds the test to five minutes. */
    for (attempt = 0; attempt < AMIGA_F5_TIMEOUT_POLLS; ++attempt) {
        BPTR marker = Lock(marker_path, SHARED_LOCK);
        if (marker != 0) {
            UnLock(marker);
            return 0;
        }
        Delay(AMIGA_F5_POLL_TICKS);
    }

    return 20;
}

/* end of amiga-send-f5.c */
