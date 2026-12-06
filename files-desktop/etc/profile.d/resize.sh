# Ctrl+Alt+0 login (login_sock): its pty is made by socat on the host, so it
# never learns the size of desktop0's terminal window and starts at 0x0. Ask
# the terminal (BusyBox resize: cursor to the corner, read its position).
# After the window changes size, run "resize" again. Skipped where the size
# is known (ssh). After 1 s: by then sway has sized the window (else foot's
# opening size).
[ "$(stty size 2>/dev/null)" = "0 0" ] && sleep 1 && resize >/dev/null
