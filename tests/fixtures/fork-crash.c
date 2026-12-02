#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif

/* LD_PRELOAD fault injection for tests/gate-producer-signal.sh: the
   FC_TARGET-th fork, counted across the process tree in the file FC_COUNTER,
   gives a child that dies by SIGSEGV before it runs anything, the way a
   forked dash child has been seen to die on macOS. FC_TRACE names a file
   that gets a line for each fork (index, parent, child) and for each program
   a forked child runs, for mapping an index to the code that forked. */
static long next_index(void) {
  const char *ctr = getenv("FC_COUNTER");
  if (!ctr) return -1;
  int fd = open(ctr, O_WRONLY | O_APPEND | O_CREAT, 0600);
  if (fd < 0) return -1;
  long idx = -1;
  /* The offset this descriptor reached after its own append, not the file
     size, which another process may have grown since. */
  if (write(fd, "x", 1) == 1) {
    off_t end = lseek(fd, 0, SEEK_CUR);
    if (end > 0) idx = (long)end;
  }
  close(fd);
  return idx;
}

static pid_t do_fork(void) {
  static pid_t (*real_fork)(void);
  if (!real_fork) real_fork = (pid_t (*)(void))dlsym(RTLD_NEXT, "fork");
  long idx = next_index();
  const char *t = getenv("FC_TARGET");
  long target = t ? atol(t) : 0;
  pid_t p = real_fork();
  if (p == 0 && idx > 0 && idx == target) {
#ifdef __linux__
    /* No core dump: a crash handler the kernel pipes dumps to (apport,
       systemd-coredump) would otherwise run for every injected crash. */
    prctl(PR_SET_DUMPABLE, 0);
#endif
    signal(SIGSEGV, SIG_DFL);
    raise(SIGSEGV);
    _exit(139);
  }
  const char *tf = getenv("FC_TRACE");
  if (p > 0 && tf && *tf == '/') {
    int fd = open(tf, O_WRONLY | O_APPEND | O_CREAT, 0600);
    if (fd >= 0) { dprintf(fd, "#FC %ld parent=%d child=%d\n", idx, (int)getpid(), (int)p); close(fd); }
  }
  return p;
}

pid_t fork(void) { return do_fork(); }
pid_t vfork(void) { return do_fork(); }

__attribute__((constructor)) static void fc_exec_note(void) {
  const char *tf = getenv("FC_TRACE");
  if (!tf || *tf != '/') return;
  char buf[600];
  int n = 0;
  int c = open("/proc/self/cmdline", O_RDONLY);
  if (c >= 0) { n = (int)read(c, buf, sizeof buf - 1); close(c); }
  if (n < 0) n = 0;
  for (int i = 0; i < n; i++) if (buf[i] == 0 || buf[i] == '\n') buf[i] = ' ';
  buf[n] = 0;
  int fd = open(tf, O_WRONLY | O_APPEND | O_CREAT, 0600);
  if (fd >= 0) { dprintf(fd, "#EX pid=%d ppid=%d %.300s\n", (int)getpid(), (int)getppid(), buf); close(fd); }
}
