/* Fake "Claude Code" binaries for the gate / pin / launcher tests (tests/README.md, "Fixtures").
 *
 * Built on the host by tests/lib/host.sh (fakes_build) as plain glibc dynamic ELFs, one per mode and version:
 *   cc -O1 -DMODE=<n> -DVER='"<version>"' -o <name> fake.c
 * Inside Termux the adopt step rewrites their PT_INTERP to Termux's glibc loader, like the real binary.
 *
 * MODE 1: segfault always.
 * MODE 2: --version ok, `rg` ok, everything else (--init-only, ...) segfaults.
 * MODE 3: --version ok, argv0=rg dies with SIGSYS (blocked system call).
 * MODE 4: all fine ("good"): --version prints VER, rg prints a ripgrep line, --init-only exits 3 (a normal non-zero
 *         exit is not a failure), --env prints the environment, --exec PATH ARGS execve()s, --sleep N sleeps.
 * MODE 5: --version prints a wrong version (9.9.9).
 * MODE 6: sleeps forever (gate timeout).
 * MODE 7: like MODE 4, but segfaults whenever BUN_OPTIONS is set (gate step d: the Bun.spawnSync preload).
 * MODE 8: --version kills itself with SIGKILL (status 137 long before the timeout: "killed by the system").
 *
 * Every mode: if CCT_FAKE_LOG names a file, each invocation appends "VER|cwd|arg1|arg2..." to it first. The
 * start-up check runs under `env -i`, so only starts with the caller's environment are logged.
 * The good modes: if CCT_FAKE_INSTALL_SLEEP is set, `install [...]` sleeps that many seconds before it answers (a
 * `claude install` that hangs on a bad network; the installer runs it with the caller's environment).
 */
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifndef VER
#define VER "2.1.999"
#endif
#ifndef MODE
#define MODE 4
#endif
extern char **environ;

static int good(int argc, char **argv, const char *a0, int isver) {
  if (!strcmp(a0, "rg")) { puts("ripgrep 0.0.0 (fake)"); return 0; }
  if (isver) { puts(VER " (Claude Code)"); return 0; }
  if (argc > 1 && !strcmp(argv[1], "--init-only")) return 3;
  if (argc > 1 && !strcmp(argv[1], "--env")) {
    for (char **e = environ; *e; e++) puts(*e);
    printf("ARGV0=%s\n", argv[0]);
    return 0;
  }
  if (argc > 2 && !strcmp(argv[1], "--exec")) { execve(argv[2], argv + 2, environ); perror("execve"); return 126; }
  if (argc > 2 && !strcmp(argv[1], "--sleep")) { sleep((unsigned)atoi(argv[2])); return 0; }
  if (argc > 1 && !strcmp(argv[1], "install") && getenv("CCT_FAKE_INSTALL_SLEEP"))
    sleep((unsigned)atoi(getenv("CCT_FAKE_INSTALL_SLEEP")));
  printf("fake claude %s args:", VER);
  for (int i = 1; i < argc; i++) printf(" %s", argv[i]);
  puts("");
  return 0;
}

static void log_call(int argc, char **argv) {
  const char *f = getenv("CCT_FAKE_LOG");
  char cwd[4096];
  FILE *o;
  if (!f || !*f || !(o = fopen(f, "a"))) return;
  if (!getcwd(cwd, sizeof cwd)) strcpy(cwd, "?");
  fprintf(o, "%s|%s", VER, cwd);
  for (int i = 1; i < argc; i++) fprintf(o, "|%s", argv[i]);
  fputc('\n', o);
  fclose(o);
}

int main(int argc, char **argv) {
  const char *a0 = strrchr(argv[0], '/');
  a0 = a0 ? a0 + 1 : argv[0];
  log_call(argc, argv);
  int isver = argc > 1 && !strcmp(argv[1], "--version") && strcmp(a0, "rg");
  (void)isver;
#if MODE == 1
  raise(SIGSEGV);
#elif MODE == 2
  if (isver) { puts(VER " (Claude Code)"); return 0; }
  if (!strcmp(a0, "rg")) { puts("ripgrep 0.0.0 (fake)"); return 0; }
  raise(SIGSEGV);
#elif MODE == 3
  if (!strcmp(a0, "rg")) raise(SIGSYS);
  if (isver) { puts(VER " (Claude Code)"); return 0; }
  return 0;
#elif MODE == 4
  return good(argc, argv, a0, isver);
#elif MODE == 5
  if (isver) { puts("9.9.9 (Claude Code)"); return 0; }
  return 0;
#elif MODE == 6
  for (;;) sleep(1000);
#elif MODE == 7
  if (getenv("BUN_OPTIONS")) raise(SIGSEGV);
  return good(argc, argv, a0, isver);
#elif MODE == 8
  if (isver) raise(SIGKILL);
  return good(argc, argv, a0, isver);
#endif
  return 0;
}
