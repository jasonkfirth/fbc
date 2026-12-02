/*
 * Project: FreeBASIC iOS Simulator qualification
 * File: simulator-run.c
 * Purpose: Launch test executables with their fixture directory as cwd.
 * Responsibilities: Set the cwd inside the Simulator process and exec the test.
 * App lifecycle and physical iOS device deployment are separate.
 */

#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc < 3) {
        fputs("Usage: simulator-run WORK_DIRECTORY EXECUTABLE [ARGS...]\n", stderr);
        return 2;
    }
    if (chdir(argv[1]) != 0) {
        perror("simulator-run chdir");
        return 2;
    }
    execv(argv[2], &argv[2]);
    perror("simulator-run execv");
    return 2;
}

/* end of simulator-run.c */
