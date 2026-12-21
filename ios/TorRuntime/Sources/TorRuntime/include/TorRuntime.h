#ifndef XAUXAT_TOR_RUNTIME_H
#define XAUXAT_TOR_RUNTIME_H

// Caller owns the private, already authenticated control socket. Closing it
// terminates Tor. A failed launch is terminal for this application process.
int xau_tor_start(const char *directory);
const char *xau_tor_version(void);

#endif
