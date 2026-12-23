#ifndef SOURDINE_SIGNALS_H
#define SOURDINE_SIGNALS_H

/// Catches the signals that ask a program to stop (TERM, INT, HUP, QUIT). For each one, writes two
/// 32-bit numbers to `fd`: the signal, and the process that sent it. Nothing else happens in the
/// handler: the app reads the pipe and decides.
void sourdine_signals_watch(int fd);

#endif
