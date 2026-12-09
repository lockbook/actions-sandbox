#!/usr/bin/env python3
"""deny-unix.py <none|socket|all> cmd...: run cmd with AF_UNIX socket() (and, for all, socketpair()) answering EPERM."""
import errno
import os
import socket
import sys

mode = sys.argv[1]
if mode != "none":
    import seccomp

    f = seccomp.SyscallFilter(seccomp.ALLOW)
    f.add_rule(seccomp.ERRNO(errno.EPERM), "socket", seccomp.Arg(0, seccomp.EQ, socket.AF_UNIX))
    if mode == "all":
        f.add_rule(seccomp.ERRNO(errno.EPERM), "socketpair", seccomp.Arg(0, seccomp.EQ, socket.AF_UNIX))
    f.load()
os.execvp(sys.argv[2], sys.argv[2:])
