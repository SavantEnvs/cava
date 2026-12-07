/* Disable LeakSanitizer for every fuzz and standalone binary (SPEC 6.2 item 15).
 * ASan and UBSan stay fully active; leaks are not the bug class fuzzed here. */
int __lsan_is_turned_off(void) { return 1; }
