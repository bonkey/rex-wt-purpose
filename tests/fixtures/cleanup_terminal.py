import errno
import os
import pty
import sys
import termios

pid, fd = pty.fork()
if pid == 0:
    os.environ["REX_BLOCK"] = os.environ["CLEANUP_BLOCK"]
    os.execvp(sys.argv[1], sys.argv[1:])

flags = termios.tcgetattr(fd)
flags[3] &= ~termios.ECHO
termios.tcsetattr(fd, termios.TCSANOW, flags)
answer = os.environ.get("ANSWER", "yes")
seen = b""
acknowledged = False
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError as error:
        if error.errno != errno.EIO:
            raise
        break
    if not chunk:
        break
    sys.stdout.buffer.write(chunk)
    seen += chunk
    if answer is not None and b"[Y/n] " in seen:
        if answer == "change":
            with open(os.path.join(os.environ["CHECKOUT_UNDER_TEST"], "tracked"), "a") as file:
                file.write("changed while waiting\n")
        os.write(fd, {"eof": b"\x04", "default": b"\n", "change": b"\n"}.get(answer, answer.encode() + b"\n"))
        answer = None
    if b"Press any key to close." in seen and not acknowledged:
        if os.waitpid(pid, os.WNOHANG) == (0, 0):
            sys.stdout.buffer.write(b"\n[waited for key]\n")
        os.write(fd, b"k")
        acknowledged = True
os.close(fd)
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
